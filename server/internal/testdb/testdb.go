// Package testdb gives a test its own migrated database. scripts/check-server.sh starts the Postgres for it;
// without MERINDE_TEST_DATABASE_URL these tests are skipped.
package testdb

import (
	"context"
	"crypto/rand"
	"log/slog"
	"net/url"
	"os"
	"strings"
	"sync"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/migrations"
)

const variable = "MERINDE_TEST_DATABASE_URL"

type Database struct {
	*db.DB
	// URL logs in as the owner.
	URL string
	// Owner is for preparing and inspecting rows. The owner isn't held back by Row Level Security.
	Owner *pgxpool.Pool
}

// New makes a migrated database that is dropped after the test. The first one in a test program migrates a
// template; all are copies of it.
func New(t testing.TB) *Database {
	t.Helper()
	ctx := context.Background()
	baseURL(t)
	template.once.Do(func() {
		var ownerURL string
		ownerURL, template.err = create(ctx, "")
		if template.err != nil {
			return
		}
		template.name = databaseName(ownerURL)
		template.err = migrate(t, ownerURL)
	})
	if template.err != nil {
		t.Fatal(template.err)
	}

	d := &Database{URL: temporary(t, template.name)}
	// Nothing left to apply, but a copy doesn't have the rights on the database itself.
	err := migrate(t, d.URL)
	if err != nil {
		t.Fatal(err)
	}
	if d.Owner, err = pgxpool.New(ctx, d.URL); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.Owner.Close)
	if d.DB, err = db.Open(ctx, d.URL); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.DB.Close)
	return d
}

func migrate(t testing.TB, ownerURL string) (err error) {
	WithRolesLocked(t, func() {
		_, err = db.Migrate(context.Background(), ownerURL, migrations.Files, slog.New(slog.DiscardHandler))
	})
	return err
}

// The template stays until the check removes its container.
var template struct {
	once sync.Once
	name string
	err  error
}

// Empty makes a database without our migrations, dropped after the test, and returns the owner's address.
func Empty(t testing.TB) string {
	t.Helper()
	baseURL(t)
	return temporary(t, "")
}

func temporary(t testing.TB, copyOf string) string {
	t.Helper()
	ctx := context.Background()
	ownerURL, err := create(ctx, copyOf)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := onServer(ctx, "drop database "+databaseName(ownerURL)+" with (force)"); err != nil {
			t.Error(err)
		}
	})
	return ownerURL
}

func create(ctx context.Context, copyOf string) (ownerURL string, err error) {
	u, err := url.Parse(os.Getenv(variable))
	if err != nil {
		return "", err
	}
	u.Path = "/test_" + strings.ToLower(rand.Text())
	sql := "create database " + databaseName(u.String())
	if copyOf != "" {
		sql += " template " + copyOf
	}
	return u.String(), onServer(ctx, sql)
}

func databaseName(ownerURL string) string { return ownerURL[strings.LastIndex(ownerURL, "/")+1:] }

func onServer(ctx context.Context, sql string) error {
	c, err := pgx.Connect(ctx, os.Getenv(variable))
	if err != nil {
		return err
	}
	defer c.Close(ctx)
	_, err = c.Exec(ctx, sql)
	return err
}

// WithRolesLocked runs one migration at a time across all test programs. The roles belong to the whole Postgres
// server, and two databases that set their passwords at once get in each other's way.
func WithRolesLocked(t testing.TB, fn func()) {
	t.Helper()
	ctx := context.Background()
	c, err := pgx.Connect(ctx, baseURL(t))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close(ctx)
	if _, err := c.Exec(ctx, `select pg_advisory_lock(1)`); err != nil {
		t.Fatal(err)
	}
	fn()
}

func baseURL(t testing.TB) string {
	t.Helper()
	base := os.Getenv(variable)
	if base == "" {
		t.Skip(variable + " isn't set; scripts/check-server.sh sets it")
	}
	return base
}

// UUID reads an id written in a test.
func UUID(t testing.TB, s string) pgtype.UUID {
	t.Helper()
	var id pgtype.UUID
	if err := id.Scan(s); err != nil {
		t.Fatal(err)
	}
	return id
}
