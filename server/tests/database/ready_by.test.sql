-- When a meal should be ready, who cooks it, and the household's usual times (issue #111).
begin;
create extension if not exists pgtap with schema extensions;
select plan(40);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'dan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-3333-3333-3333-333333333333', 'member'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.recipe (id, household_id, title, cover_colour) values
  ('00000000-0000-0000-0000-0000000000a1', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Ciorbă', 1);
insert into public.recipe_variant (id, household_id, recipe_id) values
  ('00000000-0000-0000-0000-0000000000a2', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000a3', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000a1');

-- Plans the one dinner of these tests, in place of what is there.
create function pg_temp.plan(rest jsonb) returns text language sql as $$
  select case when planned then 'planned' else kept end
  from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', jsonb_build_array(jsonb_build_object(
    'planned_on', '2026-10-30', 'meal', 'dinner', 'variant_id', '00000000-0000-0000-0000-0000000000a2',
    'replaces', (select id from public.meal_plan_entry)) || rest))
$$;
create function pg_temp.shown() returns text language sql as $$
  select concat_ws(' ', coalesce(to_char(ready_at, 'HH24:MI'), 'usual'), case when no_ready_time then 'never' end,
    case cook_id when '11111111-1111-1111-1111-111111111111' then 'Ana' when '33333333-3333-3333-3333-333333333333' then 'Dan' else 'anyone' end)
  from public.meal_plan_entry
$$;

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select is(pg_temp.plan('{}'), 'planned', 'a meal without a time of its own');
select is(pg_temp.shown(), 'usual Ana', 'whoever plans it cooks');
update public.meal_plan_entry set ready_at = '18:30', cook_id = '33333333-3333-3333-3333-333333333333';
select is(pg_temp.plan('{"variant_id": "00000000-0000-0000-0000-0000000000a3"}'), 'planned', 'another variant');
select is(pg_temp.shown(), '18:30 Dan', 'keeps the time and the cook');
select is(pg_temp.plan('{"title": "Pilaf", "cover_colour": 2, "content": {}, "variant_id": null}'), 'planned', 'a new recipe');
select is(pg_temp.shown(), '18:30 Dan', 'as well');
update public.meal_plan_entry set ready_at = null, no_ready_time = true;
select is(pg_temp.plan('{}'), 'planned', 'a meal without any time');
select is(pg_temp.shown(), 'usual never Dan', 'stays without');

delete from public.meal_plan_entry;
select is(
  pg_temp.plan('{"ready_at": "20:15", "no_ready_time": false, "cook_id": "33333333-3333-3333-3333-333333333333"}'), 'planned', 'put back by Undo');
select is(pg_temp.shown(), '20:15 Dan', 'with its time and cook');
select is(pg_temp.plan('{"ready_at": null, "no_ready_time": true, "servings": 2}'), 'planned', 'a meal can say it has no time');
select is(pg_temp.shown(), 'usual never Dan', 'and keeps the cook then');
select is(pg_temp.plan('{"cook_id": "22222222-2222-2222-2222-222222222222"}'), 'planned', 'someone who isn''t a member');
select is(pg_temp.shown(), 'usual never anyone', 'is nobody');
select is(pg_temp.plan('{"variant_id": "00000000-0000-0000-0000-0000000000a3"}'), 'planned', 'another variant of a meal without a cook');
select is(pg_temp.shown(), 'usual never anyone', 'stays without one');
select is(pg_temp.plan('{"no_ready_time": false, "ready_at": "18:45", "servings": 2}'), 'planned', 'also with a time sent along');
select is(pg_temp.shown(), '18:45 anyone', 'and gets only that');
select is(pg_temp.plan('{"no_ready_time": false, "servings": 2}'), 'planned', 'that it may have a time');
select is(pg_temp.shown(), '18:45 anyone', 'doesn''t take the time away');
select is(pg_temp.plan('{"no_ready_time": true}'), 'planned', 'that it has none');
select is(pg_temp.shown(), 'usual never anyone', 'does');
select is(
  pg_temp.plan('{"replaces": null, "servings": 2, "ready_at": "18:00", "cook_id": "11111111-1111-1111-1111-111111111111"}'), 'changed',
  'another number of servings is another meal');
select is(pg_temp.shown(), 'usual never anyone', 'which stays as it is');
select is(
  pg_temp.plan('{"replaces": null, "ready_at": "18:00", "cook_id": "11111111-1111-1111-1111-111111111111"}'), 'planned',
  'the same meal is there already');
select is(pg_temp.shown(), '18:00 Ana', 'and gets the time');
select throws_ok(
  $$update public.meal_plan_entry set cook_id = '22222222-2222-2222-2222-222222222222'$$, '23503', null, 'nor by hand');
select throws_ok(
  $$update public.meal_plan_entry set ready_at = '12:00', no_ready_time = true$$, '23514', null, 'a time and no time can''t both be');

update public.meal_plan_entry set ready_at = '20:15', no_ready_time = false, cook_id = '33333333-3333-3333-3333-333333333333';
reset role;
delete from public.member where user_id = '33333333-3333-3333-3333-333333333333';
select is(pg_temp.shown(), '20:15 anyone', 'when the cook leaves the meal stays, for everyone''s phone');
insert into public.member (household_id, user_id) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-3333-3333-3333-333333333333');

-- The usual times
set local role authenticated;
set local merinde.user_id to '33333333-3333-3333-3333-333333333333';
select is((select meal_times from public.household), '{}', 'there are none at first');
select lives_ok($$select public.set_meal_times('{"lunch": "13:00", "dinner": "19:00"}')$$, 'any member can set them');
select lives_ok($$select public.set_meal_times('{"lunch": null, "breakfast": "08:00"}')$$, 'or some of them');
select is((select meal_times from public.household), '{"breakfast": "08:00", "dinner": "19:00"}', 'the others stay');
select throws_ok($$select public.set_meal_times('{"dinner": "25:00"}')$$, '23514', null, 'only times');
select throws_ok($$select public.set_meal_times('{"brunch": "11:00"}')$$, '23514', null, 'and only of meals');
select throws_ok($$select public.set_meal_times('[]')$$, '22023', null, 'and not a list');
select throws_ok($$update public.household set meal_times = '{}'$$, '42501', null, 'nor any other way');
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select throws_ok($$update public.household set meal_times = '{}'$$, '42501', null, 'not even the owner');

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is((select meal_times from public.household), '{}', 'another household has its own');
reset role;
set local role anon;
select throws_ok($$select public.set_meal_times('{}')$$, '42501', null, 'nobody without signing in');

select * from finish();
rollback;
