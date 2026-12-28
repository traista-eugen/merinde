-- Ticked list items in the pantry (issue #14).
begin;
create extension if not exists pgtap with schema extensions;
select plan(26);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'ioana@example.test');
insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'member');
insert into public.product (id, canonical_name, category, default_unit) values
  ('00000000-0000-0000-0000-0000000000d1', 'Lapte', 'dairy_fresh', 'l');
insert into public.shopping_list_item (id, household_id, name, product_id, quantity, unit) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Lapte', '00000000-0000-0000-0000-0000000000d1', 2, 'l'),
  ('aaaaaaaa-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Roșii cherry', null, null, null),
  ('aaaaaaaa-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Detergent de vase', null, 1, 'pc'),
  ('aaaaaaaa-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', repeat('x', 100), null, null, null);

-- Minutes from now; negative is in the past.
create function pg_temp.tick(as_user text, item int, checked boolean, made int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', as_user, 'role', 'authenticated')::text, true);
  perform public.tick_shopping_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', jsonb_build_array(jsonb_build_object(
    'item_id', 'aaaaaaaa-0000-0000-0000-00000000000' || item, 'checked', checked, 'at', now() + make_interval(mins => made))), now());
end;
$$;
create function pg_temp.ana(item int, checked boolean, made int) returns void language sql as $$
  select pg_temp.tick('11111111-1111-1111-1111-111111111111', item, checked, made) $$;
create function pg_temp.ioana(item int, checked boolean, made int) returns void language sql as $$
  select pg_temp.tick('22222222-2222-2222-2222-222222222222', item, checked, made) $$;
create function pg_temp.pantry() returns setof text language sql as $$
  select concat_ws(' ', p.canonical_name, trim_scale(i.quantity), i.unit, i.level, i.expires_on - current_date, case when i.expiry_estimated then 'est' end)
  from public.pantry_item i join public.product p on p.id = i.product_id order by 1
$$;
create function pg_temp.events() returns setof text language sql as $$
  select concat_ws(' ', e.reason, trim_scale(e.change), e.unit, e.level,
    case e.user_id when '11111111-1111-1111-1111-111111111111' then 'Ana' else 'Ioana' end,
    case when e.shopping_list_item_id is not null then 'ticked' end)
  from public.pantry_event e order by e.reason, 1
$$;
create function pg_temp.milk() returns uuid language sql as $$
  select i.id from public.pantry_item i where i.product_id = '00000000-0000-0000-0000-0000000000d1' $$;
set local role authenticated;

select pg_temp.ana(1, true, -60);
select results_eq('select pg_temp.pantry()', $$values ('Lapte 2 l 7 est')$$, 'a tick puts the food in the pantry with an estimated expiry');
select results_eq('select pg_temp.events()', $$values ('bought 2 l Ana ticked')$$, 'as bought by the one who ticked, from the list');
select pg_temp.ana(1, true, -60);
select pg_temp.ioana(1, true, -59);
select is((select count(*)::int from public.pantry_item), 1, 'the same tick twice, or two people ticking, adds it once');

select pg_temp.ana(1, false, -50);
select is_empty('select pg_temp.pantry()', 'unticking takes it out again');
select is_empty('select pg_temp.events()', 'without a trace');
select pg_temp.ana(1, false, -49);
select is_empty('select pg_temp.events()', 'also twice');

-- Ana ticks offline 40 minutes ago; Ioana ticks and unticks 30 minutes ago; Ana's phone is back only now.
select pg_temp.ioana(1, true, -31);
select pg_temp.ioana(1, false, -30);
select pg_temp.ana(1, true, -40);
select is_empty('select pg_temp.pantry()', 'an older tick that arrives late adds nothing');
select pg_temp.ana(1, true, -20);
select pg_temp.ioana(1, false, -25);
select results_eq('select pg_temp.pantry()', $$values ('Lapte 2 l 7 est')$$, 'and an older untick that arrives late takes nothing');

-- Some of it was used.
select set_config('request.jwt.claims', '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}', true);
select count(*) from public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', gen_random_uuid(),
  jsonb_build_array(jsonb_build_object('action', 'used', 'item_id', pg_temp.milk(), 'quantity', 500, 'unit', 'ml')));
select pg_temp.ana(1, false, -10);
select results_eq('select pg_temp.pantry()', $$values ('Lapte 0 l 7 est')$$, 'unticking takes only what is left');
select results_eq(
  'select pg_temp.events()', $$values ('bought 2 l Ana ticked'), ('corrected -1.5 l Ana'), ('used -0.5 l Ioana')$$,
  'what was used stays used, and the rest is a correction, not waste'
);
select pg_temp.ana(1, true, -9);
select results_eq(
  'select pg_temp.pantry()', $$values ('Lapte 0 l 7 est'), ('Lapte 2 l 7 est')$$, 'ticking again brings a new one'
);

-- More was put to it by hand than the tick brought.
select count(*) from public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', gen_random_uuid(),
  (select jsonb_build_array(jsonb_build_object('action', 'set', 'item_id', i.id, 'quantity', 3, 'unit', 'l'))
   from public.pantry_item i where i.quantity = 2));
select pg_temp.ana(1, false, -8);
select results_eq(
  'select pg_temp.pantry()', $$values ('Lapte 0 l 7 est'), ('Lapte 1 l 7 est')$$, 'never more than the tick brought'
);
select is(
  (select pantry_item_id from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000001'), null, 'an unticked item has no pantry item'
);

-- Deleted from the pantry by hand.
select pg_temp.ana(1, true, -7);
delete from public.pantry_item where quantity = 2;
select is((select checked from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000001'), true, 'it stays ticked');
select lives_ok($$select pg_temp.ana(1, false, -6)$$, 'and unticking food that is gone does nothing');
delete from public.pantry_item;

-- Without an amount, and without a product.
select pg_temp.ana(2, true, -60);
select results_eq('select pg_temp.pantry()', $$values ('Roșii cherry have 7 est')$$, 'without an amount there is some');
select isnt((select household_id from public.product where canonical_name = 'Roșii cherry'), null, 'a new product is the household''s own');
update public.pantry_item set level = 'low';
select pg_temp.ana(2, false, -50);
select results_eq('select pg_temp.pantry()', $$values ('Roșii cherry out 7 est')$$, 'and unticking after it was used leaves none');
delete from public.pantry_item;

-- What isn't food.
select pg_temp.ana(3, true, -60);
select is_empty('select pg_temp.pantry()', 'detergent isn''t food');
select is((select checked from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000003'), true, 'but it is ticked');
select lives_ok($$select pg_temp.ana(4, true, -60)$$, 'a very long name doesn''t get in the way');
delete from public.pantry_item;

-- The list is cleared, then the receipt comes.
select pg_temp.ana(1, true, -5);
reset role;
insert into public.receipt (id, household_id) values ('aaaaaaaa-0000-0000-0000-0000000000e1', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.receipt_line (id, household_id, receipt_id, raw_text) values
  ('aaaaaaaa-0000-0000-0000-0000000000e2', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-0000000000e1', 'LAPTE 3.5%');
create function pg_temp.unmatched() returns bigint language sql as $$
  select count(*) from public.pantry_event e
  where e.shopping_list_item_id = 'aaaaaaaa-0000-0000-0000-000000000001' and e.pantry_item_id = pg_temp.milk() and e.receipt_line_id is null
$$;
select is(pg_temp.unmatched(), 1::bigint, 'a receipt finds what was ticked and has no receipt yet');
update public.pantry_event set receipt_line_id = 'aaaaaaaa-0000-0000-0000-0000000000e2' where pantry_item_id = pg_temp.milk();
select is(pg_temp.unmatched(), 0::bigint, 'and links it, so the next one doesn''t');
set local role authenticated;
select pg_temp.ana(1, false, -4);
select results_eq('select pg_temp.pantry()', $$values ('Lapte 2 l 7 est')$$, 'food with a receipt was bought, so unticking leaves it');
select pg_temp.ana(1, true, -3);
select results_eq('select pg_temp.pantry()', $$values ('Lapte 2 l 7 est')$$, 'and ticking again doesn''t add it twice');
delete from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000001';
select is((select count(*)::int from public.pantry_event where receipt_line_id is not null), 1, 'clearing the list keeps the event');

select * from finish();
rollback;
