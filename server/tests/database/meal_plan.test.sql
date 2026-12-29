-- plan_meals() (issue #11).
begin;
create extension if not exists pgtap with schema extensions;
select plan(39);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.recipe (id, household_id, title, cover_colour) values
  ('00000000-0000-0000-0000-0000000000a1', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Ciorbă', 1),
  ('00000000-0000-0000-0000-0000000000b1', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Secret', 1);
insert into public.recipe_variant (id, household_id, recipe_id) values
  ('00000000-0000-0000-0000-0000000000a2', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000b2', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '00000000-0000-0000-0000-0000000000b1');

create function pg_temp.plan(meals text) returns setof text language sql as $$
  select concat_ws(' ', planned_on, meal, case when planned then 'planned' else 'kept' end)
  from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', meals::jsonb)
$$;
create function pg_temp.entry(day date, a_meal text) returns uuid language sql as $$
  select id from public.meal_plan_entry where planned_on = day and meal = a_meal
$$;
create function pg_temp.shown() returns setof text language sql as $$
  select concat_ws(' ', e.planned_on, e.meal, r.title, e.servings)
  from public.meal_plan_entry e
  left join public.recipe_variant v on v.id = e.recipe_variant_id
  left join public.recipe r on r.id = v.recipe_id
  order by e.planned_on, e.meal
$$;

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select results_eq(
  $$select pg_temp.plan('[
    {"planned_on": "2026-10-30", "meal": "lunch", "servings": 2, "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2"},
    {"planned_on": "2026-10-30", "meal": "dinner", "servings": 3, "replaces": null, "title": "Omletă", "cover_colour": 2, "content": {"servings": 3}}
  ]')$$,
  $$values ('2026-10-30 lunch planned'), ('2026-10-30 dinner planned')$$, 'plans a saved and a new recipe'
);
select results_eq(
  'select pg_temp.shown()', $$values ('2026-10-30 dinner Omletă 3'), ('2026-10-30 lunch Ciorbă 2')$$, 'each with its servings'
);
select is(
  (select created_by from public.recipe where title = 'Omletă'), '11111111-1111-1111-1111-111111111111'::uuid,
  'the new recipe is in the household''s recipes'
);
select results_eq(
  $$select pg_temp.plan('[{"planned_on": "2026-10-30", "meal": "dinner", "replaces": null, "title": "Pilaf", "cover_colour": 2, "content": {}}]')$$,
  $$values ('2026-10-30 dinner kept')$$, 'a meal planned meanwhile by someone else stays'
);
select is((select count(*)::int from public.recipe where title = 'Pilaf'), 0, 'and no recipe is saved for it');

-- Members can't make temporary tables.
reset role;
create temp table before_ as select id, planned_on, meal from public.meal_plan_entry;
grant select on before_ to authenticated;
set local role authenticated;
select results_eq(
  format($$select pg_temp.plan('[{"planned_on": "2026-10-30", "meal": "dinner", "replaces": "%s", "title": "Pilaf", "cover_colour": 2, "content": {}}]')$$,
    pg_temp.entry('2026-10-30', 'dinner')),
  $$values ('2026-10-30 dinner planned')$$, 'replaces the entry the member saw'
);
select results_eq(
  'select pg_temp.shown()', $$values ('2026-10-30 dinner Pilaf'), ('2026-10-30 lunch Ciorbă 2')$$, 'and only that one'
);
select is(
  pg_temp.entry('2026-10-30', 'lunch'), (select id from before_ where meal = 'lunch'), 'the other meal is the same entry'
);
select isnt(
  pg_temp.entry('2026-10-30', 'dinner'), (select id from before_ where meal = 'dinner'), 'the replaced one is new'
);
select results_eq(
  format($$select pg_temp.plan('[{"planned_on": "2026-10-30", "meal": "dinner", "replaces": "%s", "title": "Pilaf", "cover_colour": 2, "content": {}}]')$$,
    (select id from before_ where meal = 'dinner')),
  $$values ('2026-10-30 dinner kept')$$, 'the same request again changes nothing'
);
select is((select count(*)::int from public.recipe where title = 'Pilaf'), 1, 'and saves nothing twice');

delete from public.meal_plan_entry where meal = 'lunch';
select results_eq(
  format($$select pg_temp.plan('[{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "%s", "variant_id": "00000000-0000-0000-0000-0000000000a2"}]')$$,
    (select id from before_ where meal = 'lunch')),
  $$values ('2026-10-30 lunch kept')$$, 'a meal someone removed meanwhile stays removed'
);

select lives_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-10-31", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2", "eaters": ["11111111-1111-1111-1111-111111111111"]}]')$$,
  'a meal can be for some members'
);
select is(
  (select left_out from public.meal_plan_entry where planned_on = '2026-10-31'), '{}'::uuid[],
  'nobody is left out when they are all there are'
);
select throws_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2", "eaters": ["22222222-2222-2222-2222-222222222222"]}]')$$,
  '22023', null, 'but only for members of the household'
);
select throws_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-01", "meal": "lunch", "replaces": null, "title": "Bun", "cover_colour": 1, "content": {}},
    {"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000b2"}]')$$,
  '23503', null, 'another household''s recipe can''t be planned'
);
select is((select count(*)::int from public.recipe where title = 'Bun'), 0, 'and then nothing of the request is saved');
select throws_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-01", "meal": "dinner", "variant_id": "00000000-0000-0000-0000-0000000000a2"}]')$$,
  '22023', null, 'the request says what it replaces'
);
select throws_ok($$select pg_temp.plan('[]')$$, '22023', null, 'there is at least one meal');

-- Someone cooks the meal while a new plan is being made (review of #98).
update public.meal_plan_entry set cooked_at = now() where planned_on = '2026-10-31';
select results_eq(
  format($$select planned, kept, entry_id from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"planned_on": "2026-10-31", "meal": "dinner", "replaces": "%s", "variant_id": "00000000-0000-0000-0000-0000000000a2"}]')$$,
    pg_temp.entry('2026-10-31', 'dinner')),
  $$values (false, 'cooked', null::uuid)$$, 'a cooked meal is left alone, and the answer says why'
);
select isnt((select cooked_at from public.meal_plan_entry where planned_on = '2026-10-31'), null, 'it is still there, and cooked');
select results_eq(
  $$select planned, kept from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"planned_on": "2026-10-30", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2"}]')$$,
  $$values (false, 'changed')$$, 'and one that someone else changed is told apart'
);

-- Who was left out by name (#128). Ana, Dan and Eva are in A; Dan joined after a meal was planned.
reset role;
insert into auth.users (id, email) values
  ('33333333-3333-3333-3333-333333333333', 'dan@example.test'), ('44444444-4444-4444-4444-444444444444', 'eva@example.test');
insert into public.member (household_id, user_id, role, joined_at) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-3333-3333-3333-333333333333', 'member', now() + interval '1 hour'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '44444444-4444-4444-4444-444444444444', 'member', now());
create function pg_temp.out(named uuid[], planned_at timestamptz) returns uuid[] language sql as $$
  select private.left_out('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', named, planned_at)
$$;
create function pg_temp.eat(left_out uuid[], cooked_at timestamptz) returns uuid[] language sql as $$
  select private.eaters('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', left_out, cooked_at)
$$;
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select lives_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-02", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2",
    "left_out": ["44444444-4444-4444-4444-444444444444", "22222222-2222-2222-2222-222222222222", "44444444-4444-4444-4444-444444444444"]}]')$$,
  'someone can be left out by name'
);
select is(
  (select left_out from public.meal_plan_entry where planned_on = '2026-11-02'), '{44444444-4444-4444-4444-444444444444}'::uuid[],
  'only a member is kept, and once'
);
select lives_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-03", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2",
    "eaters": ["11111111-1111-1111-1111-111111111111"]}]')$$,
  'an older app says who eats'
);
select is(
  (select left_out from public.meal_plan_entry where planned_on = '2026-11-03'), '{44444444-4444-4444-4444-444444444444}'::uuid[],
  'then the others are left out, but not who joins later'
);
select throws_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-04", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2", "eaters": []}]')$$,
  '22023', null, 'someone has to eat'
);
select is(pg_temp.out('{44444444-4444-4444-4444-444444444444}', now()), '{44444444-4444-4444-4444-444444444444}'::uuid[], 'left out by name stays out');
select is(pg_temp.out('{33333333-3333-3333-3333-333333333333}', now()), '{}'::uuid[], 'who joined, or came back, after it was planned counts');
select is(pg_temp.out('{44444444-4444-4444-4444-444444444444, null}', now()), '{44444444-4444-4444-4444-444444444444}'::uuid[], 'nor does an empty id hide anyone');
select is(
  pg_temp.out(array(select user_id from public.member), now() + interval '2 hours'), '{}'::uuid[], 'nobody is left out when no one would eat');
select is(pg_temp.eat('{}', null), null, 'everyone eats a meal that nobody is left out of');
select is(
  pg_temp.eat('{44444444-4444-4444-4444-444444444444}', null),
  '{11111111-1111-1111-1111-111111111111, 33333333-3333-3333-3333-333333333333}'::uuid[], 'or everyone but them, with who joined later');
select is(
  pg_temp.eat('{}', now()), '{11111111-1111-1111-1111-111111111111, 44444444-4444-4444-4444-444444444444}'::uuid[],
  'but a cooked meal was for those who were there');

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is(pg_temp.out('{44444444-4444-4444-4444-444444444444}', now()), '{}'::uuid[], 'another household learns nothing from it');
select is(pg_temp.eat('{44444444-4444-4444-4444-444444444444}', now()), null, 'nor who eats');
reset role;
set local role anon;
select throws_ok($$select private.left_out('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '{}', now())$$, '42501', null, 'nor does anyone without signing in');
reset role;
set local role authenticated;

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select throws_ok(
  $$select pg_temp.plan('[{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "00000000-0000-0000-0000-0000000000a2"}]')$$,
  '42501', null, 'another household''s plan can''t be changed'
);

reset role;
set local role anon;
select throws_ok(
  $$select public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[]')$$, '42501', null, 'nor without signing in'
);

select * from finish();
rollback;
