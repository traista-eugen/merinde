// Package auth knows who someone is: accounts, passwords, Sign in with Apple and sessions.
package auth

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"net/netip"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
)

var (
	// ErrCredentials: no such account, or a wrong password. Nobody is told which.
	ErrCredentials       = errors.New("auth: wrong email or password")
	ErrEmailNotConfirmed = errors.New("auth: email not confirmed")
	ErrNotSignedIn       = errors.New("auth: not signed in")
	ErrSignUpClosed      = errors.New("auth: new accounts are closed")

	ErrBadEmail   = errors.New("that isn't an email address")
	ErrUserExists = errors.New("there is already an account with that email")
	ErrNoSuchUser = errors.New("there is no account with that email")
)

// fault is an error of ours that may go to the log word for word: nothing in it comes from a request.
type fault string

func (f fault) Error() string   { return string(f) }
func (f fault) LogText() string { return string(f) }

const (
	// A phone that is used at least this often stays signed in ...
	sessionIdle = 90 * 24 * time.Hour
	// ... until this long after signing in.
	sessionMax = 365 * 24 * time.Hour
	// How often use is written down. Not at every request, which would be a write each time.
	sessionTouch = 24 * time.Hour
)

type User struct {
	ID    pgtype.UUID
	Email *string // nil when Apple gave none
}

// Session is a signed-in phone or browser.
type Session struct {
	ID   pgtype.UUID
	User User
}

// Service needs the backend's pool: requests can't read accounts.
type Service struct {
	db        *pgxpool.Pool
	passwords *passwords
	attempts  *attempts
	apple     *apple
}

func New(backend *pgxpool.Pool, o Options) *Service {
	s := &Service{
		db:       backend,
		attempts: newAttempts(time.Now),
		apple:    newApple(o.AppleAudience, time.Now),
	}
	cost := defaultArgon
	if o.PasswordMemoryKiB != 0 {
		cost.memoryKiB = o.PasswordMemoryKiB
	}
	s.passwords = newPasswords(cost)
	if o.AppleKeysURL != "" {
		s.apple.keysURL = o.AppleKeysURL
	}
	return s
}

type Options struct {
	// AppleAudience is the app that Apple's tokens must be made for.
	AppleAudience string

	// Only tests set these: their own keys instead of Apple's, and passwords that cost less.
	AppleKeysURL      string
	PasswordMemoryKiB uint32
}

// SignIn returns the token of a new session.
func (s *Service) SignIn(ctx context.Context, email, password string, from netip.Addr) (token string, _ User, err error) {
	u, hash, err := s.checkPassword(ctx, email, password, from)
	if err != nil {
		return "", User{}, err
	}
	token, err = s.startSession(ctx, u.ID, hash, from)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", User{}, ErrCredentials // the password was changed meanwhile
	}
	if err != nil {
		return "", User{}, err
	}
	return token, u, nil
}

// checkPassword finds the account of an email and a password, and limits guessing. The hash is the password's that
// was checked: a session may only start while it is still the account's.
func (s *Service) checkPassword(ctx context.Context, email, password string, from netip.Addr) (_ User, checkedHash *string, err error) {
	if err := s.attempts.fromAddress(from); err != nil {
		return User{}, nil, err
	}
	email, ok := normalEmail(email)
	if !ok {
		return User{}, nil, ErrCredentials
	}
	// After a restart this is all there is to tell the owner's home from a stranger.
	var hasSession bool
	err = s.db.QueryRow(ctx, `
		select exists (
			select from auth.sessions s join auth.users u on u.id = s.user_id
			where u.email = $1 and s.last_used_from = $2 and s.expires_at > now())`, email, place(from)).Scan(&hasSession)
	if err != nil {
		return User{}, nil, err
	}
	done, err := s.attempts.onAccount(email, from, hasSession)
	if err != nil {
		return User{}, nil, err
	}
	result := notChecked
	defer func() { done(result) }()

	var u User
	var hash *string
	var confirmed bool
	err = s.db.QueryRow(ctx, `
		select id, email, password_hash, email_confirmed_at is not null from auth.users where email = $1`, email).
		Scan(&u.ID, &u.Email, &hash, &confirmed)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return User{}, nil, err
	}
	// Also without an account or a password, so the answer takes as long.
	matches, err := s.passwords.matches(ctx, password, hash)
	if err != nil {
		return User{}, nil, err
	}
	if !matches {
		result = wrongPassword
		return User{}, nil, ErrCredentials
	}
	result = signedIn
	if !confirmed {
		return User{}, nil, ErrEmailNotConfirmed
	}
	return u, hash, nil
}

// SignInWithApple finds the account of this Apple user, or links it to the confirmed account with the same
// email. It makes no account: new ones are closed (see SignUp).
func (s *Service) SignInWithApple(ctx context.Context, identityToken, rawNonce string, from netip.Addr) (token string, _ User, err error) {
	if err := s.attempts.fromAddress(from); err != nil {
		return "", User{}, err
	}
	who, err := s.apple.check(ctx, identityToken, rawNonce)
	if err != nil {
		return "", User{}, err
	}

	var u User
	err = s.db.QueryRow(ctx, `select id, email from auth.users where apple_user_id = $1`, who.userID).Scan(&u.ID, &u.Email)
	if errors.Is(err, pgx.ErrNoRows) {
		email, ok := normalEmail(who.email)
		if !ok || !who.emailVerified {
			return "", User{}, ErrSignUpClosed
		}
		// Both sides must have shown that the address is theirs. Otherwise someone could make an account for
		// another person's address and share it with them from their first Apple sign-in on. An account that is
		// linked already stays with that Apple user; the same one can arrive here twice at once.
		err = s.db.QueryRow(ctx, `
			update auth.users set apple_user_id = $1
			where email = $2 and email_confirmed_at is not null and (apple_user_id is null or apple_user_id = $1)
			returning id, email`, who.userID, email).Scan(&u.ID, &u.Email)
		if errors.Is(err, pgx.ErrNoRows) {
			return "", User{}, ErrSignUpClosed
		}
	}
	if err != nil {
		return "", User{}, err
	}
	token, err = s.startSession(ctx, u.ID, nil, from)
	return token, u, err
}

// SignUp is closed, and the program doesn't start with it open: an account needs a confirmation email first.
// Both come with #52, as do new accounts from Sign in with Apple.
func (s *Service) SignUp(from netip.Addr) error {
	if err := s.attempts.fromAddress(from); err != nil {
		return err
	}
	return ErrSignUpClosed
}

// startSession makes a session and returns its token. With checkedHash it does so only while that is still the
// account's password, and otherwise returns pgx.ErrNoRows: SetPassword waits for the lock or is waited for, so
// a sign-in with the old password can't outlive the change.
func (s *Service) startSession(ctx context.Context, user pgtype.UUID, checkedHash *string, from netip.Addr) (string, error) {
	token, hash := newToken()
	if _, err := s.db.Exec(ctx, `delete from auth.sessions where expires_at <= now()`); err != nil {
		return "", err
	}
	var id pgtype.UUID
	err := s.db.QueryRow(ctx, `
		insert into auth.sessions (user_id, token_hash, expires_at, last_used_from)
		select id, $2, now() + $3::interval, $5 from auth.users
		where id = $1 and ($4::text is null or password_hash = $4)
		for share
		returning id`, user, hash, sessionIdle, checkedHash, place(from)).Scan(&id)
	if err != nil {
		return "", err
	}
	return token, nil
}

// newToken makes a session's token, and the hash of it that is stored.
func newToken() (token string, hash []byte) {
	raw := make([]byte, 32)
	rand.Read(raw)
	sum := sha256.Sum256(raw)
	return base64.RawURLEncoding.EncodeToString(raw), sum[:]
}

func tokenHash(token string) ([]byte, bool) {
	raw, err := base64.RawURLEncoding.DecodeString(token)
	if err != nil || len(raw) != 32 {
		return nil, false
	}
	hash := sha256.Sum256(raw)
	return hash[:], true
}

// Session finds the session of a token and keeps it alive.
func (s *Service) Session(ctx context.Context, token string, from netip.Addr) (Session, error) {
	hash, ok := tokenHash(token)
	if !ok {
		return Session{}, ErrNotSignedIn
	}
	var found Session
	var touch bool
	err := s.db.QueryRow(ctx, `
		select s.id, u.id, u.email, s.last_used_at < now() - $2::interval
		from auth.sessions s join auth.users u on u.id = s.user_id
		where s.token_hash = $1 and s.expires_at > now()`, hash, sessionTouch).
		Scan(&found.ID, &found.User.ID, &found.User.Email, &touch)
	if errors.Is(err, pgx.ErrNoRows) {
		return Session{}, ErrNotSignedIn
	}
	if err != nil {
		return Session{}, err
	}
	if touch {
		_, err = s.db.Exec(ctx, `
			update auth.sessions
			set last_used_at = now(), last_used_from = $4, expires_at = least(now() + $2::interval, created_at + $3::interval)
			where id = $1`, found.ID, sessionIdle, sessionMax, place(from))
	}
	return found, err
}

// SignOut ends the session of a token. One that ended already is fine too.
func (s *Service) SignOut(ctx context.Context, token string) error {
	hash, ok := tokenHash(token)
	if !ok {
		return ErrNotSignedIn
	}
	_, err := s.db.Exec(ctx, `delete from auth.sessions where token_hash = $1`, hash)
	return err
}

// AddUser makes an account whose email counts as confirmed: whoever runs this vouches for it.
func (s *Service) AddUser(ctx context.Context, email, password string) error {
	email, hash, err := s.prepare(ctx, email, password)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(ctx, `
		insert into auth.users (email, email_confirmed_at, password_hash) values ($1, now(), $2)`, email, hash)
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok && pg.Code == "23505" {
		return ErrUserExists
	}
	return err
}

// SetPassword changes the password and ends every session of the account.
func (s *Service) SetPassword(ctx context.Context, email, password string) error {
	email, hash, err := s.prepare(ctx, email, password)
	if err != nil {
		return err
	}
	return pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		var id pgtype.UUID
		err := tx.QueryRow(ctx, `update auth.users set password_hash = $2 where email = $1 returning id`, email, hash).Scan(&id)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNoSuchUser
		}
		if err != nil {
			return err
		}
		if _, err = tx.Exec(ctx, `delete from auth.sessions where user_id = $1`, id); err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `delete from auth.admin_sessions where user_id = $1`, id)
		return err
	})
}

// RemoveUser deletes the account, its sessions and its place in a household.
func (s *Service) RemoveUser(ctx context.Context, email string) error {
	email, ok := normalEmail(email)
	if !ok {
		return ErrBadEmail
	}
	tag, err := s.db.Exec(ctx, `delete from auth.users where email = $1`, email)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNoSuchUser
	}
	return err
}

func (s *Service) prepare(ctx context.Context, email, password string) (_, hash string, err error) {
	email, ok := normalEmail(email)
	if !ok {
		return "", "", ErrBadEmail
	}
	if err := checkNewPassword(password); err != nil {
		return "", "", err
	}
	hash, err = s.passwords.hash(ctx, password)
	return email, hash, err
}

// normalEmail is the form an address is stored and looked up in. Only ASCII: letters that merely look alike, or
// that lower-case differently here and in Postgres, would make two addresses out of one.
func normalEmail(email string) (string, bool) {
	email = strings.TrimSpace(email)
	for _, c := range []byte(email) {
		if c <= ' ' || c > '~' {
			return "", false
		}
	}
	name, domain, ok := strings.Cut(email, "@")
	if !ok || name == "" || domain == "" || strings.Contains(domain, "@") || len(email) > 254 {
		return "", false
	}
	return strings.ToLower(email), true
}
