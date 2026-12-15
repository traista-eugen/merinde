-- create_recipe saves a recipe, its Original variant and version 1 in one step (#3),
-- and only for a member of the household.
begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');

---------------------------------------------------------------------------------------------------
-- Ana, in household A.
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select lives_ok(
  $$select set_config('tests.recipe',
      (select recipe_id::text from public.create_recipe(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '  Spinach pie  ', 2::smallint,
        '{"servings": 4, "ingredients": [], "steps": ["Bake."]}', 'Written from "spinach pie"')), true)$$,
  'Ana saves a recipe'
);
select results_eq(
  $$select title, cover_colour, household_id, created_by from public.recipe$$,
  $$values ('Spinach pie', 2::smallint, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid, '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'The recipe is trimmed and stamped with her id'
);
select results_eq(
  $$select name, recipe_id from public.recipe_variant$$,
  $$values ('Original', current_setting('tests.recipe')::uuid)$$,
  'It has one variant, named Original'
);
select results_eq(
  $$select version, content ->> 'servings', change_note, created_by from public.recipe_version$$,
  $$values (1, '4', 'Written from "spinach pie"', '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'Version 1 holds the content and the note'
);
select results_eq(
  $$select count(*)::int from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 1::smallint, '{}')$$,
  $$values (1)$$,
  'The change note is optional'
);

-- Nothing is left behind when a step fails.
select throws_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '   ', 1::smallint, '{}')$$,
  '23514', null, 'An empty title is refused'
);
select throws_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 7::smallint, '{}')$$,
  '23514', null, 'A cover colour outside 1-6 is refused'
);
select throws_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 1::smallint, '[]')$$,
  '22023', null, 'Content must be an object'
);
select is((select count(*)::int from public.recipe), 2, 'Failed saves added no recipes');
select throws_ok(
  $$select * from public.create_recipe('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Intruder', 1::smallint, '{}')$$,
  '42501', null, 'Ana can''t save into household B'
);

---------------------------------------------------------------------------------------------------
-- Not signed in: the grant is closed to anon, and a token without a user is refused by the function.
reset role;
select ok(not has_function_privilege('anon', 'public.create_recipe(uuid, text, smallint, jsonb, text)', 'execute'), 'Anon can''t execute it');
select ok(has_function_privilege('authenticated', 'public.create_recipe(uuid, text, smallint, jsonb, text)', 'execute'), 'Signed-in users can');
set local role authenticated;
set local request.jwt.claims to '{}';
select throws_ok(
  $$select * from public.create_recipe('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup', 1::smallint, '{}')$$,
  '42501', 'sign in first', 'Without a user in the token it asks to sign in'
);

---------------------------------------------------------------------------------------------------
-- Bogdan, in household B, sees none of it.
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';
select is_empty('select 1 from public.recipe', 'Bogdan sees no recipes of household A');
select is_empty('select 1 from public.recipe_version', 'Bogdan sees no versions of household A');

reset role;
select is((select count(*)::int from public.recipe_version where version = 1), 2, 'Each saved recipe has version 1');

select * from finish();
rollback;
