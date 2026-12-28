package auth

import (
	"context"
	"errors"
	"net/netip"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/testdb"
)

var (
	home     = netip.MustParseAddr("192.0.2.1")
	stranger = netip.MustParseAddr("198.51.100.7")
)

// clocked is a service with cheap passwords, a clock the test moves (for limits and Apple; the database has its
// own) and made-up Apple keys.
type clocked struct {
	*Service
	d     *testdb.Database
	now   time.Time
	mu    sync.Mutex
	apple *fakeApple
}

func newService(t *testing.T) *clocked {
	c := &clocked{d: testdb.New(t), now: time.Unix(1_800_000_000, 0), apple: newFakeApple(t, "k1")}
	clock := func() time.Time { c.mu.Lock(); defer c.mu.Unlock(); return c.now }
	c.Service = New(c.d.Backend(), Options{AppleAudience: "app.merinde.ios", AppleKeysURL: c.apple.URL, PasswordMemoryKiB: 64})
	c.attempts = newAttempts(clock)
	c.Service.apple.now = clock
	return c
}

func (c *clocked) pass(d time.Duration) { c.mu.Lock(); defer c.mu.Unlock(); c.now = c.now.Add(d) }

func (c *clocked) exec(t *testing.T, sql string, args ...any) {
	t.Helper()
	if _, err := c.d.Owner.Exec(context.Background(), sql, args...); err != nil {
		t.Fatal(err)
	}
}

func (c *clocked) add(t *testing.T, email string) {
	t.Helper()
	if err := c.AddUser(context.Background(), email, "password of "+email); err != nil {
		t.Fatal(err)
	}
}

func (c *clocked) in(t *testing.T, email string) string {
	t.Helper()
	token, _, err := c.SignIn(context.Background(), email, "password of "+email, home)
	if err != nil {
		t.Fatal(err)
	}
	return token
}

func (c *clocked) withApple(change map[string]any) (string, User, error) {
	return c.SignInWithApple(context.Background(), c.apple.sign("k1", appleClaims(c.now, change)), testNonce, home)
}

func want(t *testing.T, what string, got, want error) {
	t.Helper()
	if !errors.Is(got, want) {
		t.Errorf("%s: got %v, want %v", what, got, want)
	}
}

func TestSignInAndOut(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")

	token, user, err := c.SignIn(ctx, " Ana@Example.TEST ", "password of ana@example.test", home)
	if err != nil || *user.Email != "ana@example.test" {
		t.Fatalf("%+v, %v", user, err)
	}
	session, err := c.Session(ctx, token, home)
	if err != nil || session.User.ID != user.ID || *session.User.Email != "ana@example.test" || session.SecondFactor {
		t.Errorf("%+v, %v", session, err)
	}
	other := c.in(t, "ana@example.test")
	if other == token {
		t.Error("two sessions have one token")
	}

	// The token is nowhere in the database.
	var found int
	c.d.Owner.QueryRow(ctx, `select count(*) from auth.sessions s where s::text like '%' || $1 || '%'
		or encode(s.token_hash, 'base64') like $1 || '%'`, token[:20]).Scan(&found)
	if found != 0 {
		t.Error("the token itself is stored")
	}

	if err := c.SignOut(ctx, token); err != nil {
		t.Error(err)
	}
	_, err = c.Session(ctx, token, home)
	want(t, "after signing out", err, ErrNotSignedIn)
	want(t, "signing out twice", c.SignOut(ctx, token), nil)
	if _, err := c.Session(ctx, other, home); err != nil {
		t.Errorf("the other phone was signed out too: %v", err)
	}
	for _, bad := range []string{"", "x", token + "A", token[1:], "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"} {
		_, err := c.Session(ctx, bad, home)
		want(t, "token "+bad, err, ErrNotSignedIn)
	}
}

func TestSignInRefused(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	c.exec(t, `insert into auth.users (email, email_confirmed_at, apple_user_id) values ('apple@example.test', now(), 'x')`)
	c.exec(t, `insert into auth.users (email, password_hash) select 'new@example.test', password_hash from auth.users where email = 'ana@example.test'`)

	for _, try := range []struct {
		email, password string
		want            error
	}{
		{"ana@example.test", "wrong password", ErrCredentials},
		{"ana@example.test", "", ErrCredentials},
		{"nobody@example.test", "password of ana@example.test", ErrCredentials},
		{"apple@example.test", "", ErrCredentials}, // has no password
		{"apple@example.test", "anything", ErrCredentials},
		{"not an email", "x", ErrCredentials},
		{"new@example.test", "wrong password", ErrCredentials}, // only who knows the password hears it isn't confirmed
		{"new@example.test", "password of ana@example.test", ErrEmailNotConfirmed},
	} {
		token, _, err := c.SignIn(ctx, try.email, try.password, home)
		want(t, try.email+" "+try.password, err, try.want)
		if token != "" {
			t.Errorf("%s got a token", try.email)
		}
	}
}

func TestSessionsSlideAndEnd(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	token := c.in(t, "ana@example.test")
	left := func() (days float64) {
		if err := c.d.Owner.QueryRow(ctx, `select extract(epoch from expires_at - now()) / 86400 from auth.sessions`).Scan(&days); err != nil {
			t.Fatal(err)
		}
		return days
	}
	use := func() error { _, err := c.Session(ctx, token, home); return err }

	// Used an hour ago: not written down again. Used a week ago: it is.
	c.exec(t, `update auth.sessions set last_used_at = now() - interval '1 hour', expires_at = now() + interval '80 days'`)
	want(t, "use", use(), nil)
	if d := left(); d > 80 {
		t.Errorf("%.1f days left, want 80", d)
	}
	c.exec(t, `update auth.sessions set last_used_at = now() - interval '7 days'`)
	want(t, "use", use(), nil)
	if d := left(); d < 89.9 || d > 90 {
		t.Errorf("%.1f days left, want 90", d)
	}
	// Never longer than a year after signing in.
	c.exec(t, `update auth.sessions set last_used_at = now() - interval '7 days', created_at = now() - interval '360 days'`)
	want(t, "use", use(), nil)
	if d := left(); d < 4.9 || d > 5 {
		t.Errorf("%.1f days left, want 5", d)
	}
	c.exec(t, `update auth.sessions set expires_at = now() - interval '1 second'`)
	want(t, "an expired session", use(), ErrNotSignedIn)

	// The next sign-in clears it away.
	c.in(t, "ana@example.test")
	if d := left(); d < 89 {
		t.Errorf("the expired session is still there: %.1f days", d)
	}
}

func TestPasswordChangeEndsEverySession(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	c.add(t, "bogdan@example.test")
	tokens := []string{c.in(t, "ana@example.test"), c.in(t, "ana@example.test")}
	bogdan := c.in(t, "bogdan@example.test")

	var oldHash string
	c.d.Owner.QueryRow(ctx, `select password_hash from auth.users where email = 'ana@example.test'`).Scan(&oldHash)
	if err := c.SetPassword(ctx, "ana@example.test", "a new password"); err != nil {
		t.Fatal(err)
	}
	for _, token := range tokens {
		_, err := c.Session(ctx, token, home)
		want(t, "an old session", err, ErrNotSignedIn)
	}
	if _, err := c.Session(ctx, bogdan, home); err != nil {
		t.Errorf("someone else was signed out: %v", err)
	}
	_, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", home)
	want(t, "the old password", err, ErrCredentials)
	_, user, err := c.SignIn(ctx, "ana@example.test", "a new password", home)
	want(t, "the new password", err, nil)

	// A sign-in that checked the old password just before the change gets no session after it.
	if token, err := c.startSession(ctx, user.ID, &oldHash, home); err == nil {
		t.Errorf("a session for the old password: %s", token)
	}
	want(t, "no account", c.SetPassword(ctx, "nobody@example.test", "a new password"), ErrNoSuchUser)
	want(t, "short", c.SetPassword(ctx, "ana@example.test", "short"), ErrBadPassword)
}

// The same with the two really at once: no session may be left that started with the old password.
func TestPasswordChangeDuringSignIns(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	var user pgtype.UUID
	var hash string
	c.d.Owner.QueryRow(ctx, `select id, password_hash from auth.users`).Scan(&user, &hash)
	var wg sync.WaitGroup
	for range 20 {
		wg.Go(func() { c.startSession(ctx, user, &hash, home) })
	}
	wg.Go(func() {
		if err := c.SetPassword(ctx, "ana@example.test", "a new password"); err != nil {
			t.Error(err)
		}
	})
	wg.Wait()
	var left int
	if err := c.d.Owner.QueryRow(ctx, `select count(*) from auth.sessions`).Scan(&left); err != nil || left != 0 {
		t.Errorf("%d sessions with the old password are left, %v", left, err)
	}
}

func TestAddAndRemoveUsers(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	want(t, "twice", c.AddUser(ctx, "ANA@example.test", "another password"), ErrUserExists)
	want(t, "short password", c.AddUser(ctx, "b@example.test", "1234567"), ErrBadPassword)
	for _, bad := range []string{"", "ana", "@example.test", "ana@", "a@b@c", "a na@example.test", "an\u0430@example.test", "a\n@example.test"} {
		want(t, bad, c.AddUser(ctx, bad, "a good password"), ErrBadEmail)
	}
	token := c.in(t, "ana@example.test")
	want(t, "remove", c.RemoveUser(ctx, "Ana@example.test"), nil)
	_, err := c.Session(ctx, token, home)
	want(t, "session of a removed account", err, ErrNotSignedIn)
	want(t, "remove again", c.RemoveUser(ctx, "ana@example.test"), ErrNoSuchUser)
}

func TestSignInWithApple(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")

	// The first time links the account with that email; from then on Apple's id finds it, whatever the email.
	token, first, err := c.withApple(nil)
	want(t, "first", err, nil)
	if s, err := c.Session(ctx, token, home); err != nil || s.User.ID != first.ID || *first.Email != "ana@example.test" {
		t.Errorf("%+v, %v", s, err)
	}
	_, again, err := c.withApple(map[string]any{"email": "relay@example.test"})
	want(t, "again", err, nil)
	if again.ID != first.ID {
		t.Error("Apple's id led to another account")
	}
	_, again, err = c.withApple(map[string]any{"email": nil})
	want(t, "without an email", err, nil)
	if again.ID != first.ID {
		t.Error("Apple's id led to another account")
	}
	// The password still works.
	c.in(t, "ana@example.test")
}

func TestAppleLinksOnlyWhatBothSidesConfirmed(t *testing.T) {
	t.Parallel()
	c := newService(t)
	c.add(t, "ana@example.test")
	c.exec(t, `insert into auth.users (email) values ('unconfirmed@example.test')`)
	c.exec(t, `insert into auth.users (email, email_confirmed_at, apple_user_id) values ('linked@example.test', now(), '009.first')`)

	for name, change := range map[string]map[string]any{
		"Apple didn't verify it":  {"email_verified": false},
		"Apple doesn't say":       {"email_verified": nil},
		"ours isn't confirmed":    {"email": "unconfirmed@example.test"},
		"linked to another Apple": {"email": "linked@example.test"},
		"no account":              {"email": "nobody@example.test"},
		"no email":                {"email": nil},
	} {
		token, _, err := c.withApple(change)
		want(t, name, err, ErrSignUpClosed)
		if token != "" {
			t.Errorf("%s: got a token", name)
		}
	}
	var linked, users int
	c.d.Owner.QueryRow(context.Background(), `select count(apple_user_id), count(*) from auth.users`).Scan(&linked, &users)
	if linked != 1 || users != 3 {
		t.Errorf("%d linked of %d accounts, want 1 of 3", linked, users)
	}
	_, _, err := c.SignInWithApple(context.Background(), "x.y.z", testNonce, home)
	want(t, "a bad token", err, ErrAppleToken)
}

func TestFirstAppleSignInTwiceAtOnce(t *testing.T) {
	t.Parallel()
	c := newService(t)
	c.add(t, "ana@example.test")
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			if _, _, err := c.withApple(nil); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
}

func TestSignUpIsClosed(t *testing.T) {
	t.Parallel()
	c := newService(t)
	want(t, "sign up", c.SignUp(home), ErrSignUpClosed)
}

func tooMany(err error) bool { _, ok := errors.AsType[TooManyAttempts](err); return ok }

func TestGuessingOneAccount(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	guess := func(email string, from netip.Addr) error {
		_, _, err := c.SignIn(ctx, email, "a guess", from)
		return err
	}
	// The same for an account that doesn't exist, or the limit would tell which do.
	for _, email := range []string{"ana@example.test", "nobody@example.test"} {
		for range 10 {
			want(t, email, guess(email, stranger), ErrCredentials)
		}
		if err := guess(email, stranger); !tooMany(err) {
			t.Errorf("%s: guess 11: %v", email, err)
		}
	}
	// Not even the right password now, or the limit would be useless.
	if _, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", stranger); !tooMany(err) {
		t.Errorf("right password after too many guesses: %v", err)
	}
	// Ana, elsewhere, isn't held up.
	c.in(t, "ana@example.test")

	// The stranger keeps at it for hours, as fast as the limits let them. Ana gets in all the same, also from
	// an address she never used.
	for hour := range 5 {
		for range 60 {
			c.pass(time.Minute)
			guess("ana@example.test", stranger)
		}
		new := netip.AddrFrom4([4]byte{203, 0, 113, byte(hour)})
		if _, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", new); err != nil {
			t.Errorf("hour %d: %v", hour, err)
		}
	}
}

func TestGuessingTogetherFromManyAddresses(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	c.in(t, "ana@example.test") // from home, before it starts
	guesses, refused := 0, 0
	for i := range 200 {
		_, _, err := c.SignIn(ctx, "ana@example.test", "a guess", netip.AddrFrom4([4]byte{10, 0, 0, byte(i)}))
		if tooMany(err) {
			refused++
		} else {
			guesses++
		}
	}
	if guesses != 40 || refused != 160 {
		t.Errorf("%d guesses got through and %d didn't, want 40 and 160", guesses, refused)
	}
	c.in(t, "ana@example.test") // at home nothing is wrong
	if _, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", stranger); !tooMany(err) {
		t.Errorf("elsewhere: %v", err)
	}
	c.pass(31 * time.Second) // and elsewhere it's over soon after they stop
	if _, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", stranger); err != nil {
		t.Errorf("elsewhere, 31 s later: %v", err)
	}
}

// One customer often has 256 or more of the networks that count as one address.
func TestNeighbouringNetworksDontLockTheOwnerOut(t *testing.T) {
	t.Parallel()
	for name, network := range map[string]func(i int) netip.Addr{
		"a /56": func(i int) netip.Addr { return netip.AddrFrom16([16]byte{0x20, 0x01, 0x0d, 0xb8, 7: byte(i)}) },
		"a /48": func(i int) netip.Addr {
			return netip.AddrFrom16([16]byte{0x20, 0x01, 0x0d, 0xb8, 6: byte(i), 7: byte(i >> 8)})
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newService(t)
			ctx := context.Background()
			c.add(t, "ana@example.test")
			guess := func(i int) {
				if _, _, err := c.SignIn(ctx, "ana@example.test", "a guess", network(i%256)); !tooMany(err) {
					want(t, "a guess", err, ErrCredentials)
				}
			}
			for i := range 256 {
				guess(i)
			}
			for hour := range 5 {
				for i := range 360 {
					c.pass(10 * time.Second)
					guess(i)
				}
				new := netip.AddrFrom4([4]byte{203, 0, 113, byte(hour)})
				if _, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", new); err != nil {
					t.Errorf("hour %d: the owner, elsewhere: %v", hour, err)
				}
			}
			// Nor may they ask for more than their share of everything.
			asked := 0
			for i := range 4 * 256 {
				if !tooMany(c.SignUp(network(i % 256))) {
					asked++
				}
			}
			if asked > 120 {
				t.Errorf("%d requests at once", asked)
			}
		})
	}
}

// Whoever rents a few servers has a few /48s. The owner, at a new address, must still get in: always while there
// are two, and soon again while there are five.
func TestAFewWideNetworksDontLockTheOwnerOut(t *testing.T) {
	for _, test := range []struct{ networks, patience int }{{2, 0}, {5, 45}} {
		now := time.Unix(1_800_000_000, 0)
		a := newAttempts(func() time.Time { return now })
		for minute := range 5 * 60 {
			for i := range test.networks * 40 {
				from := netip.AddrFrom16([16]byte{0x20, 0x01, 0x0d, 0xb8, 5: byte(i % test.networks), 6: byte(i / test.networks)})
				a.onAccount("ana@example.test", from, false) // every guess is wrong
			}
			done, err := a.onAccount("ana@example.test", netip.AddrFrom4([4]byte{203, 0, 113, 1}), false)
			if err == nil {
				done(notChecked)
			} else if minute >= test.patience {
				t.Fatalf("%d networks, minute %d: %v", test.networks, minute, err)
			}
			now = now.Add(time.Minute)
		}
	}
}

// Guessers with the same provider as the owner share the wider networks with them. Where the owner is known, that
// must not hold them up.
func TestNeighboursDontLockTheOwnerOutAtHome(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	home := netip.MustParseAddr("2001:db8:0:1::1")
	for name, hasSession := range map[string]bool{"signed in before": false, "has a session": true} {
		a := newAttempts(func() time.Time { return now })
		if !hasSession {
			done, err := a.onAccount("ana@example.test", home, false)
			want(t, name, err, nil)
			done(signedIn)
		}
		for minute := range 3 * 60 {
			for i := range 80 { // from two other /56s and from the owner's own
				from := netip.AddrFrom16([16]byte{0x20, 0x01, 0x0d, 0xb8, 6: byte(i % 3), 7: byte(2 + i/3)})
				a.onAccount("ana@example.test", from, false) // every guess is wrong
			}
			done, err := a.onAccount("ana@example.test", home, hasSession)
			if err != nil {
				t.Fatalf("%s, minute %d: %v", name, minute, err)
			}
			done(notChecked)
			now = now.Add(time.Minute)
		}
	}
}

// Attempts that are refused in the small network must not use up the wide one for the neighbours.
func TestRefusedAttemptsDontCount(t *testing.T) {
	a := newAttempts(time.Now)
	try := func(from string) error {
		_, err := a.onAccount("ana@example.test", netip.MustParseAddr(from), false)
		return err
	}
	for i := range 100 {
		if err := try("2001:db8::1"); tooMany(err) != (i >= 10) {
			t.Fatalf("attempt %d: %v", i, err)
		}
	}
	want(t, "in the same /56", try("2001:db8:0:1::1"), nil)
	want(t, "in the same /48", try("2001:db8:0:100::1"), nil)
}

// What the program remembers is gone after a restart. Where the owner is signed in, that must not lock them out.
func TestKnownAfterARestart(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	c.add(t, "ana@example.test")
	c.in(t, "ana@example.test")
	signIn := func(from netip.Addr) error {
		_, _, err := c.SignIn(ctx, "ana@example.test", "password of ana@example.test", from)
		return err
	}
	restart := func() {
		c.attempts = newAttempts(func() time.Time { return c.now })
		for i := range 60 {
			c.SignIn(ctx, "ana@example.test", "a guess", netip.AddrFrom4([4]byte{10, 0, 0, byte(i)}))
		}
	}
	restart()
	if err := signIn(stranger); !tooMany(err) {
		t.Errorf("elsewhere: %v", err)
	}
	want(t, "where she signed in", signIn(home), nil)

	// The phone is used elsewhere since: that is what counts.
	c.exec(t, `delete from auth.sessions`)
	token := c.in(t, "ana@example.test")
	c.exec(t, `update auth.sessions set last_used_at = now() - interval '2 days'`)
	moved := netip.MustParseAddr("2001:db8:1:2:3::4")
	if _, err := c.Session(ctx, token, moved); err != nil {
		t.Fatal(err)
	}
	restart()
	want(t, "where the phone is now", signIn(netip.MustParseAddr("2001:db8:1:2::1")), nil)
	if err := signIn(home); !tooMany(err) {
		t.Errorf("where nothing is signed in any more: %v", err)
	}
	c.exec(t, `update auth.sessions set expires_at = now()`)
	restart()
	if err := signIn(moved); !tooMany(err) {
		t.Errorf("with an expired session: %v", err)
	}
}

func TestOneAddressAsksTooMuch(t *testing.T) {
	t.Parallel()
	c := newService(t)
	ctx := context.Background()
	// Many accounts from one IPv6 network, which counts as one address.
	for i := range 31 {
		from := netip.AddrFrom16([16]byte{0x20, 0x01, 0x0d, 0xb8, 15: byte(i)})
		_, _, err := c.SignIn(ctx, string(rune('a'+i%26))+string(rune('a'+i/26))+"@example.test", "a guess", from)
		if tooMany(err) != (i == 30) {
			t.Errorf("attempt %d: %v", i, err)
		}
	}
	from := netip.MustParseAddr("2001:db8::ffff")
	if _, _, err := c.SignInWithApple(ctx, "x", testNonce, from); !tooMany(err) {
		t.Errorf("Apple: %v", err)
	}
	if err := c.SignUp(from); !tooMany(err) {
		t.Errorf("sign up: %v", err)
	}
	if err := c.SignUp(netip.MustParseAddr("2001:db8:0:1::1")); tooMany(err) {
		t.Errorf("the network next to it: %v", err)
	}
}

func TestRightPasswordsDontCount(t *testing.T) {
	t.Parallel()
	c := newService(t)
	c.add(t, "ana@example.test")
	for range 40 {
		c.in(t, "ana@example.test")
		c.pass(10 * time.Second)
	}
}
