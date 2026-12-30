-- Your own calorie goal, and how much of a dish is yours (issue #132).
begin;
create extension if not exists pgtap with schema extensions;
select plan(72);

-- Ana (owner), Ioana and Mihai are household A, Bogdan is B, and Eva has none.
insert into auth.users (id, email) select (repeat(n::text, 8) || '-0000-0000-0000-000000000000')::uuid, n || '@example.test' from generate_series(1, 5) n;
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role, portion, joined_at) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-0000-0000-0000-000000000000', 'owner', null, now() - interval '3 days'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-0000-0000-0000-000000000000', 'member', 0.75, now() - interval '2 days'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-0000-0000-0000-000000000000', 'member', null, now() - interval '1 day'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '44444444-0000-0000-0000-000000000000', 'owner', null, now() - interval '1 day');
insert into public.recipe (id, household_id, title) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup'),
  ('bbbbbbbb-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Bread');
insert into public.recipe_variant (id, household_id, recipe_id, name) values
  ('aaaaaaaa-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'One'),
  ('aaaaaaaa-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'Two'),
  ('bbbbbbbb-0000-0000-0000-000000000002', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-0000-0000-0000-000000000001', 'One');
-- Dinner in A: Ana and Mihai share one, and Ioana has her own. Lunch in A: Mihai is left out. Dinner in B.
insert into public.meal_plan_entry (id, household_id, planned_on, meal, dish, recipe_variant_id, for_people, left_out) values
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-11-01', 'dinner', 0, 'aaaaaaaa-0000-0000-0000-000000000002', null, '{}'),
  ('aaaaaaaa-0000-0000-0000-00000000000b', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-11-01', 'dinner', 1, 'aaaaaaaa-0000-0000-0000-000000000003', '{22222222-0000-0000-0000-000000000000}', '{}'),
  ('aaaaaaaa-0000-0000-0000-00000000000c', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-11-01', 'lunch', 0, 'aaaaaaaa-0000-0000-0000-000000000002', null, '{33333333-0000-0000-0000-000000000000}'),
  ('bbbbbbbb-0000-0000-0000-00000000000a', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '2026-11-01', 'dinner', 0, 'bbbbbbbb-0000-0000-0000-000000000002', null, '{}');

create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('merinde.user_id', repeat(n::text, 8) || '-0000-0000-0000-000000000000', true)
$$;
-- "a 1 1.25" for each dish and person: the dish's last letter, the person's number, and their part.
create function pg_temp.parts(kcal float8, dishes text default 'a b c') returns text language sql as $$
  select string_agg(concat_ws(' ', right(w.entry_id::text, 1), left(w.user_id::text, 1), trim_scale(w.part)), ', ' order by w.entry_id, w.user_id)
  from private.worked_out_parts(
    array(select ('aaaaaaaa-0000-0000-0000-00000000000' || d)::uuid from regexp_split_to_table(dishes, ' ') d),
    array(select kcal from regexp_split_to_table(dishes, ' '))) w
$$;
create function pg_temp.size(people text, meal text default 'dinner') returns text language sql as $$
  select private.dish_size(array(select (repeat(p, 8) || '-0000-0000-0000-000000000000')::uuid from regexp_split_to_table(people, '') p), meal)
$$;
create function pg_temp.take(meal text, variant int, part numeric) returns void language sql as $$
  insert into public.meal_portion (household_id, planned_on, meal, recipe_variant_id, part)
  values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-11-01', meal, ('aaaaaaaa-0000-0000-0000-00000000000' || variant)::uuid, part)
$$;

---------------------------------------------------------------------------------------------------
-- The goal: one for each person, and nobody else's.
set local role authenticated;
select pg_temp.act_as(1);
select is(pg_temp.parts(480), 'a 1 1, a 3 1, b 2 0.75, c 1 1, c 2 0.75', 'Without a goal the portion set by hand counts, else 1');
select lives_ok($$insert into public.calorie_goal (kcal, consent_version) values (2000, '1')$$, 'Ana sets a goal');
select results_eq('select user_id, kcal::int, breakfast::int, lunch::int, dinner::int, snack::int from public.calorie_goal',
  $$values ('11111111-0000-0000-0000-000000000000'::uuid, 2000, 25, 35, 30, 10)$$, 'It is hers, with the usual shares');
select throws_ok($$insert into public.calorie_goal (user_id, kcal, consent_version) values ('22222222-0000-0000-0000-000000000000', 2000, '1')$$,
  '42501', null, 'A goal for someone else can''t even be tried');
select throws_ok($$update public.calorie_goal set user_id = '22222222-0000-0000-0000-000000000000'$$, '42501', null, 'Nor given away');
select throws_ok('update public.calorie_goal set kcal = 1199', '23514', null, 'Not under 1,200');
select throws_ok('update public.calorie_goal set kcal = 4501', '23514', null, 'Not over 4,500');
select throws_ok('update public.calorie_goal set lunch = 36', '23514', null, 'The shares are 100 together');
select throws_ok('update public.calorie_goal set lunch = -5, dinner = 70', '23514', null, 'None is negative');
select throws_ok('update public.calorie_goal set consent_version = null', '23502', null, 'No goal without consent');

select pg_temp.act_as(2);
select is((select count(*)::int from public.calorie_goal), 0, 'Ioana sees no goal of Ana''s');
select results_eq('with x as (update public.calorie_goal set kcal = 3000 returning 1) select count(*)::int from x', array[0], 'nor changes it');
select results_eq('with x as (delete from public.calorie_goal returning 1) select count(*)::int from x', array[0], 'nor deletes it');
select lives_ok($$insert into public.calorie_goal (kcal, consent_version) values (1600, '1')$$, 'Her own says nothing of Ana''s');
select is((select kcal::int from public.calorie_goal), 1600, 'and is the only one she sees');
select pg_temp.act_as(5);
select lives_ok($$insert into public.calorie_goal (kcal, consent_version) values (4500, '1')$$, 'Eva has one without a household');
select pg_temp.act_as(4);
select is((select count(*)::int from public.calorie_goal), 0, 'Bogdan sees none');

reset role;
select is((select count(*)::int from public.calorie_goal), 3, 'All three are still there');
select is((select sum(kcal)::int from public.calorie_goal), 8100, 'and as they were');
select ok(not has_table_privilege('anon', 'public.calorie_goal', 'select'), 'Nobody reads goals without signing in');
select ok(not has_table_privilege('service_role', 'public.calorie_goal', 'select'), 'nor does the backend by itself');
select ok(not has_table_privilege('merinde_api', 'public.calorie_goal', 'select'), 'nor its login');
select ok(not has_column_privilege('authenticated', 'public.calorie_goal', 'user_id', 'insert, update'), 'Whose goal it is can''t be written');
-- Whatever else is made to read goals has to be thought about like these.
select results_eq($$
  select p.oid::regproc::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private') and p.prosrc ~ 'calorie_goal|meal_kcal' and has_function_privilege('authenticated', p.oid, 'execute') order by 1$$,
  array['private.dish_size', 'private.worked_out_parts'], 'Two functions know of goals');
select is(pg_get_function_result('private.worked_out_parts'::regproc), 'TABLE(entry_id uuid, user_id uuid, part numeric)', 'One says who and how much');
select is(pg_get_function_result('private.dish_size'::regproc), 'text', 'and the other a word');

---------------------------------------------------------------------------------------------------
-- Who takes how much.
set local role authenticated;
select pg_temp.act_as(3);
select is(pg_temp.parts(480), 'a 1 1.25, a 3 1, b 2 1, c 1 1.5, c 2 1.25', 'From the goals, by meal');
select is(pg_temp.parts(null), 'a 1 1, a 3 1, b 2 0.75, c 1 1, c 2 0.75', 'Without calories the goal doesn''t count');
select is(pg_temp.parts(0), 'a 1 1, a 3 1, b 2 0.75, c 1 1, c 2 0.75', 'nor with none');
select is(pg_temp.parts(100, 'a b'), 'a 1 2, a 3 1, b 2 2', 'At most 2');
select is(pg_temp.parts(5000, 'a b'), 'a 1 0.5, a 3 1, b 2 0.5', 'At least 0.5');
select is(pg_temp.parts(0.0001, 'a'), 'a 1 2, a 3 1', 'Whatever the calories are');
select is(pg_temp.parts(533.4, 'a'), 'a 1 1, a 3 1', 'Just under 1⅛ is 1');
select is(pg_temp.parts(533.3, 'a'), 'a 1 1.25, a 3 1', 'and just over it 1¼');
select is((select count(*)::int from private.worked_out_parts('{bbbbbbbb-0000-0000-0000-00000000000a}', '{480}')), 0, 'Nothing of another household');
select pg_temp.act_as(4);
select is(pg_temp.parts(480), null, 'Bogdan gets nothing of A');
select pg_temp.act_as(5);
select is(pg_temp.parts(480), null, 'nor does Eva, who has no household');

---------------------------------------------------------------------------------------------------
-- The word for the AI. For dinner Ana has 600 and Ioana 480.
select pg_temp.act_as(3);
select is(pg_temp.size('12'), 'medium', 'On average 540');
select is(pg_temp.size('13'), 'medium', 'Only those with a goal count');
select is(pg_temp.size('12', 'snack'), 'light', 'A snack is light');
select is(pg_temp.size('13', 'lunch'), 'hearty', '700 for lunch');
select is(pg_temp.size('1'), null, 'Never about one person');
select pg_temp.act_as(2);
update public.calorie_goal set lunch = 0, dinner = 65;
select is(pg_temp.size('12', 'lunch'), 'hearty', 'Who has nothing for lunch doesn''t make it lighter');
select is(pg_temp.size('23', 'lunch'), null, 'nor says anything alone');
update public.calorie_goal set lunch = 35, dinner = 30;
select pg_temp.act_as(3);
select is(pg_temp.size('11'), null, 'also when named twice');
select is(pg_temp.size('14'), null, 'or with someone from elsewhere');
select is(pg_temp.size('15'), null, 'or with someone without a household');
select is(pg_temp.size('123', 'brunch'), null, 'Nothing for a meal there isn''t');
reset role;
update public.calorie_goal set kcal = 1500 where user_id = '11111111-0000-0000-0000-000000000000';
delete from public.calorie_goal where user_id = '22222222-0000-0000-0000-000000000000';
select is(pg_temp.size('123'), 'medium', '450 is medium');
update public.calorie_goal set kcal = 1499 where user_id = '11111111-0000-0000-0000-000000000000';
select is(pg_temp.size('123'), 'light', 'less is light');
update public.calorie_goal set kcal = 2600, lunch = 40, dinner = 25 where user_id = '11111111-0000-0000-0000-000000000000';
select is(pg_temp.size('123'), 'medium', '650 is medium');
update public.calorie_goal set kcal = 2601 where user_id = '11111111-0000-0000-0000-000000000000';
select is(pg_temp.size('123'), 'hearty', 'more is hearty');
delete from public.calorie_goal where user_id = '11111111-0000-0000-0000-000000000000';
select is(pg_temp.size('123'), null, 'Nobody has a goal');

---------------------------------------------------------------------------------------------------
-- What someone changed for one meal.
set local role authenticated;
select pg_temp.act_as(2);
select lives_ok($$select pg_temp.take('dinner', 3, 1.5)$$, 'Ioana takes more of her dish');
select throws_ok($$select pg_temp.take('lunch', 3, 1.5)$$, '42501', null, 'not of one that isn''t planned');
select throws_ok($$insert into public.meal_portion (household_id, user_id, planned_on, meal, recipe_variant_id, part) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-0000-0000-0000-000000000000', '2026-11-01', 'dinner', 'aaaaaaaa-0000-0000-0000-000000000002', 2)$$,
  '42501', null, 'nor for Ana');
select throws_ok($$update public.meal_portion set recipe_variant_id = 'aaaaaaaa-0000-0000-0000-000000000002'$$, '42501', null, 'nor of a dish she doesn''t eat');
select throws_ok('update public.meal_portion set part = 1.1', '23514', null, 'In quarters');
select throws_ok('update public.meal_portion set part = 2.25', '23514', null, 'at most 2');
select pg_temp.act_as(3);
select throws_ok($$select pg_temp.take('lunch', 2, 1.5)$$, '42501', null, 'Mihai is left out of lunch');
select is((select part from public.meal_portion), 1.5, 'He sees what Ioana takes');
select results_eq('with x as (update public.meal_portion set part = 1 returning 1) select count(*)::int from x', array[0], 'but doesn''t change it');
select results_eq('with x as (delete from public.meal_portion returning 1) select count(*)::int from x', array[0], 'nor take it away');
select pg_temp.act_as(4);
select is((select count(*)::int from public.meal_portion), 0, 'Bogdan doesn''t see it');
select throws_ok($$select pg_temp.take('dinner', 2, 1.5)$$, '42501', null, 'nor takes any of it');
reset role;
select ok(not has_table_privilege('anon', 'public.meal_portion', 'select'), 'Nobody sees it without signing in');

---------------------------------------------------------------------------------------------------
-- What a cooked dish keeps, and who goes.
select throws_ok($$update public.meal_plan_entry set to_cook = 3 where id = 'aaaaaaaa-0000-0000-0000-00000000000a'$$, '23514', null, 'Only a cooked dish keeps anything');
update public.meal_plan_entry set cooked_at = now(), to_cook = 3, cooked_parts = '{"11111111-0000-0000-0000-000000000000": 1.25, "33333333-0000-0000-0000-000000000000": 1}'
where id = 'aaaaaaaa-0000-0000-0000-00000000000a';
insert into public.calorie_goal (user_id, kcal, consent_version) values
  ('11111111-0000-0000-0000-000000000000', 2000, '1'), ('22222222-0000-0000-0000-000000000000', 2000, '1');
delete from public.calorie_goal where user_id = '11111111-0000-0000-0000-000000000000';
select is((select cooked_parts from public.meal_plan_entry where to_cook = 3),
  '{"11111111-0000-0000-0000-000000000000": 1, "33333333-0000-0000-0000-000000000000": 1}', 'Without her goal nothing of it is left');
delete from public.member where user_id = '33333333-0000-0000-0000-000000000000';
select is((select cooked_parts from public.meal_plan_entry where to_cook = 3), '{"11111111-0000-0000-0000-000000000000": 1}', 'Nor of Mihai, who left');
delete from public.member where user_id = '22222222-0000-0000-0000-000000000000';
select is((select count(*)::int from public.meal_portion), 0, 'What Ioana took goes when she leaves');
select is((select count(*)::int from public.calorie_goal where user_id = '22222222-0000-0000-0000-000000000000'), 1, 'and her goal stays');
delete from auth.users;
select is((select count(*)::int from public.calorie_goal), 0, 'With the account goes the goal');

select * from finish();
rollback;
