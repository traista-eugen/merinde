-- Reading prices with the reader's rights: private.prices_seen() and private.foods_like() (#20, #15).
-- internal/api/prices_test.go has the rest.
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'ana@example.test'), ('00000000-0000-0000-0000-000000000002', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'Ana'), ('aaaaaaaa-0000-0000-0000-000000000002', 'Bogdan');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'owner'),
  ('aaaaaaaa-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'owner');
insert into public.product (id, canonical_name, household_id) values
  ('cccccccc-0000-0000-0000-000000000001', 'Lapte 3,5%', null),
  ('cccccccc-0000-0000-0000-000000000002', 'Lapte de cocos', null),
  ('cccccccc-0000-0000-0000-000000000003', 'lapte', 'aaaaaaaa-0000-0000-0000-000000000002'),
  ('cccccccc-0000-0000-0000-000000000004', 'Lapte 1,5%', null);
insert into public.shop (id, chain) values ('dddddddd-0000-0000-0000-000000000001', 'Lidl');
insert into public.receipt (id, household_id, shop_id, purchased_on, total) values
  ('88888888-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000002', 'dddddddd-0000-0000-0000-000000000001', '2026-10-27', 7);
insert into public.receipt_line (household_id, receipt_id, line_no, raw_text, product_id, quantity, unit, paid) values
  ('aaaaaaaa-0000-0000-0000-000000000002', '88888888-0000-0000-0000-000000000001', 1, 'LAPTE', 'cccccccc-0000-0000-0000-000000000003', 1, 'l', 7);

-- Bogdan's milk for 8 is in the pool too, next to somebody else's for 6.
insert into public.receipt_line (household_id, receipt_id, line_no, raw_text, product_id, quantity, unit, paid) values
  ('aaaaaaaa-0000-0000-0000-000000000002', '88888888-0000-0000-0000-000000000001', 2, 'LAPTE 1,5%', 'cccccccc-0000-0000-0000-000000000004', 1, 'l', 8);
insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on) values
  ('cccccccc-0000-0000-0000-000000000004', 'dddddddd-0000-0000-0000-000000000001', 8, 8, 'l', 'RON', '2026-10-26'),
  ('cccccccc-0000-0000-0000-000000000004', 'dddddddd-0000-0000-0000-000000000001', 6, 6, 'l', 'RON', '2026-10-26');
-- What he typed for another isn't.
insert into public.receipt_line (household_id, receipt_id, line_no, raw_text, product_id, quantity, unit, paid) values
  ('aaaaaaaa-0000-0000-0000-000000000002', '88888888-0000-0000-0000-000000000001', 3, '', 'cccccccc-0000-0000-0000-000000000002', 1, 'l', 9);

set local role authenticated;
select set_config('merinde.user_id', '00000000-0000-0000-0000-000000000002', true);
select results_eq(
  $$select product_id, unit_price from private.prices_seen('aaaaaaaa-0000-0000-0000-000000000002', array['cccccccc-0000-0000-0000-000000000004', 'cccccccc-0000-0000-0000-000000000002']::uuid[], '2026-10-01', 'RO', 'RON')$$,
  $$values ('cccccccc-0000-0000-0000-000000000002'::uuid, 9::numeric), ('cccccccc-0000-0000-0000-000000000004', 6)$$, 'What somebody typed is seen at home, and what the pool has counts once');
select results_eq(
  $$select chain, unit_price, week from private.prices_seen('aaaaaaaa-0000-0000-0000-000000000002', array['cccccccc-0000-0000-0000-000000000003']::uuid[], '2026-10-01', 'RO', 'RON')$$,
  $$values ('Lidl', 7::numeric, '2026-10-26'::date)$$, 'A household sees the prices of its own products');
select results_eq(
  $$select product_id, is_same from private.foods_like(array['LAPTE'], array[null]::uuid[]) order by 1$$,
  $$values ('cccccccc-0000-0000-0000-000000000001'::uuid, false), ('cccccccc-0000-0000-0000-000000000003', true), ('cccccccc-0000-0000-0000-000000000004', false)$$,
  'A name stands for itself, and for what only adds a number');

select set_config('merinde.user_id', '00000000-0000-0000-0000-000000000001', true);
select is_empty(
  $$select * from private.prices_seen('aaaaaaaa-0000-0000-0000-000000000002', array['cccccccc-0000-0000-0000-000000000003']::uuid[], '2026-10-01', 'RO', 'RON')$$,
  'Another household can''t, also when it asks in their name');
select is_empty(
  $$select * from private.prices_seen('aaaaaaaa-0000-0000-0000-000000000002', array['cccccccc-0000-0000-0000-000000000002']::uuid[], '2026-10-01', 'RO', 'RON')$$,
  'nor what they typed for a product that everyone has');
select is_empty(
  $$select * from private.foods_like(array['x'], array['cccccccc-0000-0000-0000-000000000003']::uuid[])$$, 'nor find them by their id');
select is((select count(*)::int from private.foods_like(array['lapte'], array[null]::uuid[])), 2, 'or by name');
select is_empty($$select * from private.foods_like(array['lapte 2'], array[null]::uuid[])$$, 'Another number is another food');
select is_empty($$select * from private.foods_like(array['%', '', '!'], array[null, null, null]::uuid[])$$, 'Signs find nothing');
reset role;

set local role anon;
select throws_ok($$select * from private.foods_like(array['x'], array[null]::uuid[])$$, '42501', null, 'Anon finds nothing');
select throws_ok($$select * from private.prices_seen(null, null, null, null, null)$$, '42501', null, 'and sees no prices');
reset role;

select * from finish();
rollback;
