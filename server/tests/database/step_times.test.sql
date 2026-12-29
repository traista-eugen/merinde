-- Step times (#110): one per step, saved with a version or added to it once, by its household only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'ioana@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-3333-3333-3333-333333333333', 'member'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.recipe (id, household_id, title) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Pie');
insert into public.recipe_variant (id, household_id, recipe_id) values
  ('aaaaaaaa-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001');
-- Saved before there were times: one with two steps, and one from a test long ago without any.
insert into public.recipe_version (id, household_id, recipe_variant_id, version, content, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000002', 1,
    '{"steps": ["Mix.", "Bake."]}', '11111111-1111-1111-1111-111111111111'),
  ('aaaaaaaa-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000002', 2,
    '{"servings": 4}', '11111111-1111-1111-1111-111111111111');

create function pg_temp.set_times(version_id uuid, times jsonb) returns integer language plpgsql as $$
declare n integer;
begin
  update public.recipe_version set step_times = times where id = version_id;
  get diagnostics n = row_count;
  return n;
end;
$$;

---------------------------------------------------------------------------------------------------
-- Bogdan, in household B.
set local role authenticated;
set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is(pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '[1, 2]'), 0, 'Bogdan can''t add times to household A''s recipe');
select is_empty('select step_times from public.recipe_version', 'Nor see any');

---------------------------------------------------------------------------------------------------
-- Ioana, a member of household A, adds them to a version that Ana saved.
set local merinde.user_id to '33333333-3333-3333-3333-333333333333';
select throws_ok($$select pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '[1]')$$, '23514', null, 'One time for two steps is refused');
select throws_ok($$select pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '[1, 2, 3]')$$, '23514', null, 'So are three');
select throws_ok($$select pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '{"a": 1, "b": 2}')$$, '23514', null, 'And what isn''t a list');
select throws_ok($$select pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', 'null')$$, '23514', null, 'And a JSON null');
select throws_ok($$select pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000004', '[]')$$, '23514', null, 'A recipe without steps has no times');
select is(pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '[1, 2]'), 1, 'Ioana adds the times');
select is(pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', '[3, 4]'), 0, 'They can''t be changed after that');
select is(pg_temp.set_times('aaaaaaaa-0000-0000-0000-000000000003', null), 0, 'Nor taken away');
select results_eq(
  $$select version, step_times, content, created_by from public.recipe_version where id = 'aaaaaaaa-0000-0000-0000-000000000003'$$,
  $$values (1, '[1, 2]'::jsonb, '{"steps": ["Mix.", "Bake."]}'::jsonb, '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'The first ones stay, and nothing else of the version changed'
);
select is((select count(*)::int from public.recipe_version), 2, 'There is no new version');

-- Only that column, also while it is empty.
select throws_ok($$update public.recipe_version set content = '{}' where version = 2$$, '42501', null, 'The content can''t be changed');
select throws_ok($$update public.recipe_version set step_times = '[]', content = '{"steps": []}' where version = 2$$, '42501', null, 'Nor together with the times');
select throws_ok($$update public.recipe_version set version = 9 where version = 2$$, '42501', null, 'Nor the number');
select throws_ok($$update public.recipe_version set change_note = 'x' where version = 2$$, '42501', null, 'Nor the note');

---------------------------------------------------------------------------------------------------
-- Whatever saves a recipe can save its times.
select lives_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 1::smallint, '{"steps": ["Boil."]}', null, '[5]')$$,
  'A recipe is saved'
);
select results_eq(
  $$select step_times from public.recipe_version where content = '{"steps": ["Boil."]}'$$,
  $$values ('[5]'::jsonb)$$, 'With its times'
);
select lives_ok(
  $$select * from public.create_recipe_variant('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'Vegan', '{"steps": ["Fry."]}', null, '[6]')$$,
  'A variant is saved'
);
select results_eq(
  $$select step_times from public.recipe_version where content = '{"steps": ["Fry."]}'$$,
  $$values ('[6]'::jsonb)$$, 'With its times'
);
select throws_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 1::smallint, '{"steps": ["Boil."]}', null, '[5, 6]')$$,
  '23514', null, 'Times that don''t fit the steps aren''t'
);
select lives_ok(
  $$select * from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[
      {"planned_on": "2026-10-30", "meal": "lunch", "replaces": null, "title": "Stew", "cover_colour": 1, "content": {"steps": ["Stew."]}, "step_times": [7]},
      {"planned_on": "2026-10-30", "meal": "dinner", "replaces": null, "title": "Rice", "cover_colour": 1, "content": {"steps": ["Rice."]}}]')$$,
  'A plan with two new recipes'
);
select results_eq(
  $$select content -> 'steps' ->> 0, step_times from public.recipe_version where content in ('{"steps": ["Stew."]}', '{"steps": ["Rice."]}') order by 1$$,
  $$values ('Rice.', null::jsonb), ('Stew.', '[7]'::jsonb)$$, 'Has the times of the one that came with them'
);

---------------------------------------------------------------------------------------------------
set local role anon;
set local merinde.user_id to '';
select throws_ok($$update public.recipe_version set step_times = '[1, 2]'$$, '42501', null, 'Anon can''t add any');

reset role;
select * from finish();
rollback;
