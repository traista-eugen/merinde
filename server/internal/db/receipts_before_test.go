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

// Rows from before receipts (#16): two branches of a chain, a price on a Tuesday and one that can't be.
func TestShopsAndPricesFromBefore(t *testing.T) {
	t.Parallel()
	const last = "20270101000000_receipts.sql"
	names, err := fs.Glob(migrations.Files, "*.sql")
	if err != nil {
		t.Fatal(err)
	}
	before, all := fstest.MapFS{}, fstest.MapFS{}
	for _, name := range names {
		data, err := migrations.Files.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		all[name] = &fstest.MapFile{Data: data}
		if name < last {
			before[name] = all[name]
		}
	}
	url := testdb.Empty(t)
	if _, err := migrate(t, url, before); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	c, err := pgx.Connect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close(ctx)
	if _, err := c.Exec(ctx, `
		insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
		insert into public.product (id, canonical_name) values ('cccccccc-0000-0000-0000-000000000001', 'Usturoi');
		insert into public.shop (id, chain, branch) values
			('dddddddd-0000-0000-0000-000000000001', 'Lidl', 'Moșilor'), ('dddddddd-0000-0000-0000-000000000002', 'LIDL', 'Titan'), ('dddddddd-0000-0000-0000-000000000003', 'Profi', null);
		insert into public.receipt (id, household_id, shop_id, purchased_on) values
			('99999999-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'dddddddd-0000-0000-0000-000000000001', '2026-10-27'),
			('99999999-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'dddddddd-0000-0000-0000-000000000002', '2026-10-28');
		insert into public.receipt_line (household_id, receipt_id, raw_text, quantity, unit_price, discount) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '99999999-0000-0000-0000-000000000001', 'x', 2, 4.99, 1);
		insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on) values
			('cccccccc-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000002', 5, 20, 'kg', 'RON', '2026-10-27'),
			('cccccccc-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000002', 5, 0, 'kg', 'RON', '2026-10-26')`); err != nil {
		t.Fatal(err)
	}
	if _, err := migrate(t, url, all); err != nil {
		t.Fatal(err)
	}
	for query, want := range map[string]string{
		`select string_agg(chain, ',' order by lower(chain)) from public.shop`:                                                         "Lidl,Profi",
		`select string_agg(r.branch, ',' order by r.id) || count(distinct r.shop_id) from public.receipt r`:                            "Moșilor,Titan1",
		`select paid::text from public.receipt_line`:                                                                                   "8.98",
		`select string_agg(p.observed_on || ' ' || s.chain, ',') from public.price_observation p join public.shop s on s.id = shop_id`: "2026-10-26 Lidl",
	} {
		if got := text(t, url, query); got != want {
			t.Errorf("%s: %s, want %s", query, got, want)
		}
	}
}
