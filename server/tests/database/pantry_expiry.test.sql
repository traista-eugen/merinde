-- Pantry quantities and expiry dates (issue #9): estimates from the category, estimates that
-- become stated dates when edited, and edit_pantry_item().
begin;
create extension if not exists pgtap with schema extensions;
select plan(53);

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
  ('00000000-0000-0000-0000-0000000000b3', 'Borhot', null, 'g'),
  ('00000000-0000-0000-0000-0000000000b4', 'Zacuscă', 'no_such_category', 'pc');

-- The shelf-life table
select is((select days from public.category_shelf_life where category = 'dairy_fresh'), 7, 'shelf life: fresh dairy keeps a week');
select cmp_ok(
  (select days from public.category_shelf_life where category = 'fish_fresh'), '<',
  (select days from public.category_shelf_life where category = 'canned'),
  'shelf life: fresh fish keeps less than canned food'
);
select throws_ok(
  $$insert into public.category_shelf_life (category, days) values ('x', 0)$$,
  '23514', null, 'shelf life: days must be positive'
);

insert into public.pantry_item (id, household_id, product_id, quantity, unit) values
  ('c0000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 1, 'l');
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'$$,
  $$values (current_date + 7, true)$$,
  'insert: no date takes the category''s estimate and is marked estimated'
);

insert into public.pantry_item (id, household_id, product_id, level) values
  ('c0000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b2', 'have');
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000002'$$,
  $$values (current_date + 365, true)$$,
  'insert: an item tracked by level is estimated too'
);

insert into public.pantry_item (id, household_id, product_id, level) values
  ('c0000000-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b3', 'have'),
  ('c0000000-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b4', 'have');
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item
    where id in ('c0000000-0000-0000-0000-000000000003', 'c0000000-0000-0000-0000-000000000004')$$,
  $$values (null::date, false), (null::date, false)$$,
  'insert: no category, or one without a shelf life, means no date and no estimate mark'
);

insert into public.pantry_item (id, household_id, product_id, level, expires_on, expiry_estimated) values
  ('c0000000-0000-0000-0000-000000000005', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 'have', date '2027-03-01', false),
  ('c0000000-0000-0000-0000-000000000006', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 'have', date '2027-03-02', true);
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item
    where id in ('c0000000-0000-0000-0000-000000000005', 'c0000000-0000-0000-0000-000000000006') order by id$$,
  $$values (date '2027-03-01', false), (date '2027-03-02', true)$$,
  'insert: a date that is sent is kept, estimated or stated, as sent'
);

insert into public.pantry_item (id, household_id, product_id, level, expiry_estimated) values
  ('c0000000-0000-0000-0000-000000000007', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b3', 'have', true);
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000007'$$,
  $$values (null::date, false)$$,
  'insert: an estimate mark with no date is cleared'
);

-- Editing the table directly
update public.pantry_item set expires_on = date '2027-01-15'
where id = 'c0000000-0000-0000-0000-000000000001';
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'$$,
  $$values (date '2027-01-15', false)$$,
  'update: changing an estimated date by hand makes it a stated date'
);
update public.pantry_item set quantity = 3 where id = 'c0000000-0000-0000-0000-000000000001';
select is(
  (select expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'), false,
  'update: changing the quantity leaves the expiry as it was'
);
update public.pantry_item set level = 'low' where id = 'c0000000-0000-0000-0000-000000000006';
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000006'$$,
  $$values (date '2027-03-02', true)$$,
  'update: an estimate stays one while its date is unchanged'
);
update public.pantry_item set expires_on = date '2027-04-01', expiry_estimated = true
where id = 'c0000000-0000-0000-0000-000000000005';
select is(
  (select expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000005'), true,
  'update: a writer that sets a new date and marks it estimated gets the mark'
);
update public.pantry_item set expires_on = null where id = 'c0000000-0000-0000-0000-000000000005';
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000005'$$,
  $$values (current_date + 7, true)$$,
  'update: clearing the date brings the estimate back'
);

-- An estimate counts from the day the food was bought, even when it is redone later
insert into public.pantry_item (id, household_id, product_id, quantity, unit, stocked_at) values
  ('c0000000-0000-0000-0000-000000000020', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 1, 'l', now() - interval '10 days');
select is(
  (select expires_on from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000020'),
  (current_date - 10) + 7,
  'insert: the estimate counts from stocked_at'
);
update public.pantry_item set expires_on = null where id = 'c0000000-0000-0000-0000-000000000020';
select results_eq(
  $$select expires_on, expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000020'$$,
  $$values (current_date - 3, true)$$,
  'update: clearing the date of an item bought 10 days ago stays expired, not a fresh estimate'
);

-- edit_pantry_item, as a signed-in member
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select is((select days from public.category_shelf_life where category = 'eggs'), 28, 'members read the shelf lives');
select throws_ok(
  $$insert into public.category_shelf_life (category, days) values ('x', 1)$$,
  '42501', null, 'members can''t write the shelf lives'
);

-- A fresh item with an estimated date
insert into public.pantry_item (id, household_id, product_id, quantity, unit) values
  ('c0000000-0000-0000-0000-000000000010', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 1, 'l');
select is(
  (select expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000010'), true,
  'a member''s own insert is estimated too'
);

select results_eq(
  $$select quantity, unit::text, level from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"quantity": 2.5}')$$,
  $$values (2.5::numeric, 'l', null::text)$$,
  'edit: a new quantity keeps the unit'
);
select results_eq(
  $$select change, unit::text, reason, quantity_before, unit_before::text from public.pantry_event
    where pantry_item_id = 'c0000000-0000-0000-0000-000000000010' order by occurred_at$$,
  $$values (1.5::numeric, 'l', 'corrected', 1::numeric, 'l')$$,
  'edit: the quantity change is a corrected event with the difference'
);
select is(
  (select expiry_estimated from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000010'), true,
  'edit: changing the quantity leaves the estimate alone'
);
select is(
  (select user_id from public.pantry_event where pantry_item_id = 'c0000000-0000-0000-0000-000000000010'),
  '11111111-1111-1111-1111-111111111111'::uuid,
  'edit: the event carries the member who made it'
);

select results_eq(
  $$select quantity, unit::text from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"quantity": 500, "unit": "ml"}')$$,
  $$values (500::numeric, 'ml')$$,
  'edit: quantity and unit can change together'
);
select results_eq(
  $$select change, unit::text from public.pantry_event
    where pantry_item_id = 'c0000000-0000-0000-0000-000000000010' order by change$$,
  $$values (1.5::numeric, 'l'), (500::numeric, 'ml')$$,
  'edit: after a change of unit the event holds the new amount, not a difference'
);

select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"expires_on": "2027-02-01"}')$$,
  $$values (date '2027-02-01', false)$$,
  'edit: a date typed by hand is a stated date'
);
select is(
  (select count(*) from public.pantry_event where pantry_item_id = 'c0000000-0000-0000-0000-000000000010'),
  2::bigint,
  'edit: an expiry change alone adds no stock event'
);
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"expires_on": null}')$$,
  $$values (current_date + 7, true)$$,
  'edit: clearing the date goes back to the estimate'
);

select results_eq(
  $$select quantity, unit::text, level from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"level": "low"}')$$,
  $$values (null::numeric, null::text, 'low')$$,
  'edit: a level switches the item to rough tracking'
);
select results_eq(
  $$select quantity, unit::text, level from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"quantity": 1}')$$,
  $$values (1::numeric, 'l', null::text)$$,
  'edit: a quantity switches back, with the product''s default unit'
);
select results_eq(
  $$select quantity, unit::text from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"quantity": 0}')$$,
  $$values (0::numeric, 'l')$$,
  'edit: a quantity of zero is allowed (out)'
);
select results_eq(
  $$select quantity, unit::text from public.edit_pantry_item(
    'c0000000-0000-0000-0000-000000000010', '{"unit": "ml"}')$$,
  $$values (0::numeric, 'ml')$$,
  'edit: a unit alone changes the unit of an amount'
);

select is(
  (select count(*) from public.pantry_event where pantry_item_id = 'c0000000-0000-0000-0000-000000000010'),
  6::bigint,
  'edit: every stock change got an event'
);

select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"quantity": -1}')$$,
  '22023', null, 'edit: a negative quantity is refused'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"colour": "red"}')$$,
  '22023', null, 'edit: an unknown key is refused'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"level": "plenty"}')$$,
  '22023', null, 'edit: a level outside have, low and out is refused'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"quantity": "2", "unit": "l"}')$$,
  '22023', null, 'edit: a quantity that isn''t a number is refused next to a unit too'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"quantity": 2, "level": "low"}')$$,
  '22023', null, 'edit: an amount and a level together are refused'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"quantity": "lots"}')$$,
  '22023', null, 'edit: a quantity that isn''t a number is refused'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '[]')$$,
  '22023', null, 'edit: changes must be an object'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000003', '{"unit": "kg"}')$$,
  '22023', null, 'edit: a unit alone is refused on an item with no amount'
);
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000099', '{"quantity": 1}')$$,
  'P0002', null, 'edit: an item that doesn''t exist is not found'
);

-- Another household's item looks like one that doesn't exist
reset role;
insert into public.pantry_item (id, household_id, product_id, quantity, unit) values
  ('c0000000-0000-0000-0000-0000000000b0', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '00000000-0000-0000-0000-0000000000b1', 1, 'l');
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-0000000000b0', '{"quantity": 9}')$$,
  'P0002', null, 'edit: another household''s item is not found'
);
reset role;
select is(
  (select quantity from public.pantry_item where id = 'c0000000-0000-0000-0000-0000000000b0'), 1::numeric,
  'edit: and it is left alone'
);

-- Access that row-level security doesn't cover
select ok(
  not has_table_privilege('authenticated', 'public.category_shelf_life', 'INSERT, UPDATE, DELETE, TRUNCATE'),
  'members hold no write privilege on the shelf lives'
);
select ok(
  has_table_privilege('service_role', 'public.category_shelf_life', 'INSERT'), 'the backend writes the shelf lives'
);
set local role anon;
select throws_ok('select * from public.category_shelf_life', '42501', null, 'signed-out users can''t read the shelf lives');
select throws_ok(
  $$select public.edit_pantry_item('c0000000-0000-0000-0000-000000000010', '{"quantity": 1}')$$,
  '42501', null, 'signed-out users can''t edit an item'
);
reset role;

-- Food that ran out and is bought again (review of #86)
insert into public.pantry_item (id, household_id, product_id, quantity, unit, level, expires_on, stocked_at) values
  ('c0000000-0000-0000-0000-000000000031', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 0, 'l', null, null, now() - interval '10 days'),
  ('c0000000-0000-0000-0000-000000000032', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', null, null, 'out', null, now() - interval '10 days'),
  ('c0000000-0000-0000-0000-000000000033', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 0, 'l', null, date '2027-03-01', now() - interval '10 days'),
  ('c0000000-0000-0000-0000-000000000034', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 1, 'l', null, null, now() - interval '10 days');
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000031', '{"quantity": 1}')$$,
  $$values (current_date + 7, true)$$, 'again: an amount after nothing starts the estimate again'
);
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000032', '{"level": "have"}')$$,
  $$values (current_date + 7, true)$$, 'again: and so does a level after "out"'
);
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000033', '{"quantity": 1}')$$,
  $$values (date '2027-03-01', false)$$, 'again: a stated date stays'
);
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000034', '{"quantity": 2}')$$,
  $$values (current_date - 3, true)$$, 'again: more of what is still there keeps its date'
);
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000031', '{"expires_on": null}')$$,
  $$values (current_date + 7, true)$$, 'again: and clearing the date counts from the new purchase'
);
select public.edit_pantry_item('c0000000-0000-0000-0000-000000000034', '{"quantity": 0}');
select results_eq(
  $$select expires_on, expiry_estimated from public.edit_pantry_item('c0000000-0000-0000-0000-000000000034', '{"quantity": 2}')$$,
  $$values (current_date - 3, true)$$, 'again: a mistake put right soon after doesn''t make old food new'
);
reset role;

select * from finish();
rollback;
