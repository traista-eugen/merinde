package db

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"maps"
	"slices"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// Any number, as long as nothing else in this database locks it.
const migrationLock = 20261028190000

// Migrate applies the files that aren't applied yet, in the order of their names, each in its own transaction,
// and then sets up the program's logins. A second program that starts meanwhile waits, and then
// finds nothing left to do. It returns how many files it applied.
func Migrate(ctx context.Context, ownerURL string, files fs.FS, log *slog.Logger) (int, error) {
	owner, err := connectOwner(ctx, ownerURL)
	if err != nil {
		return 0, err
	}
	// Closing the connection also gives back the lock.
	defer owner.Close(context.WithoutCancel(ctx))

	if _, err := owner.Exec(ctx, `select pg_advisory_lock($1)`, int64(migrationLock)); err != nil {
		return 0, fmt.Errorf("wait for another start: %w", err)
	}
	applied, err := applyFiles(ctx, owner, files, log)
	if err != nil {
		return applied, err
	}
	return applied, setUpLogins(ctx, owner)
}

func connectOwner(ctx context.Context, ownerURL string) (*pgx.Conn, error) {
	c, err := pgx.ParseConfig(ownerURL)
	if err != nil {
		return nil, errBadURL
	}
	return pgx.ConnectConfig(ctx, c)
}

func applyFiles(ctx context.Context, owner *pgx.Conn, files fs.FS, log *slog.Logger) (int, error) {
	_, err := owner.PgConn().Exec(ctx, `
		set client_min_messages to warning;
		create schema if not exists migrations;
		create table if not exists migrations.applied (
			name text primary key,
			sha256 bytea not null,
			applied_at timestamptz not null default now()
		)`).ReadAll()
	if err != nil {
		return 0, err
	}
	done := map[string][]byte{}
	rows, err := owner.Query(ctx, `select name, sha256 from migrations.applied`)
	if err != nil {
		return 0, err
	}
	var name string
	var sum []byte
	if _, err := pgx.ForEachRow(rows, []any{&name, &sum}, func() error {
		done[name] = bytes.Clone(sum)
		return nil
	}); err != nil {
		return 0, err
	}

	names, err := fs.Glob(files, "*.sql") // sorted
	if err != nil {
		return 0, err
	}
	// A fresh database would run such a file in the middle. Run last here, it could fail, or put an older version of
	// a function or an access rule in place of a newer one.
	if len(done) > 0 {
		newest := slices.Max(slices.Collect(maps.Keys(done)))
		for _, name := range names {
			if _, ok := done[name]; !ok && name < newest {
				return 0, fmt.Errorf("%s is new, but sorts before %s, which this database has already; give it a later time in its name", name, newest)
			}
		}
	}
	applied := 0
	for _, name := range names {
		sql, err := fs.ReadFile(files, name)
		if err != nil {
			return applied, err
		}
		sum := sha256.Sum256(sql)
		if before, ok := done[name]; ok {
			delete(done, name)
			if !bytes.Equal(before, sum[:]) {
				return applied, fmt.Errorf("%s was changed after it was applied to this database; put the change in a new migration", name)
			}
			continue
		}
		err = pgx.BeginFunc(ctx, owner, func(tx pgx.Tx) error {
			// The simple protocol: a file has many statements.
			if _, err := tx.Conn().PgConn().Exec(ctx, string(sql)).ReadAll(); err != nil {
				return err
			}
			if status := tx.Conn().PgConn().TxStatus(); status != 'T' {
				return errors.New("a migration can't commit or roll back itself")
			}
			_, err := tx.Exec(ctx, `insert into migrations.applied (name, sha256) values ($1, $2)`, name, sum[:])
			return err
		})
		if err != nil {
			return applied, fmt.Errorf("%s%s: %w", name, lineOf(sql, err), err)
		}
		applied++
		log.InfoContext(ctx, "applied a migration", "name", name)
	}
	if len(done) > 0 {
		// After going back to an older version of the program. Most migrations only add, so it can work.
		log.WarnContext(ctx, "the database has migrations this version doesn't know", "count", len(done))
	}
	return applied, nil
}

// lineOf turns Postgres's character position into ":<line>".
func lineOf(sql []byte, err error) string {
	pg, ok := errors.AsType[*pgconn.PgError](err)
	if !ok || pg.Position < 1 {
		return ""
	}
	line := 1
	for i, r := range []rune(string(sql)) {
		if i >= int(pg.Position)-1 {
			break
		}
		if r == '\n' {
			line++
		}
	}
	return fmt.Sprintf(":%d", line)
}
