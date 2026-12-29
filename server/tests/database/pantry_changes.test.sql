-- change_pantry() and undo_pantry_changes() (issue #32).
begin;
create extension if not exists pgtap with schema extensions;
select plan(41);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.product (id, canonical_name, category, default_unit) values
  ('00000000-0000-0000-0000-0000000000b1', 'Lapte', 'dairy_fresh', 'l'),
  ('00000000-0000-0000-0000-0000000000b2', 'Orez', 'dry_goods', 'g'),
  ('00000000-0000-0000-0000-0000000000b3', 'Sare', null, 'g'),
  ('00000000-0000-0000-0000-0000000000b4', 'Iaurt', null, 'pc');
insert into public.pantry_item (id, household_id, product_id, quantity, unit, level) values
  ('c0000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 1, 'l', null),
  ('c0000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b2', 0.5, 'kg', null),
  ('c0000000-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b3', null, null, 'have'),
  ('c0000000-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b4', 2, 'pc', null),
  ('c0000000-0000-0000-0000-0000000000b0', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '00000000-0000-0000-0000-0000000000b1', 1, 'l', null);

select is(private.convert_amount(1.5, 'kg', 'g'), 1500::numeric, 'convert: kg to g');
select is(private.convert_amount(250, 'ml', 'l'), 0.25, 'convert: ml to l');
select is(private.convert_amount(1, 'pc', 'g'), null, 'convert: pieces are not grams');

-- What everyone sees of the four items: amount, unit, level
create function pg_temp.stock() returns setof text language sql as $$
  select concat_ws(' ', p.canonical_name, trim_scale(i.quantity), i.unit, i.level)
  from public.pantry_item i join public.product p on p.id = i.product_id
  where i.household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' order by 1
$$;
create function pg_temp.events(batch uuid) returns setof text language sql as $$
  select concat_ws(' ', p.canonical_name, e.reason, trim_scale(e.change), e.unit, e.level)
  from public.pantry_event e join public.product p on p.id = e.product_id
  where e.batch_id = batch order by 1
$$;

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select is(
  (select count(*)::int from public.change_pantry(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000001', '[
      {"action": "used", "item_id": "c0000000-0000-0000-0000-000000000001"},
      {"action": "thrown_away", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": 1, "unit": "pc"},
      {"action": "used", "item_id": "c0000000-0000-0000-0000-000000000002", "quantity": 200, "unit": "g"},
      {"action": "set", "item_id": "c0000000-0000-0000-0000-000000000003", "level": "low"},
      {"action": "add", "name": "Ouă", "quantity": 6, "unit": "pc"}]')),
  5, 'change: returns every item it changed or added'
);
select results_eq(
  'select pg_temp.stock()', $$values ('Iaurt 1 pc'), ('Lapte 0 l'), ('Orez 0.3 kg'), ('Ouă 6 pc'), ('Sare low')$$,
  'change: used up, part thrown away, part used in another unit, corrected, added'
);
select results_eq(
  $$select pg_temp.events('ba000000-0000-0000-0000-000000000001')$$,
  $$values ('Iaurt thrown_away -1 pc'), ('Lapte used -1 l'), ('Orez used -0.2 kg'), ('Ouă bought 6 pc'), ('Sare corrected low')$$,
  'change: every one is recorded with its reason, in one batch'
);
select is(
  (select count(distinct user_id)::int from public.pantry_event where batch_id = 'ba000000-0000-0000-0000-000000000001'),
  1, 'change: the events carry the member who made them'
);

-- The answer got lost and the app sends it again
select is(
  (select count(*)::int from public.change_pantry(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000001',
    '[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000002", "quantity": 200, "unit": "g"}]')),
  5, 'change: the same batch again returns the same items'
);
select ok('Orez 0.3 kg' in (select pg_temp.stock()), 'change: and subtracts nothing more');

-- Undo, after someone else used more rice and set the salt again
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000002', '[
    {"action": "used", "item_id": "c0000000-0000-0000-0000-000000000002", "quantity": 100, "unit": "g"},
    {"action": "set", "item_id": "c0000000-0000-0000-0000-000000000003", "level": "out"}]')
$$, 'change: a second batch');
select is(
  public.undo_pantry_changes('ba000000-0000-0000-0000-000000000001'), 4,
  'undo: puts back everything but the salt'
);
select results_eq(
  'select pg_temp.stock()', $$values ('Iaurt 2 pc'), ('Lapte 1 l'), ('Orez 0.4 kg'), ('Sare out')$$,
  'undo: the added item is gone, what others used stays used, a newer level stays'
);
select is_empty(
  $$select pg_temp.events('ba000000-0000-0000-0000-000000000001')$$, 'undo: the history forgets it, so it is not waste'
);
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000001'), 0, 'undo: a second time does nothing');
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000002'), 2, 'undo: the other batch');
select results_eq(
  'select pg_temp.stock()', $$values ('Iaurt 2 pc'), ('Lapte 1 l'), ('Orez 0.5 kg'), ('Sare low')$$,
  'undo: a level nobody changed since goes back'
);

-- More than there is, and what is already gone
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000003',
    '[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000001", "quantity": 3, "unit": "l"}]')
$$, 'change: using more than there is');
select results_eq(
  $$select pg_temp.events('ba000000-0000-0000-0000-000000000003')$$, $$values ('Lapte used -1 l')$$,
  'change: takes only what there is'
);
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000004',
    '[{"action": "thrown_away", "item_id": "c0000000-0000-0000-0000-000000000001"}]')
$$, 'change: throwing away what is already gone');
select is_empty(
  $$select pg_temp.events('ba000000-0000-0000-0000-000000000004')$$, 'change: is no event, so nothing is counted twice'
);

-- From an amount to a level and back
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000005',
    '[{"action": "set", "item_id": "c0000000-0000-0000-0000-000000000002", "level": "low"},
      {"action": "set", "item_id": "c0000000-0000-0000-0000-000000000003", "quantity": 1, "unit": "kg"}]')
$$, 'change: an amount becomes a level and the other way round');
select ok(
  'Orez low' in (select pg_temp.stock()) and 'Sare 1 kg' in (select pg_temp.stock()), 'change: both are saved'
);
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000005'), 2, 'undo: both go back');
select ok(
  'Orez 0.5 kg' in (select pg_temp.stock()) and 'Sare low' in (select pg_temp.stock()), 'undo: as they were'
);

-- Someone corrects the amount between a change and its Undo (review of #87)
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000006',
    '[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000004"},
      {"action": "used", "item_id": "c0000000-0000-0000-0000-000000000002"}]')
$$, 'change: yoghurt and rice are used up by mistake');
reset role;
-- Everything in this file has the same time.
update public.pantry_event set occurred_at = now() - interval '1 minute' where batch_id = 'ba000000-0000-0000-0000-000000000006';
update public.pantry_event set occurred_at = now() - interval '1 day' where pantry_item_id = 'c0000000-0000-0000-0000-000000000001';
update public.pantry_item set stocked_at = now() - interval '10 days', expires_on = null
where id in ('c0000000-0000-0000-0000-000000000001', 'c0000000-0000-0000-0000-000000000004');
set local role authenticated;
select lives_ok($$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000007',
    '[{"action": "set", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": 2, "unit": "pc"},
      {"action": "set", "item_id": "c0000000-0000-0000-0000-000000000001", "quantity": 1, "unit": "l"}]')
$$, 'change: someone else sets the yoghurt right, and buys milk after it ran out');
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'$$,
  $$values (current_date + 7, true)$$, 'change: new milk gets a new estimate'
);
select is(
  (select (stocked_at at time zone 'UTC')::date from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000004'),
  (now() at time zone 'UTC')::date - 10, 'change: but the yoghurt is as old as it was'
);
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000006'), 1, 'undo: only the rice');
select ok(
  'Iaurt 2 pc' in (select pg_temp.stock()) and 'Orez 0.5 kg' in (select pg_temp.stock()),
  'undo: nothing is added on top of what someone has counted since'
);

-- Refused, with nothing changed. Members can't make temporary functions.
reset role;
create function pg_temp.try(changes text) returns void language sql as $$
  select public.change_pantry('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ba000000-0000-0000-0000-000000000009', changes::jsonb)
$$;
set local role authenticated;
select throws_ok(
  $$select pg_temp.try('[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000004"},
    {"action": "used", "item_id": "c0000000-0000-0000-0000-0000000000b0"}]')$$,
  'P0002', null, 'another household''s item is not found'
);
select ok('Iaurt 2 pc' in (select pg_temp.stock()), 'and the rest of the batch is not applied');
select throws_ok(
  $$select pg_temp.try('[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": 100, "unit": "g"}]')$$,
  '22023', null, 'grams can''t be taken from pieces'
);
select throws_ok(
  $$select pg_temp.try('[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000003", "quantity": 100, "unit": "g"}]')$$,
  '22023', null, 'nor from a level'
);
select throws_ok(
  $$select pg_temp.try('[{"action": "used", "item_id": "c0000000-0000-0000-0000-000000000004"},
    {"action": "set", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": 1}]')$$,
  '22023', null, 'the same item twice'
);
select throws_ok($$select pg_temp.try('[{"action": "eat"}]')$$, '22023', null, 'an unknown action');
select throws_ok(
  $$select pg_temp.try('[{"action": "set", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": "2"}]')$$,
  '22023', null, 'a quantity that isn''t a number'
);
select throws_ok(
  $$select pg_temp.try('[{"action": "set", "item_id": "c0000000-0000-0000-0000-000000000004"}]')$$,
  '22023', null, 'a correction without an amount'
);

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select throws_ok($$select pg_temp.try('[]')$$, '42501', null, 'another household''s pantry');
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000003'), 0, 'another household''s batch');

reset role;
set local role anon;
select throws_ok(
  $$select public.undo_pantry_changes('ba000000-0000-0000-0000-000000000003')$$, '42501', null, 'signed-out users can''t undo'
);
reset role;

select * from finish();
rollback;
