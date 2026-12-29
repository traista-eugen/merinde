package db_test

import (
	"context"
	"io/fs"
	"testing"
	"testing/fstest"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/testdb"
	"github.com/traista-eugen/merinde/server/migrations"
)

// Meals planned before #128 say who eats them. Whoever wasn't a member by then counts from now on.
func TestMealsFromBeforeLeftOut(t *testing.T) {
	t.Parallel()
	const last = "20261229130000_left_out.sql"
	names, err := fs.Glob(migrations.Files, "*.sql")
	if err != nil {
		t.Fatal(err)
	}
	f, all := fstest.MapFS{}, fstest.MapFS{}
	for _, name := range names {
		if name > last {
			continue
		}
		data, err := migrations.Files.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		all[name] = &fstest.MapFile{Data: data}
		if name < last {
			f[name] = all[name]
		}
	}
	url := testdb.Empty(t)
	if _, err := migrate(t, url, f); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	c, err := pgx.Connect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close(ctx)
	// 1 and 2 were there, 3 joined after the meals were planned, and 9 has left.
	if _, err := c.Exec(ctx, `
		insert into auth.users (id, email) select ('00000000-0000-0000-0000-00000000000' || n)::uuid, n || '@example.test' from generate_series(1, 3) n;
		insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
		insert into public.member (household_id, user_id, joined_at)
			select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', ('00000000-0000-0000-0000-00000000000' || n)::uuid, ('2026-10-0' || n)::timestamptz
			from generate_series(1, 3) n;
		insert into public.meal_plan_entry (household_id, planned_on, meal, created_at, eaters)
			select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-10-05', meal, '2026-10-02 12:00', eaters from (values
				('breakfast', null::uuid[]),
				('lunch', '{00000000-0000-0000-0000-000000000001}'),
				('dinner', '{00000000-0000-0000-0000-000000000009}'),
				('snack', '{00000000-0000-0000-0000-000000000001, 00000000-0000-0000-0000-000000000002}')) as m (meal, eaters)`); err != nil {
		t.Fatal(err)
	}
	if n, err := migrate(t, url, all); n != 1 || err != nil {
		t.Fatalf("%d, %v", n, err)
	}
	eaters := map[string]string{
		"breakfast": "everyone",
		"lunch":     "{00000000-0000-0000-0000-000000000001,00000000-0000-0000-0000-000000000003}",
		"dinner":    "everyone", // the only one it was for has left
		"snack":     "everyone",
	}
	for meal, want := range eaters {
		got := text(t, url, `select coalesce(private.eaters(household_id, private.left_out(household_id, left_out, created_at), cooked_at)::text, 'everyone')
			from public.meal_plan_entry where meal = '`+meal+`'`)
		if got != want {
			t.Errorf("%s: %s, want %s", meal, got, want)
		}
	}

	// The same people eat them after separate food (#133), though it asks as of another moment.
	for _, name := range names {
		if all[name] == nil {
			data, err := migrations.Files.ReadFile(name)
			if err != nil {
				t.Fatal(err)
			}
			all[name] = &fstest.MapFile{Data: data}
		}
	}
	if _, err := migrate(t, url, all); err != nil {
		t.Fatal(err)
	}
	for meal, want := range eaters {
		got := text(t, url, `select coalesce(p.eaters::text, 'everyone')
			from public.meal_plan_entry e cross join lateral private.dish_people(e) p where e.meal = '`+meal+`'`)
		if got != want {
			t.Errorf("%s, after all migrations: %s, want %s", meal, got, want)
		}
	}
}
