package auth

import (
	"bytes"
	"context"
	"encoding/base32"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/vault"
)

// The values of RFC 6238, appendix B, for SHA-1, cut to six digits.
func TestCodesAreTheRFCs(t *testing.T) {
	secret := base32.StdEncoding.EncodeToString([]byte("12345678901234567890"))
	for at, want := range map[int64]string{59: "287082", 1111111109: "081804", 1111111111: "050471", 1234567890: "005924", 2000000000: "279037", 20000000000: "353130"} {
		got, err := codeAt(secret, at/30)
		if err != nil || got != want {
			t.Errorf("at %d: got %s, %v, want %s", at, got, err, want)
		}
	}
}

func TestSetupAddress(t *testing.T) {
	if got, want := SetupAddress("eva@example.test", "ABC"), "otpauth://totp/Merinde%20admin:eva@example.test?secret=ABC&issuer=Merinde%20admin"; got != want {
		t.Errorf("got %s, want %s", got, want)
	}
}

type admins struct {
	*clocked
	*Admins
	t   *testing.T
	log *bytes.Buffer
}

// SignIn is both of theirs, so say which.
func (a *admins) SignIn(code string) (string, *Setup, error) {
	return a.Admins.SignIn(a.t.Context(), "eva@example.test", "password of eva@example.test", code, home)
}

func newTestAdmins(t *testing.T) *admins {
	c := newService(t)
	c.add(t, "eva@example.test")
	c.add(t, "ana@example.test")
	v, err := vault.New([]byte("0123456789abcdef0123456789abcdef"))
	if err != nil {
		t.Fatal(err)
	}
	a := &admins{clocked: c, t: t, log: &bytes.Buffer{}}
	clock := func() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.now }
	a.Admins = NewAdmins(c.Service, v, slog.New(slog.NewTextHandler(a.log, nil)))
	a.Admins.now, a.Admins.codes = clock, newLimiter(5, 10*time.Minute, clock)
	return a
}

func (a *admins) owner(fn func(context.Context, pgx.Tx, string) error, email string) error {
	return pgx.BeginFunc(a.t.Context(), a.d.Owner, func(tx pgx.Tx) error { return fn(a.t.Context(), tx, email) })
}

// code is what the authenticator shows, this many steps from now.
func (a *admins) code(secret string, steps int64) string {
	a.t.Helper()
	code, err := codeAt(secret, a.Admins.now().Unix()/codeTime+steps)
	if err != nil {
		a.t.Fatal(err)
	}
	return code
}

// setUp makes Eva an admin with an authenticator, and returns its secret and her session.
func (a *admins) setUp() (secret, token string) {
	a.t.Helper()
	if err := a.owner(AddAdmin, "eva@example.test"); err != nil {
		a.t.Fatal(err)
	}
	first, setup, err := a.SignIn("")
	if err != nil || setup == nil {
		a.t.Fatal(setup, err)
	}
	token, err = a.Confirm(a.t.Context(), first, a.code(setup.Secret, 0))
	if err != nil {
		a.t.Fatal(err)
	}
	a.pass(5 * time.Minute)
	return setup.Secret, token
}

func (a *admins) session(token string) error {
	_, err := a.Admins.Session(a.t.Context(), token)
	return err
}

func TestAdminSignIn(t *testing.T) {
	a := newTestAdmins(t)
	_, _, err := a.SignIn("")
	want(t, "before `admin add`", err, ErrNotAdmin)
	if err := a.owner(AddAdmin, "Eva@Example.test"); err != nil {
		t.Fatal(err)
	}

	first, setup, err := a.SignIn("")
	if err != nil || setup == nil || setup.Email != "eva@example.test" {
		t.Fatal(setup, err)
	}
	want(t, "only the password so far", a.session(first), ErrNotSignedIn)
	// Started again: the first secret is worth nothing any more.
	second, again, err := a.SignIn("")
	if err != nil || again.Secret == setup.Secret {
		t.Fatal(again, err)
	}
	_, err = a.Confirm(t.Context(), first, a.code(setup.Secret, 0))
	want(t, "the set-up that was started before", err, ErrNotSignedIn)
	_, err = a.Confirm(t.Context(), second, a.code(setup.Secret, 0))
	want(t, "the code of the old secret", err, ErrWrongCode)

	full, err := a.Confirm(t.Context(), second, a.code(again.Secret, 0))
	if err != nil {
		t.Fatal(err)
	}
	want(t, "signed in", a.session(full), nil)
	want(t, "the token from before the code", a.session(second), ErrNotSignedIn)
	_, err = a.Confirm(t.Context(), second, a.code(again.Secret, 1))
	want(t, "confirming twice", err, ErrNotSignedIn)

	// From now on a code, every time.
	_, shown, err := a.SignIn("")
	want(t, "without a code", err, ErrNoCode)
	if shown != nil {
		t.Error("the secret was shown again")
	}
	_, _, err = a.SignIn(a.code(again.Secret, 0))
	want(t, "the code that set it up", err, ErrWrongCode)
	code := a.code(again.Secret, 1)
	token, _, err := a.SignIn(" " + code[:3] + " " + code[3:])
	if err != nil {
		t.Fatal("a new code: ", err)
	}
	want(t, "signed in again", a.session(token), nil)
	want(t, "the other browser still is", a.session(full), nil)
	_, _, err = a.SignIn(code)
	want(t, "the same code again", err, ErrWrongCode)
	_, _, err = a.SignIn(a.code(again.Secret, 0))
	want(t, "an older code", err, ErrWrongCode)

	want(t, "sign out", a.Admins.SignOut(t.Context(), token), nil)
	want(t, "signed out", a.session(token), ErrNotSignedIn)

	// Nothing that opens a session or makes codes is in the database as it is.
	var dump string
	err = a.d.Owner.QueryRow(t.Context(), `
		select concat((select json_agg(s) from auth.admin_sessions s), (select json_agg(c) from auth.admin_codes c),
			(select string_agg(encode(secret_encrypted, 'escape'), '') from auth.admin_codes))`).Scan(&dump)
	if err != nil || strings.Contains(dump, again.Secret) || strings.Contains(dump, full) {
		t.Errorf("the database holds a secret (%v)", err)
	}
}

func TestAdminCodesAroundNow(t *testing.T) {
	a := newTestAdmins(t)
	secret, _ := a.setUp()
	for steps, wanted := range map[int64]error{-2: ErrWrongCode, 2: ErrWrongCode} {
		_, _, err := a.SignIn(a.code(secret, steps))
		want(t, "a code from another minute", err, wanted)
	}
	for _, steps := range []int64{-1, 0, 1} { // a clock that is a bit off
		if _, _, err := a.SignIn(a.code(secret, steps)); err != nil {
			t.Errorf("a code %d steps away: %v", steps, err)
		}
	}
}

func TestWrongAdminCodesAreLimited(t *testing.T) {
	a := newTestAdmins(t)
	secret, _ := a.setUp()
	for range 5 {
		_, _, err := a.SignIn("000000")
		want(t, "wrong", err, ErrWrongCode)
	}
	_, _, err := a.SignIn(a.code(secret, 0))
	if _, ok := err.(TooManyAttempts); !ok {
		t.Errorf("the right code after 5 wrong ones: %v", err)
	}
	a.pass(10 * time.Minute)
	if _, _, err := a.SignIn(a.code(secret, 0)); err != nil {
		t.Errorf("10 minutes later: %v", err)
	}
}

func TestTheSameAdminCodeAtOnce(t *testing.T) {
	a := newTestAdmins(t)
	secret, _ := a.setUp()
	code := a.code(secret, 0)
	var all sync.WaitGroup
	var mu sync.Mutex
	worked := 0
	for range 4 {
		all.Go(func() {
			if _, _, err := a.SignIn(code); err == nil {
				mu.Lock()
				worked++
				mu.Unlock()
			}
		})
	}
	all.Wait()
	if worked != 1 {
		t.Errorf("one code worked %d times", worked)
	}
}

func TestAdminSetupCloses(t *testing.T) {
	a := newTestAdmins(t)
	if err := a.owner(AddAdmin, "eva@example.test"); err != nil {
		t.Fatal(err)
	}
	a.exec(t, `update auth.admin_codes set setup_until = now() - interval '1 second'`)
	_, _, err := a.SignIn("")
	want(t, "after an hour", err, ErrSetupClosed)
	if err := a.owner(AddAdmin, "eva@example.test"); err != nil {
		t.Errorf("`admin add` again: %v", err)
	}
	if _, setup, err := a.SignIn(""); err != nil || setup == nil {
		t.Errorf("then: %v", err)
	}
	a.exec(t, `update auth.admin_sessions set expires_at = now()`)
}

func TestAdminSessionsAreShort(t *testing.T) {
	a := newTestAdmins(t)
	_, token := a.setUp()
	left := func() (minutes float64) {
		err := a.d.Owner.QueryRow(t.Context(), `select extract(epoch from expires_at - now()) / 60 from auth.admin_sessions`).Scan(&minutes)
		if err != nil {
			t.Fatal(err)
		}
		return
	}
	a.exec(t, `update auth.admin_sessions set expires_at = now() + interval '1 minute'`)
	want(t, "used", a.session(token), nil)
	if m := left(); m < 29 || m > 30 {
		t.Errorf("%.0f minutes after use, want 30", m)
	}
	a.exec(t, `update auth.admin_sessions set created_at = now() - interval '7 hours 50 minutes'`)
	want(t, "near the end", a.session(token), nil)
	if m := left(); m > 10 {
		t.Errorf("%.0f minutes left of 8 hours, want 10", m)
	}
	a.exec(t, `update auth.admin_sessions set expires_at = now()`)
	want(t, "over", a.session(token), ErrNotSignedIn)
}

func TestTheAppsSessionsAreNoAdmins(t *testing.T) {
	a := newTestAdmins(t)
	_, admin := a.setUp()
	app := a.in(t, "eva@example.test")
	want(t, "the app's token on the website", a.session(app), ErrNotSignedIn)
	_, err := a.Service.Session(t.Context(), admin, home)
	want(t, "the website's token in the app", err, ErrNotSignedIn)
	_, _, err = a.Admins.SignIn(t.Context(), "ana@example.test", "password of ana@example.test", "", home)
	want(t, "someone else's account", err, ErrNotAdmin)
	_, _, err = a.Admins.SignIn(t.Context(), "eva@example.test", "wrong", "", home)
	want(t, "a wrong password", err, ErrCredentials)
}

// The password changes between the first look at the set-up session and the start of the full one.
func TestANewPasswordWhileTheCodeIsConfirmed(t *testing.T) {
	a := newTestAdmins(t)
	if err := a.owner(AddAdmin, "eva@example.test"); err != nil {
		t.Fatal(err)
	}
	first, setup, err := a.SignIn("")
	if err != nil {
		t.Fatal(err)
	}
	// What SetPassword does, but not finished yet.
	change, err := a.d.Owner.Begin(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer change.Rollback(context.Background())
	if _, err := change.Exec(t.Context(), `update auth.users set password_hash = (select password_hash from auth.users where email = 'ana@example.test') where email = 'eva@example.test'`); err != nil {
		t.Fatal(err)
	}
	if _, err := change.Exec(t.Context(), `delete from auth.admin_sessions`); err != nil {
		t.Fatal(err)
	}
	confirmed := make(chan error, 1)
	go func() {
		_, err := a.Confirm(t.Context(), first, a.code(setup.Secret, 0))
		confirmed <- err
	}()
	for waiting := false; !waiting; time.Sleep(5 * time.Millisecond) {
		if err := change.QueryRow(t.Context(), `select exists (select from pg_locks where not granted
			and transactionid = pg_current_xact_id_if_assigned()::xid)`).Scan(&waiting); err != nil {
			t.Fatal(err)
		}
	}
	if err := change.Commit(t.Context()); err != nil {
		t.Fatal(err)
	}
	want(t, "confirm", <-confirmed, ErrNotSignedIn)
	var left int
	if err := a.d.Owner.QueryRow(t.Context(), `select count(*) from auth.admin_sessions`).Scan(&left); err != nil || left != 0 {
		t.Errorf("%d sessions are left, %v", left, err)
	}
}

func TestWhatEndsAnAdmin(t *testing.T) {
	a := newTestAdmins(t)
	secret, token := a.setUp()
	want(t, "`admin add` for an admin", a.owner(AddAdmin, "eva@example.test"), ErrAlreadyAdmin)
	if err := a.SetPassword(t.Context(), "eva@example.test", "password of eva@example.test"); err != nil {
		t.Fatal(err)
	}
	want(t, "after a new password", a.session(token), ErrNotSignedIn)

	token, _, err := a.SignIn(a.code(secret, 0))
	if err != nil {
		t.Fatal(err)
	}
	want(t, "reset-code", a.owner(ResetCode, "eva@example.test"), nil)
	want(t, "after reset-code", a.session(token), ErrNotSignedIn)
	if _, setup, err := a.SignIn(a.code(secret, 1)); err != nil || setup == nil || setup.Secret == secret {
		t.Errorf("a new authenticator: %v", err)
	}

	want(t, "remove", a.owner(RemoveAdmin, "eva@example.test"), nil)
	_, _, err = a.SignIn("")
	want(t, "after remove", err, ErrNotAdmin)
	want(t, "remove twice", a.owner(RemoveAdmin, "eva@example.test"), ErrNoSuchAdmin)
	want(t, "reset nobody", a.owner(ResetCode, "eva@example.test"), ErrNoSuchAdmin)
	want(t, "no account", a.owner(AddAdmin, "nobody@example.test"), ErrNoSuchUser)
	want(t, "no email", a.owner(AddAdmin, "nobody"), ErrBadEmail)
}

func TestAnotherMasterKeyLocksAdminsOut(t *testing.T) {
	a := newTestAdmins(t)
	secret, _ := a.setUp()
	a.Admins.vault, _ = vault.New([]byte("another-master-key-0123456789abc"))
	_, _, err := a.SignIn(a.code(secret, 0))
	want(t, "sign in", err, vault.ErrUnreadable)
	if !strings.Contains(a.log.String(), "reset-code") {
		t.Errorf("log: %s", a.log)
	}
}
