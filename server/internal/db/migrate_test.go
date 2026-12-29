package db_test

import (
	"context"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"testing/fstest"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// Enough of the real thing for setting the login passwords, which every run ends with.
func files(sql map[string]string) fstest.MapFS {
	m := fstest.MapFS{"1_roles.sql": {Data: []byte(`do $$ begin
		if not exists (select 1 from pg_roles where rolname = 'merinde_api') then create role merinde_api login noinherit; end if;
		if not exists (select 1 from pg_roles where rolname = 'merinde_backend') then create role merinde_backend login noinherit; end if;
	end $$;`)}}
	for name, text := range sql {
		m[name] = &fstest.MapFile{Data: []byte(text)}
	}
	return m
}

func migrate(t *testing.T, url string, f fstest.MapFS) (n int, err error) {
	testdb.WithRolesLocked(t, func() { n, err = db.Migrate(context.Background(), url, f, slog.New(slog.DiscardHandler)) })
	return n, err
}

func text(t *testing.T, url, query string) (s string) {
	t.Helper()
	ctx := context.Background()
	c, err := pgx.Connect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close(ctx)
	if err := c.QueryRow(ctx, query).Scan(&s); err != nil {
		t.Fatal(err)
	}
	return s
}

func TestMigrateInOrderAndOnce(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	f := files(map[string]string{
		"3_second.sql": `insert into t values ('second');`,
		"2_first.sql":  `create table t (word text); insert into t values ('first');`,
	})
	if n, err := migrate(t, url, f); n != 3 || err != nil {
		t.Fatalf("first run: %d, %v", n, err)
	}
	if n, err := migrate(t, url, f); n != 0 || err != nil {
		t.Fatalf("second run: %d, %v", n, err)
	}
	f["4_third.sql"] = &fstest.MapFile{Data: []byte(`insert into t values ('third');`)}
	if n, err := migrate(t, url, f); n != 1 || err != nil {
		t.Fatalf("one more file: %d, %v", n, err)
	}
	if got := text(t, url, `select string_agg(word, ' ' order by ctid) from t`); got != "first second third" {
		t.Errorf("got %q", got)
	}
}

func TestLateMigrationIsRefused(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	f := files(map[string]string{"2_a.sql": `create table a ();`, "5_b.sql": `create table b ();`})
	if _, err := migrate(t, url, f); err != nil {
		t.Fatal(err)
	}
	f["4_late.sql"] = &fstest.MapFile{Data: []byte(`create table late ();`)}
	f["6_new.sql"] = &fstest.MapFile{Data: []byte(`create table new ();`)}
	if n, err := migrate(t, url, f); n != 0 || err == nil || !strings.Contains(err.Error(), "4_late.sql is new, but sorts before 5_b.sql") {
		t.Errorf("got %d, %v", n, err)
	}
	if got := text(t, url, `select concat_ws(' ', to_regclass('late'), to_regclass('new'))`); got != "" {
		t.Errorf("applied all the same: %q", got)
	}
	f["7_late.sql"] = f["4_late.sql"]
	delete(f, "4_late.sql")
	if n, err := migrate(t, url, f); n != 2 || err != nil {
		t.Errorf("renamed: %d, %v", n, err)
	}
	// An older version of the program, without the last file, still starts.
	delete(f, "7_late.sql")
	if n, err := migrate(t, url, f); n != 0 || err != nil {
		t.Errorf("an older version: %d, %v", n, err)
	}
}

func TestFailedMigrationLeavesNothingBehind(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	f := files(map[string]string{
		"2_good.sql":  `create table good ();`,
		"3_bad.sql":   "create table half ();\nselect 1;\nselect nonsense;",
		"4_later.sql": `create table later ();`,
	})
	n, err := migrate(t, url, f)
	if n != 2 || err == nil || !strings.Contains(err.Error(), "3_bad.sql:3") {
		t.Fatalf("got %d, %v; want 2 applied and the file with its line", n, err)
	}
	if got := text(t, url, `select concat_ws(' ', to_regclass('good'), to_regclass('half'), to_regclass('later'))`); got != "good" {
		t.Errorf("tables left: %q, want only good", got)
	}
	// Repaired, it goes on from there.
	f["3_bad.sql"] = &fstest.MapFile{Data: []byte(`create table half ();`)}
	if n, err := migrate(t, url, f); n != 2 || err != nil {
		t.Errorf("after the repair: %d, %v", n, err)
	}
}

func TestChangedMigrationIsRefused(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	f := files(map[string]string{"2_a.sql": `create table a ();`})
	if _, err := migrate(t, url, f); err != nil {
		t.Fatal(err)
	}
	f["2_a.sql"] = &fstest.MapFile{Data: []byte(`create table b ();`)}
	if _, err := migrate(t, url, f); err == nil || !strings.Contains(err.Error(), "was changed after it was applied") {
		t.Errorf("got %v", err)
	}
}

func TestMigrationCantCommitItself(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	if _, err := migrate(t, url, files(map[string]string{"2_a.sql": `create table a (); commit;`})); err == nil {
		t.Error("a migration that commits was accepted")
	}
}

func TestTwoStartsAtOnce(t *testing.T) {
	t.Parallel()
	url := testdb.Empty(t)
	f := files(map[string]string{"2_slow.sql": `create table t (); select pg_sleep(0.3);`})
	var wg sync.WaitGroup
	counts := make([]int, 4)
	testdb.WithRolesLocked(t, func() {
		for i := range counts {
			wg.Go(func() {
				var err error
				if counts[i], err = db.Migrate(context.Background(), url, f, slog.New(slog.DiscardHandler)); err != nil {
					t.Error(err)
				}
			})
		}
		wg.Wait()
	})
	total := 0
	for _, n := range counts {
		total += n
	}
	if total != 2 {
		t.Errorf("applied %v, want 2 files in all", counts)
	}
}
