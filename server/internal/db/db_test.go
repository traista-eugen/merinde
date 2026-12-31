package db_test

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// people makes n users, each with a household of their own, named after them.
func people(t *testing.T, d *testdb.Database, n int) []pgtype.UUID {
	t.Helper()
	ids := make([]pgtype.UUID, n)
	for i := range ids {
		err := d.Owner.QueryRow(context.Background(), `
			with u as (insert into auth.users (email) values ($1) returning id),
			  h as (insert into public.household (name) values ($2) returning id),
			  m as (insert into public.member (household_id, user_id, role) select h.id, u.id, 'owner' from h, u)
			select id from u`, fmt.Sprintf("p%d@example.test", i), fmt.Sprintf("home %d", i)).Scan(&ids[i])
		if err != nil {
			t.Fatal(err)
		}
	}
	return ids
}

func households(ctx context.Context, tx db.Tx) (names string, err error) {
	err = tx.QueryRow(ctx, `select coalesce(string_agg(name, ','), '') from public.household`).Scan(&names)
	return names, err
}

func code(err error) string {
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok {
		return pg.Code
	}
	return fmt.Sprint(err)
}

func TestAsUserSeesOnlyTheirOwn(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	ids := people(t, d, 2)
	for i, id := range ids {
		err := d.AsUser(ctx, id, func(tx db.Tx) error {
			got, err := households(ctx, tx)
			if want := fmt.Sprintf("home %d", i); got != want {
				t.Errorf("user %d sees %q, want %q", i, got, want)
			}
			return err
		})
		if err != nil {
			t.Error(err)
		}
	}
}

func TestAsUserNeedsAUser(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	err := d.AsUser(context.Background(), pgtype.UUID{}, func(db.Tx) error {
		t.Error("ran without a user")
		return nil
	})
	if err == nil {
		t.Error("no error")
	}
}

// Whatever SQL runs in a request, it can't become a role with more rights.
func TestRequestCantLeaveItsRole(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	id := people(t, d, 1)[0]
	for _, sql := range []string{
		`set role service_role`,
		`select set_config('role', 'merinde_backend', true)`,
		`select set_config('role', 'merinde', true)`,
		`set session authorization merinde`,
		`select 1 from auth.users`,
		`select 1 from auth.sessions`,
		`create temporary table t ()`,
		// Out of the role is no way to more either: the login itself has no rights.
		`select set_config('role', 'none', true), count(*) from public.household`,
	} {
		err := d.AsUser(ctx, id, func(tx db.Tx) error {
			if _, err := tx.Exec(ctx, db.SQL(sql)); err != nil {
				return err
			}
			_, err := tx.Exec(ctx, `select 1 from public.household`)
			return err
		})
		if code(err) != "42501" {
			t.Errorf("%s: got %v, want permission denied", sql, err)
		}
	}
}

// Every way a transaction can end has to give back a connection without a user. The pool is emptied to one
// connection, so each step gets the one the step before used.
func TestNothingStaysOnTheConnection(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	ids := people(t, d, 2)

	hold := make(chan struct{})
	var held, free sync.WaitGroup
	held.Add(7)
	for range 7 {
		free.Go(func() {
			arrived := sync.OnceFunc(held.Done)
			defer arrived() // also when there was no connection, or the test would wait forever
			if err := d.AsUser(ctx, ids[1], func(db.Tx) error { arrived(); <-hold; return nil }); err != nil {
				t.Error(err)
			}
		})
	}
	held.Wait()
	defer free.Wait()
	defer close(hold)

	leftover := func(after string) {
		t.Helper()
		// Not through AsUser, which would set its own user: the plain connection.
		var user, role string
		err := db.Requests(d.DB).QueryRow(ctx,
			`select coalesce(current_setting('merinde.user_id', true), ''), current_user::text`).Scan(&user, &role)
		if err != nil {
			t.Fatalf("after %s: %v", after, err)
		}
		if user != "" || role != "merinde_api" {
			t.Errorf("after %s the connection has user %q and role %q", after, user, role)
		}
		if _, err := db.Requests(d.DB).Exec(ctx, `select 1 from public.household`); code(err) != "42501" {
			t.Errorf("after %s the plain connection can read households: %v", after, err)
		}
	}

	leftover("nothing")
	if err := d.AsUser(ctx, ids[0], func(db.Tx) error { return nil }); err != nil {
		t.Error(err)
	}
	leftover("a commit")

	boom := errors.New("boom")
	if err := d.AsUser(ctx, ids[0], func(db.Tx) error { return boom }); !errors.Is(err, boom) {
		t.Error(err)
	}
	leftover("an error")

	err := d.AsUser(ctx, ids[0], func(tx db.Tx) error { _, err := tx.Exec(ctx, `select 1/0`); return err })
	if code(err) != "22012" {
		t.Error(err)
	}
	leftover("a database error")

	err = d.AsUser(ctx, ids[0], func(tx db.Tx) error { tx.Exec(ctx, `select 1/0`); return nil })
	if err == nil {
		t.Error("a request that ignored a database error was taken as saved")
	}
	leftover("an ignored database error")

	func() {
		defer func() {
			if recover() == nil {
				t.Error("the panic was swallowed")
			}
		}()
		d.AsUser(ctx, ids[0], func(db.Tx) error { panic("boom") })
	}()
	leftover("a panic")

	short, cancel := context.WithTimeout(ctx, 50*time.Millisecond)
	defer cancel()
	err = d.AsUser(short, ids[0], func(tx db.Tx) error { _, err := tx.Exec(short, `select pg_sleep(5)`); return err })
	if err == nil {
		t.Error("the request outlived its time")
	}
	leftover("a cancelled request")
}

func TestManyUsersAtOnce(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	ids := people(t, d, 5)
	var wg sync.WaitGroup
	for worker := range 40 {
		wg.Go(func() {
			for round := range 25 {
				me := (worker + round) % len(ids)
				want := fmt.Sprintf("home %d", me)
				err := d.AsUser(ctx, ids[me], func(tx db.Tx) error {
					for range 2 {
						if got, err := households(ctx, tx); err != nil || got != want {
							return fmt.Errorf("user %d sees %q: %w", me, got, err)
						}
					}
					switch round % 5 {
					case 3:
						tx.Exec(ctx, `select 1/0`)
						return pgx.ErrNoRows
					case 4:
						return pgx.ErrNoRows
					}
					return nil
				})
				if err != nil && err != pgx.ErrNoRows {
					t.Error(err)
				}
			}
		})
	}
	wg.Wait()
}

func TestAnErrorUndoesTheRequest(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	id := people(t, d, 1)[0]
	rename := func(name string, result error) {
		d.AsUser(ctx, id, func(tx db.Tx) error {
			if _, err := tx.Exec(ctx, `update public.household set name = $1`, name); err != nil {
				t.Error(err)
			}
			return result
		})
	}
	rename("kept", nil)
	rename("undone", errors.New("boom"))
	var name string
	if err := d.Owner.QueryRow(ctx, `select name from public.household`).Scan(&name); err != nil || name != "kept" {
		t.Errorf("got %q, %v", name, err)
	}
}

func TestWrongOwnerPassword(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	bad := strings.Replace(d.URL, ":check-only@", ":wrong@", 1)
	if bad == d.URL {
		t.Skip("another test password")
	}
	if _, err := db.Open(context.Background(), bad); err == nil || strings.Contains(err.Error(), "wrong@") {
		t.Errorf("got %v", err)
	}
}

type ours struct{}

func (ours) Error() string   { return "secret" }
func (ours) LogText() string { return "ours" }

func TestSafeErrorKeepsOnlySafeWords(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	var n int
	encoding := d.Backend().QueryRow(context.Background(), `select $1::int`, "secret").Scan(&n)
	if encoding == nil || !strings.Contains(encoding.Error(), "secret") {
		t.Fatalf("pgx doesn't quote the value any more: %v", encoding)
	}
	closed, cancel := context.WithCancel(context.Background())
	cancel()
	for want, err := range map[string]error{
		"":                                nil,
		"*errors.errorString":             errors.New("secret"),
		"ours":                            fmt.Errorf("secret: %w", ours{}),
		"ours: *errors.errorString":       errors.Join(ours{}, errors.New("secret")),
		"context canceled":                d.Backend().Ping(closed),
		"no rows in result set":           fmt.Errorf("secret: %w", pgx.ErrNoRows),
		"no space left on device":         fmt.Errorf("secret: %w", &os.PathError{Op: "write", Path: "secret", Err: syscall.ENOSPC}),
		"*strconv.NumError":               &strconv.NumError{Func: "secret", Err: nil},
		"dial tcp 192.0.2.1:1: no way in": fmt.Errorf("secret: %w", &net.OpError{Op: "dial", Net: "tcp", Addr: &net.TCPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 1}, Err: errors.New("no way in")}),
	} {
		if got := db.SafeError(err); got != want {
			t.Errorf("got %q, want %q", got, want)
		}
	}
	if got := db.SafeError(fmt.Errorf("read: %w", encoding)); got == "" || strings.Contains(got, "secret") {
		t.Errorf("an argument that can't be converted: %q", got)
	}
}

func TestSafeErrorKeepsValuesOut(t *testing.T) {
	t.Parallel()
	d := testdb.New(t)
	ctx := context.Background()
	add := func() error {
		_, err := d.Backend().Exec(ctx, `insert into auth.users (email) values ('ana@example.test')`)
		return err
	}
	if err := add(); err != nil {
		t.Fatal(err)
	}
	got := db.SafeError(fmt.Errorf("add: %w", add()))
	if got != "postgres error 23505 table=users constraint=users_email_key" {
		t.Errorf("got %q", got)
	}
}
