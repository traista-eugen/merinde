-- create_recipe_variant saves a variant and its version 1 in one step (#5), only for a member.
begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.recipe (id, household_id, title) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Pie'),
  ('bbbbbbbb-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Soup');
insert into public.recipe_variant (household_id, recipe_id) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001');

---------------------------------------------------------------------------------------------------
-- Ana, in household A.
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select results_eq(
  $$select variant_name from public.create_recipe_variant(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001',
      '  No eggs ', '{"servings": 4}', 'Yogurt instead of eggs')$$,
  $$values ('No eggs')$$, 'Ana adds a variant, with its name trimmed'
);
select results_eq(
  $$select v.version, v.content ->> 'servings', v.change_note, v.created_by
      from public.recipe_version v join public.recipe_variant r on r.id = v.recipe_variant_id
      where r.name = 'No eggs'$$,
  $$values (1, '4', 'Yogurt instead of eggs', '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'Its history starts at version 1, stamped with her id'
);
select results_eq(
  $$select variant_name from public.create_recipe_variant(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'no EGGS', '{}')$$,
  $$values ('no EGGS 2')$$, 'A name that is taken gets a number'
);
select results_eq(
  $$select variant_name from public.create_recipe_variant(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'No eggs', '{}')$$,
  $$values ('No eggs 3')$$, 'And the next one the next number'
);
select throws_ok(
  $$select * from public.create_recipe_variant('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', '  ', '{}')$$,
  '23514', null, 'An empty name is refused'
);
select throws_ok(
  $$select * from public.create_recipe_variant('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'X', '[]')$$,
  '22023', null, 'Content must be an object'
);
select throws_ok(
  $$select * from public.create_recipe_variant('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-0000-0000-0000-000000000001', 'X', '{}')$$,
  'P0002', null, 'Ana can''t add to household B''s recipe'
);
select throws_ok(
  $$select * from public.create_recipe_variant('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'bbbbbbbb-0000-0000-0000-000000000001', 'X', '{}')$$,
  'P0002', null, 'Nor by naming her own household'
);
select is((select count(*)::int from public.recipe_variant), 4, 'Refused saves added no variants');

-- The app renames and deletes with plain table calls.
select lives_ok($$update public.recipe_variant set name = 'Vegan' where name = 'no EGGS 2'$$, 'Ana renames a variant');
delete from public.recipe_variant where name = 'Vegan';
select is((select count(*)::int from public.recipe_version), 2, 'Deleting a variant deletes its versions');

---------------------------------------------------------------------------------------------------
reset role;
select ok(not has_function_privilege('anon', 'public.create_recipe_variant(uuid, uuid, text, jsonb, text)', 'execute'), 'Anon can''t execute it');
set local role authenticated;
set local request.jwt.claims to '{}';
select throws_ok(
  $$select * from public.create_recipe_variant('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000001', 'X', '{}')$$,
  '42501', 'sign in first', 'Without a user in the token it asks to sign in'
);
set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';
select is_empty('select 1 from public.recipe_variant where name like ''No eggs%''', 'Bogdan sees none of them');

select * from finish();
rollback;
