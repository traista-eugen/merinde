// Package db is the way to Postgres: migrations, the two logins the program works with, and requests that run
// as the signed-in user.
package db

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
)

// DB holds one pool per login. A request can't reach the backend's rights by any SQL: Postgres refuses, because
// merinde_api isn't a member of the other roles.
type DB struct {
	requests *pgxpool.Pool
	backend  *pgxpool.Pool
}

// Open connects with the two logins derived from the owner's address. Run Migrate first: it makes them.
func Open(ctx context.Context, ownerURL string) (*DB, error) {
	requests, err := openPool(ctx, ownerURL, apiLogin, 8)
	if err != nil {
		return nil, err
	}
	backend, err := openPool(ctx, ownerURL, backendLogin, 4)
	if err != nil {
		requests.Close()
		return nil, err
	}
	d := &DB{requests: requests, backend: backend}
	if err := d.Check(ctx); err != nil {
		d.Close()
		return nil, err
	}
	return d, nil
}

func openPool(ctx context.Context, ownerURL, login string, max int32) (*pgxpool.Pool, error) {
	c, err := pgxpool.ParseConfig(ownerURL)
	if err != nil {
		return nil, errBadURL
	}
	if c.ConnConfig.Password, err = loginPassword(c.ConnConfig.Password, login); err != nil {
		return nil, err
	}
	c.ConnConfig.User = login
	c.ConnConfig.ConnectTimeout = 5 * time.Second
	c.MaxConns = max
	c.MaxConnIdleTime = 5 * time.Minute
	for name, value := range map[string]string{
		"application_name": "merinde",
		"timezone":         "UTC",
		// A request that hangs gives its connection and its locks back. Never wait for something outside the
		// database (an AI answer, a file) inside a transaction.
		"statement_timeout":                   "15s",
		"idle_in_transaction_session_timeout": "15s",
	} {
		c.ConnConfig.RuntimeParams[name] = value
	}
	return pgxpool.NewWithConfig(ctx, c)
}

func (d *DB) Close() {
	d.requests.Close()
	d.backend.Close()
}

// Check asks the database for an answer with both logins.
func (d *DB) Check(ctx context.Context) error {
	return errors.Join(d.requests.Ping(ctx), d.backend.Ping(ctx))
}

// Backend is for the few named operations that need more than a member may do. On its own it reaches only
// accounts and sessions.
func (d *DB) Backend() *pgxpool.Pool { return d.backend }

// SQL is the text of a statement. A constant becomes one by itself, but a string made at run time doesn't, so the
// compiler stops anyone who puts a value into the text. Values are arguments: $1.
type SQL string

// Tx is what a request may do inside its transaction. Committing isn't its business.
type Tx struct{ tx pgx.Tx }

func (t Tx) Exec(ctx context.Context, sql SQL, args ...any) (pgconn.CommandTag, error) {
	return t.tx.Exec(ctx, string(sql), args...)
}

func (t Tx) Query(ctx context.Context, sql SQL, args ...any) (pgx.Rows, error) {
	return t.tx.Query(ctx, string(sql), args...)
}

func (t Tx) QueryRow(ctx context.Context, sql SQL, args ...any) pgx.Row {
	return t.tx.QueryRow(ctx, string(sql), args...)
}

// Try runs fn inside the transaction so that an error undoes only what fn did. The transaction goes on.
func (t Tx) Try(ctx context.Context, fn func(Tx) error) error {
	return pgx.BeginFunc(ctx, t.tx, func(inner pgx.Tx) error { return fn(Tx{inner}) })
}

var errNoUser = errors.New("db: a request needs a user")

// AsUser runs fn in one transaction as the role `authenticated`, with auth.uid() returning user. Row Level
// Security then decides what fn sees. An error or panic in fn undoes everything.
//
// The role and the user are set for this transaction only (the third argument of set_config), so the connection
// goes back to the pool without them, and every transaction sets its own before anything else runs.
func (d *DB) AsUser(ctx context.Context, user pgtype.UUID, fn func(Tx) error) error {
	if !user.Valid {
		return errNoUser
	}
	return pgx.BeginFunc(ctx, d.requests, func(tx pgx.Tx) error {
		_, err := tx.Exec(ctx,
			`select set_config('merinde.user_id', $1, true), set_config('role', 'authenticated', true)`, user.String())
		if err != nil {
			return fmt.Errorf("db: become the user: %w", err)
		}
		return fn(Tx{tx})
	})
}

// AsOwner runs fn in one transaction as the database's owner. Only for the commands someone types on the server:
// the running program can't do what the owner can.
func AsOwner(ctx context.Context, ownerURL string, fn func(pgx.Tx) error) error {
	owner, err := connectOwner(ctx, ownerURL)
	if err != nil {
		return err
	}
	defer owner.Close(context.WithoutCancel(ctx))
	return pgx.BeginFunc(ctx, owner, fn)
}

// AsService runs fn in one transaction as the role `service_role`, for the backend's own work: AI settings, usage
// and clean-up. Row Level Security doesn't hold it back, so nothing a request says may choose the rows here
// without a check of its own.
func (d *DB) AsService(ctx context.Context, fn func(Tx) error) error {
	return pgx.BeginFunc(ctx, d.backend, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `set local role service_role`); err != nil {
			return fmt.Errorf("db: become the service: %w", err)
		}
		return fn(Tx{tx})
	})
}

// SafeError describes an error for the log without what someone typed. A Postgres message can quote that, so of
// those it keeps only the code and the names of our own tables and constraints. pgx quotes a value that it can't
// convert, and any other error might too, so words are kept only of kinds known to be safe, and of errors that say
// so themselves with LogText. Of the rest there is the type.
func SafeError(err error) string {
	if err == nil {
		return ""
	}
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok {
		s := "postgres error " + pg.Code
		if pg.TableName != "" {
			s += " table=" + pg.TableName
		}
		if pg.ConstraintName != "" {
			s += " constraint=" + pg.ConstraintName
		}
		return s
	}
	for _, known := range []error{context.Canceled, context.DeadlineExceeded, io.EOF, io.ErrUnexpectedEOF,
		pgx.ErrNoRows, pgx.ErrTooManyRows, pgx.ErrTxClosed, pgx.ErrTxCommitRollback, pgconn.ErrConnClosed, errNoUser} {
		if err == known {
			return err.Error()
		}
	}
	switch e := err.(type) {
	case interface{ LogText() string }:
		return e.LogText()
	case syscall.Errno: // the system's own words, such as "no space left on device"
		return e.Error()
	case *pgconn.ConnectError, *url.Error, *net.OpError, *net.DNSError: // addresses, all of them ours
		return e.Error()
	case interface{ Unwrap() error }:
		if inner := e.Unwrap(); inner != nil {
			return SafeError(inner)
		}
	case interface{ Unwrap() []error }:
		var all []string
		for _, inner := range e.Unwrap() {
			all = append(all, SafeError(inner))
		}
		return strings.Join(all, ": ")
	}
	return fmt.Sprintf("%T", err)
}
