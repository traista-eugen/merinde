package auth

import (
	"context"
	"errors"
	"log/slog"
	"net/netip"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/vault"
)

// The admin website's sign-in: the password, then a code from an authenticator app, every time. Its sessions have
// nothing to do with those of the app.

var (
	// ErrNotAdmin: the password was right, but the account isn't an admin's.
	ErrNotAdmin = errors.New("auth: not an admin")
	// ErrNoCode: the password was right, and the code is missing.
	ErrNoCode = errors.New("auth: a code is needed")
	// ErrWrongCode: wrong, too old, or used before.
	ErrWrongCode = errors.New("auth: wrong code")
	// ErrSetupClosed: there is no authenticator yet, and the time for setting one up is over.
	ErrSetupClosed = errors.New("auth: the authenticator can't be set up any more")

	ErrAlreadyAdmin = errors.New("this account is an admin already; `merinde admin reset-code` is for a new authenticator")
	ErrNoSuchAdmin  = errors.New("there is no admin with that email")
)

const (
	// AdminIdle ends an admin session that isn't used, and adminMax any.
	AdminIdle = 30 * time.Minute
	adminMax  = 8 * time.Hour
	// adminSetup is for scanning the QR code and typing the first code.
	adminSetup = 10 * time.Minute
)

// Admins signs admins in.
type Admins struct {
	accounts *Service
	vault    *vault.Vault
	log      *slog.Logger
	// codes limits guessing one after the password is known: 5, then one every 10 minutes. Three codes out of a
	// million work at any moment, so that takes years.
	codes *limiter
	now   func() time.Time
}

func NewAdmins(accounts *Service, v *vault.Vault, log *slog.Logger) *Admins {
	return &Admins{accounts, v, log, newLimiter(5, 10*time.Minute, time.Now), time.Now}
}

// Setup is what an authenticator app needs. It is shown once, to whoever sets it up.
type Setup struct{ Email, Secret string }

// secretName binds a stored secret to its admin.
func secretName(user pgtype.UUID) string { return "authenticator " + user.String() }

// SignIn returns the token of a new session. For an admin without an authenticator it also returns the secret for
// one, and the session is good only for Confirm.
func (a *Admins) SignIn(ctx context.Context, email, password, code string, from netip.Addr) (token string, _ *Setup, err error) {
	u, hash, err := a.accounts.checkPassword(ctx, email, password, from)
	if err != nil {
		return "", nil, err
	}
	var sealed []byte
	var confirmed, open bool
	err = a.accounts.db.QueryRow(ctx, `
		select secret_encrypted, confirmed_at is not null, setup_until > now() from auth.admin_codes where user_id = $1`, u.ID).
		Scan(&sealed, &confirmed, &open)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", nil, ErrNotAdmin
	}
	if err != nil {
		return "", nil, err
	}
	if !confirmed {
		if !open {
			return "", nil, ErrSetupClosed
		}
		return a.startSetup(ctx, u, hash)
	}
	if code == "" {
		return "", nil, ErrNoCode
	}
	err = pgx.BeginFunc(ctx, a.accounts.db, func(tx pgx.Tx) error {
		if err := a.useCode(ctx, tx, u.ID, sealed, code, true); err != nil {
			return err
		}
		token, err = startAdminSession(ctx, tx, u.ID, hash, true)
		return err
	})
	return token, nil, err
}

// startSetup makes a new secret, which takes the place of one that was never confirmed.
func (a *Admins) startSetup(ctx context.Context, u User, hash *string) (token string, _ *Setup, err error) {
	setup := &Setup{Email: *u.Email, Secret: newSecret()}
	err = pgx.BeginFunc(ctx, a.accounts.db, func(tx pgx.Tx) error {
		tag, err := tx.Exec(ctx, `
			update auth.admin_codes set secret_encrypted = $2 where user_id = $1 and confirmed_at is null and setup_until > now()`,
			u.ID, a.vault.Seal(secretName(u.ID), setup.Secret))
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 { // someone was faster
			return ErrNoCode
		}
		token, err = startOnlyAdminSession(ctx, tx, u.ID, hash, false)
		return err
	})
	if err != nil {
		return "", nil, err
	}
	return token, setup, nil
}

// Confirm takes the first code of a new authenticator and returns the token of a full session.
func (a *Admins) Confirm(ctx context.Context, token, code string) (string, error) {
	hash, ok := tokenHash(token)
	if !ok {
		return "", ErrNotSignedIn
	}
	var full string
	err := pgx.BeginFunc(ctx, a.accounts.db, func(tx pgx.Tx) error {
		var user pgtype.UUID
		var sealed []byte
		// A new password ends the session, so while the session is there, this is the password it was started with.
		var checkedHash *string
		err := tx.QueryRow(ctx, `
			select c.user_id, c.secret_encrypted, u.password_hash
			from auth.admin_sessions s join auth.admin_codes c on c.user_id = s.user_id join auth.users u on u.id = s.user_id
			where s.token_hash = $1 and s.second_factor_at is null and s.expires_at > now()
				and c.confirmed_at is null and c.secret_encrypted is not null
			for update of c`, hash).Scan(&user, &sealed, &checkedHash)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNotSignedIn
		}
		if err != nil {
			return err
		}
		if err := a.useCode(ctx, tx, user, sealed, code, false); err != nil {
			return err
		}
		// A new token: the old one was made before the code.
		full, err = startOnlyAdminSession(ctx, tx, user, checkedHash, true)
		if errors.Is(err, ErrCredentials) { // a new password, just now
			return ErrNotSignedIn
		}
		return err
	})
	return full, err
}

// useCode checks a code and uses it up: neither it nor an older one works again.
func (a *Admins) useCode(ctx context.Context, tx pgx.Tx, user pgtype.UUID, sealed []byte, code string, confirmed bool) error {
	key := user.String()
	// Counted before it is checked, so many at once can't slip through together.
	if wait, ok := a.codes.take(key); !ok {
		return TooManyAttempts{wait}
	}
	secret, err := a.vault.Open(secretName(user), sealed)
	if err != nil {
		a.codes.giveBack(key)
		a.log.ErrorContext(ctx, "an admin's authenticator secret can't be read with this MERINDE_MASTER_KEY; `merinde admin reset-code` makes a new one")
		return err
	}
	step, ok, err := stepOf(secret, code, a.now())
	if err != nil {
		return err
	}
	if !ok {
		return ErrWrongCode
	}
	// secret_encrypted: the code must be for the secret that is stored now.
	tag, err := tx.Exec(ctx, `
		update auth.admin_codes set last_step = $2, confirmed_at = coalesce(confirmed_at, now())
		where user_id = $1 and secret_encrypted = $3 and (confirmed_at is not null) = $4 and (last_step is null or last_step < $2)`,
		user, step, sealed, confirmed)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrWrongCode
	}
	a.codes.giveBack(key)
	return nil
}

// startAdminSession makes a session, only while checkedHash is still the account's password and it is an admin's.
func startAdminSession(ctx context.Context, tx pgx.Tx, user pgtype.UUID, checkedHash *string, full bool) (string, error) {
	token, hash := newToken()
	time := adminSetup
	if full {
		time = AdminIdle
	}
	tag, err := tx.Exec(ctx, `
		insert into auth.admin_sessions (user_id, token_hash, expires_at, second_factor_at)
		select u.id, $2, now() + $3::interval, case when $5 then now() end
		from auth.users u
		where u.id = $1 and u.password_hash = $4
		for share`, user, hash, time, checkedHash, full)
	if err != nil {
		return "", err
	}
	if tag.RowsAffected() == 0 {
		return "", ErrCredentials
	}
	// The account first and sessions after it, as SetPassword does, so the two can't wait for each other.
	_, err = tx.Exec(ctx, `delete from auth.admin_sessions where expires_at <= now()`)
	return token, err
}

// startOnlyAdminSession also ends the admin's other sessions.
func startOnlyAdminSession(ctx context.Context, tx pgx.Tx, user pgtype.UUID, checkedHash *string, full bool) (string, error) {
	token, err := startAdminSession(ctx, tx, user, checkedHash, full)
	if err != nil {
		return "", err
	}
	hash, _ := tokenHash(token)
	_, err = tx.Exec(ctx, `delete from auth.admin_sessions where user_id = $1 and token_hash <> $2`, user, hash)
	return token, err
}

// Session finds the admin of a token and keeps the session alive. One without the second step doesn't count.
func (a *Admins) Session(ctx context.Context, token string) (admin pgtype.UUID, err error) {
	hash, ok := tokenHash(token)
	if !ok {
		return admin, ErrNotSignedIn
	}
	err = a.accounts.db.QueryRow(ctx, `
		update auth.admin_sessions set expires_at = least(now() + $2::interval, created_at + $3::interval)
		where token_hash = $1 and second_factor_at is not null and expires_at > now()
		returning user_id`, hash, AdminIdle, adminMax).Scan(&admin)
	if errors.Is(err, pgx.ErrNoRows) {
		return admin, ErrNotSignedIn
	}
	return admin, err
}

// SignOut ends the session of a token. One that ended already is fine too.
func (a *Admins) SignOut(ctx context.Context, token string) error {
	hash, ok := tokenHash(token)
	if !ok {
		return nil
	}
	_, err := a.accounts.db.Exec(ctx, `delete from auth.admin_sessions where token_hash = $1`, hash)
	return err
}

// --- `merinde admin …`, as the database's owner ---

// AddAdmin makes an account an admin, and opens the time for setting up the authenticator.
func AddAdmin(ctx context.Context, owner pgx.Tx, email string) error {
	user, err := userByEmail(ctx, owner, email)
	if err != nil {
		return err
	}
	if _, err := owner.Exec(ctx, `insert into public.app_admin (user_id) values ($1) on conflict do nothing`, user); err != nil {
		return err
	}
	tag, err := owner.Exec(ctx, `
		insert into auth.admin_codes (user_id) values ($1)
		on conflict (user_id) do update set setup_until = excluded.setup_until where admin_codes.confirmed_at is null`, user)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrAlreadyAdmin
	}
	return err
}

// RemoveAdmin takes the rights, the authenticator and the sessions. The account stays.
func RemoveAdmin(ctx context.Context, owner pgx.Tx, email string) error {
	user, err := userByEmail(ctx, owner, email)
	if err != nil {
		return err
	}
	tag, err := owner.Exec(ctx, `delete from public.app_admin where user_id = $1`, user)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNoSuchAdmin
	}
	return err
}

// ResetCode forgets an admin's authenticator and ends the sessions, for a lost phone.
func ResetCode(ctx context.Context, owner pgx.Tx, email string) error {
	user, err := userByEmail(ctx, owner, email)
	if err != nil {
		return err
	}
	tag, err := owner.Exec(ctx, `
		insert into auth.admin_codes (user_id) select user_id from public.app_admin where user_id = $1
		on conflict (user_id) do update
		set secret_encrypted = null, confirmed_at = null, last_step = null, setup_until = excluded.setup_until`, user)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNoSuchAdmin
	}
	_, err = owner.Exec(ctx, `delete from auth.admin_sessions where user_id = $1`, user)
	return err
}

func userByEmail(ctx context.Context, tx pgx.Tx, email string) (id pgtype.UUID, err error) {
	email, ok := normalEmail(email)
	if !ok {
		return id, ErrBadEmail
	}
	err = tx.QueryRow(ctx, `select id from auth.users where email = $1`, email).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		return id, ErrNoSuchUser
	}
	return id, err
}
