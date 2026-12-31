-- Shared prices name a product, a chain and a week, and nothing of whose they were (decisions 0005 and 0014).
begin;
create extension if not exists pgtap with schema extensions;
select plan(29);

select columns_are(
  'public', 'price_observation',
  array[
    'id', 'product_id', 'shop_id', 'price_paid', 'regular_price', 'loyalty_card_needed',
    'unit_price', 'price_unit', 'currency', 'observed_on', 'pack_amount', 'pack_unit'
  ],
  'Prices have no household, receipt, user or created_at column'
);
-- Rows added from one receipt would share a timestamp, and grouping by it would rebuild the basket.
select is_empty(
  $$select column_name::text from information_schema.columns
    where table_schema = 'public' and table_name = 'price_observation'
      and data_type not in ('uuid', 'numeric', 'boolean', 'text', 'date')$$,
  'Prices carry no timestamp'
);
select results_eq(
  $$select confrelid::regclass::text from pg_constraint
    where conrelid = 'public.price_observation'::regclass and contype = 'f' order by 1$$,
  $$values ('product'), ('shop')$$,
  'Prices only link to a product and a shop'
);
select columns_are('public', 'shop', array['id', 'chain', 'country', 'currency', 'created_at', 'household_id'], 'A shop has no branch');

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test'),
  ('55555555-5555-5555-5555-555555555555', 'judge@example.test');
insert into public.household (id, name, is_demo) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Real', false),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Other', false),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'Demo', true);
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '55555555-5555-5555-5555-555555555555', 'owner');
insert into public.product (id, canonical_name, default_unit, household_id) values
  ('cccccccc-cccc-cccc-cccc-000000000001', 'garlic', 'g', null),
  ('cccccccc-cccc-cccc-cccc-000000000002', 'milk', 'l', null),
  ('cccccccc-cccc-cccc-cccc-000000000003', 'bananas', 'kg', null),
  ('cccccccc-cccc-cccc-cccc-000000000004', 'bread', 'pc', null),
  ('cccccccc-cccc-cccc-cccc-000000000005', 'our jam', 'g', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.shop (id, chain, household_id) values
  ('dddddddd-dddd-dddd-dddd-000000000001', 'Kaufland', null),
  ('dddddddd-dddd-dddd-dddd-000000000002', 'Our corner shop', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');

-- A receipt from today with some lines; its number says which one.
create function pg_temp.receipt(n integer, home uuid, shop integer, bought date default current_date) returns uuid
language sql as $$
  insert into public.receipt (id, household_id, shop_id, purchased_on)
  values (('99999999-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid, home,
    ('dddddddd-dddd-dddd-dddd-' || lpad(shop::text, 12, '0'))::uuid, bought)
  returning id
$$;
create function pg_temp.line(of_receipt uuid, n integer, product integer, quantity numeric, unit text, pack numeric, pack_unit text,
  paid numeric, discount numeric default 0, kind text default 'item') returns void
language sql as $$
  insert into public.receipt_line (household_id, receipt_id, line_no, raw_text, product_id, quantity, unit, pack_amount, pack_unit, paid, discount, kind)
  select household_id, id, n, 'x', ('cccccccc-cccc-cccc-cccc-' || lpad(product::text, 12, '0'))::uuid, quantity, unit, pack, pack_unit, paid, discount, kind
  from public.receipt where id = of_receipt
$$;

---------------------------------------------------------------------------------------------------
-- Nobody adds prices past the function: not the app, and not the backend.
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select throws_ok(
  $$insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on)
    values ('cccccccc-cccc-cccc-cccc-000000000001', 'dddddddd-dddd-dddd-dddd-000000000001', 1, 4, 'kg', 'RON', '2026-10-19')$$,
  '42501', null, 'A member can''t insert a price'
);
select throws_ok(
  $$select private.share_prices('99999999-0000-0000-0000-000000000001', '{1}')$$,
  '42501', null, 'A member can''t share prices past save_receipt()'
);
select throws_ok('select 1 from private.price_given', '42501', null, 'Nobody reads who gave a price');
-- System columns would give the basket away: one receipt's rows share an xmin and are neighbours by ctid.
select throws_ok('select xmin from public.price_observation', '42501', null, 'A member can''t read xmin of prices');
select throws_ok('select product_id from public.price_observation order by ctid', '42501', null, 'A member can''t sort prices by ctid');
select throws_ok('select tableoid from public.price_observation', '42501', null, 'A member can''t read any system column of prices');
select throws_ok('select xmin from public.product', '42501', null, 'Nor of products, which a receipt adds together');
select throws_ok('select created_at from public.product', '42501', null, 'Nor when a product was added');
select throws_ok('select created_at from public.product_alias', '42501', null, 'Nor when a text was learned');
select throws_ok('select created_at from public.shop', '42501', null, 'Nor when a shop was');
set local role service_role;
select throws_ok(
  $$insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on)
    values ('cccccccc-cccc-cccc-cccc-000000000001', 'dddddddd-dddd-dddd-dddd-000000000001', 1, 4, 'kg', 'RON', '2026-10-19')$$,
  '42501', null, 'Even the service role can''t insert a price directly'
);
reset role;

---------------------------------------------------------------------------------------------------
-- What goes in.
select pg_temp.receipt(1, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 1);
select pg_temp.line('99999999-0000-0000-0000-000000000001', 1, 1, 2, 'pc', 250, 'g', 9.98, 2.00);
select pg_temp.line('99999999-0000-0000-0000-000000000001', 2, 2, 1, 'pc', null, null, 7.49);     -- of an unknown size
select pg_temp.line('99999999-0000-0000-0000-000000000001', 3, 3, 0.456, 'kg', null, null, 3.19);
select pg_temp.line('99999999-0000-0000-0000-000000000001', 4, 4, 3, 'pc', 1, 'pc', 10.50);
select pg_temp.line('99999999-0000-0000-0000-000000000001', 5, 5, 1, 'pc', 300, 'g', 12);         -- the household's own
select pg_temp.line('99999999-0000-0000-0000-000000000001', 6, 2, 1, 'pc', 1, 'l', 7.49, 0, 'return');
select pg_temp.line('99999999-0000-0000-0000-000000000001', 7, 1, 1, 'pc', 250, 'g', 1.00);       -- garlic again
select is(private.share_prices('99999999-0000-0000-0000-000000000001', '{1,2,3,4,5,6,7}'), 3, 'What has a size and is everyone''s is shared');
select results_eq(
  $$select p.canonical_name, price_paid, regular_price, unit_price, price_unit, pack_amount, pack_unit::text, observed_on
    from public.price_observation o join public.product p on p.id = o.product_id order by 1$$,
  $$select v.* from (values
    ('bananas', 7.00, null, 6.9956, 'kg', null::numeric, null, date_trunc('week', current_date)::date),
    ('bread', 3.50, null, 3.5000, 'pc', 1, 'pc', date_trunc('week', current_date)::date),
    ('garlic', 4.99, 5.99, 19.9600, 'kg', 250, 'g', date_trunc('week', current_date)::date)) v$$,
  'for one piece or one kilo, per kg, l or pc, in the week it was bought'
);
select is(private.share_prices('99999999-0000-0000-0000-000000000001', '{1,3,4}'), 0, 'Once');

-- The same household a second time that week, and another one.
select pg_temp.receipt(2, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 1);
select pg_temp.line('99999999-0000-0000-0000-000000000002', 1, 1, 1, 'pc', 250, 'g', 0.50);
select is(private.share_prices('99999999-0000-0000-0000-000000000002', '{1}'), 0, 'A household gives one price a week for a product and chain');
select pg_temp.receipt(3, 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 1);
select pg_temp.line('99999999-0000-0000-0000-000000000003', 1, 1, 1, 'pc', 250, 'g', 5.49);
select pg_temp.line('99999999-0000-0000-0000-000000000003', 2, 2, 1, 'pc', 1, 'l', 0.01);         -- absurd
select pg_temp.line('99999999-0000-0000-0000-000000000003', 3, 3, 1, 'g', null, null, 90000);     -- absurd
select pg_temp.line('99999999-0000-0000-0000-000000000003', 4, 4, 1, 'pc', 1, 'pc', 4);           -- typed, not read
select is(private.share_prices('99999999-0000-0000-0000-000000000003', '{1,2,3}'), 1, 'Another household adds its own, but no absurd one and nothing that was typed');

-- What gives nothing.
select pg_temp.receipt(4, 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 1);
select pg_temp.line('99999999-0000-0000-0000-000000000004', 1, 1, 1, 'pc', 250, 'g', 4.99);
select is(private.share_prices('99999999-0000-0000-0000-000000000004', '{1}'), 0, 'A demo household gives nothing');
select pg_temp.receipt(5, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 2);
select pg_temp.line('99999999-0000-0000-0000-000000000005', 1, 2, 1, 'pc', 1, 'l', 7.49);
select is(private.share_prices('99999999-0000-0000-0000-000000000005', '{1}'), 0, 'Nor does a shop only the household knows');
select pg_temp.receipt(6, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 1, current_date - 400);
select pg_temp.line('99999999-0000-0000-0000-000000000006', 1, 2, 1, 'pc', 1, 'l', 7.49);
select is(private.share_prices('99999999-0000-0000-0000-000000000006', '{1}'), 0, 'Nor a receipt older than a year');
select throws_ok(
  $$insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on)
    values ('cccccccc-cccc-cccc-cccc-000000000001', 'dddddddd-dddd-dddd-dddd-000000000001', 1, 4, 'kg', 'RON', '2026-10-20')$$,
  '23514', null, 'A price with a day that isn''t a Monday can''t be stored at all'
);

---------------------------------------------------------------------------------------------------
-- What is known of a line's size.
select results_eq($$select * from private.line_amount(2, 'pc', 330, 'ml')$$, $$values (0.660, 'l')$$, 'Pieces of a known size');
select results_eq($$select * from private.line_amount(456, 'g', null, null)$$, $$values (0.456, 'kg')$$, 'Weighed');
select is_empty($$select * from private.line_amount(2, 'pc', null, null)$$, 'Pieces of an unknown size have no amount, so nobody guesses a price');

-- What a household takes with it when it goes: who gave the prices, not the prices.
delete from public.household where id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
select is((select count(*)::int from public.price_observation), 4, 'Prices stay when a household is gone');
select is((select count(*)::int from private.price_given where household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'), 0, 'and nothing says that it gave any');

select * from finish();
rollback;
