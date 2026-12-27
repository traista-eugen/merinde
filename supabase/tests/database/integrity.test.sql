-- What a member can't fake inside their own household: who ticked a list item and when,
-- who created a row, and where a receipt's photo lives.
begin;
create extension if not exists pgtap with schema extensions;
select plan(29);

-- Ana and Bogdan share household A. Carmen is in household B.
insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'carmen@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'member'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '33333333-3333-3333-3333-333333333333', 'owner');
insert into public.product (id, canonical_name, default_unit) values
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'garlic', 'g');
insert into public.recipe (id, household_id, title) values
  ('aaaaaaaa-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Garlic soup');
insert into public.recipe_variant (id, household_id, recipe_id) values
  ('aaaaaaaa-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000003');

---------------------------------------------------------------------------------------------------
-- Ticking a list item records the caller and the time, whatever the app sends.
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

insert into public.shopping_list_item (id, household_id, name, checked, checked_by, checked_at, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000007', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'milk', true,
   '22222222-2222-2222-2222-222222222222', '2001-01-01', '22222222-2222-2222-2222-222222222222');
select results_eq(
  $$select checked_by, checked_at = now(), created_by from public.shopping_list_item$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid, true, '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'An item added already ticked is stamped with the caller and now, not with what the app sent'
);

-- Bogdan edits the item Ana ticked.
set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';

update public.shopping_list_item
  set checked_by = '33333333-3333-3333-3333-333333333333', checked_at = '2001-01-01';
select results_eq(
  $$select checked_by, checked_at = now() from public.shopping_list_item$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid, true)$$,
  'A ticked item''s checked_by and checked_at can''t be rewritten'
);
update public.shopping_list_item
  set checked = true, checked_by = '22222222-2222-2222-2222-222222222222', name = 'oat milk';
select results_eq(
  $$select name, checked_by from public.shopping_list_item$$,
  $$values ('oat milk', '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'Editing a ticked item keeps who ticked it'
);
update public.shopping_list_item set created_by = '33333333-3333-3333-3333-333333333333';
select results_eq(
  $$select created_by from public.shopping_list_item$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid)$$,
  'A list item''s created_by can''t be rewritten'
);
update public.shopping_list_item set checked = false, checked_by = '11111111-1111-1111-1111-111111111111', checked_at = now();
select results_eq(
  $$select checked_by, checked_at from public.shopping_list_item$$,
  $$values (null::uuid, null::timestamptz)$$,
  'Unticking clears who and when'
);
update public.shopping_list_item set checked = true, checked_by = '11111111-1111-1111-1111-111111111111', checked_at = '2001-01-01';
select results_eq(
  $$select checked_by, checked_at = now() from public.shopping_list_item$$,
  $$values ('22222222-2222-2222-2222-222222222222'::uuid, true)$$,
  'Ticking again records the member who ticked, not the one the app named'
);

---------------------------------------------------------------------------------------------------
-- Authorship comes from the session.
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

insert into public.recipe (id, household_id, title, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000013', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Planted', '22222222-2222-2222-2222-222222222222');
select is(
  (select created_by from public.recipe where id = 'aaaaaaaa-0000-0000-0000-000000000013'),
  '11111111-1111-1111-1111-111111111111',
  'A recipe is created by the caller, not by the user the app named'
);
update public.recipe set created_by = '33333333-3333-3333-3333-333333333333', title = 'Renamed'
  where id = 'aaaaaaaa-0000-0000-0000-000000000013';
select results_eq(
  $$select title, created_by from public.recipe where id = 'aaaaaaaa-0000-0000-0000-000000000013'$$,
  $$values ('Renamed', '11111111-1111-1111-1111-111111111111'::uuid)$$,
  'A recipe''s created_by can''t be rewritten'
);
insert into public.recipe (id, household_id, title, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000023', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'No author', null);
select is(
  (select created_by from public.recipe where id = 'aaaaaaaa-0000-0000-0000-000000000023'),
  '11111111-1111-1111-1111-111111111111',
  'A recipe can''t be added without an author'
);
insert into public.recipe_version (household_id, recipe_variant_id, version, content, created_by) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-000000000004', 1, '{}', '22222222-2222-2222-2222-222222222222');
select results_eq(
  $$select created_by from public.recipe_version$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid)$$,
  'A recipe version is created by the caller'
);
insert into public.pantry_event (household_id, product_id, change, unit, reason, user_id) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'cccccccc-cccc-cccc-cccc-cccccccccccc', -1, 'g', 'thrown_away', '33333333-3333-3333-3333-333333333333');
select results_eq(
  $$select user_id from public.pantry_event$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid)$$,
  'A pantry event belongs to the caller, not to the user the app named'
);
insert into public.receipt (id, household_id, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000008', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222');
select results_eq(
  $$select created_by from public.receipt$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid)$$,
  'A receipt is created by the caller'
);

---------------------------------------------------------------------------------------------------
-- A receipt's photo stays in its household's folder: the backend reads it with the service role.
select throws_ok(
  $$insert into public.receipt (household_id, photo_path)
    values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg')$$,
  '23514', null, 'A receipt can''t be added pointing at B''s photo'
);
select throws_ok(
  $$update public.receipt set photo_path = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A receipt can''t be repointed at B''s photo'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/../bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path can''t climb out of the household''s folder'
);
-- A URL parser reads %2e%2e as '..' and a backslash as '/', so the backend's fetch would leave the folder.
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/%2e%2e/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path can''t climb out with %2e%2e'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/%2E%2E/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path can''t climb out with %2E%2E'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/.%2e/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path can''t climb out with .%2e'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/x\..\..\bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb\receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path can''t climb out with backslashes'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/receipt.jpg?download=x#y z'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path takes only plain file names: no ?, #, spaces or other URL syntax'
);
select throws_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path needs a file name'
);
select throws_ok(
  $$update public.receipt set photo_path = 'receipt.jpg' where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'A photo path needs the household''s folder'
);
select throws_ok(
  $$update public.receipt set photo_path = 'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA/receipt.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  '23514', null, 'The folder is the household id exactly as Storage writes it, in lower case'
);
select lives_ok(
  $$update public.receipt set photo_path = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/2026/receipt.v2.jpg'
    where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  'A receipt can point at a photo in its own household''s folder'
);
select lives_ok(
  $$update public.receipt set photo_path = null where id = 'aaaaaaaa-0000-0000-0000-000000000008'$$,
  'A receipt can have no photo'
);

---------------------------------------------------------------------------------------------------
-- The backend has no signed-in user, so it may set the stamps itself (imports, the demo household).
set local role service_role;
set local request.jwt.claims to '{"role": "service_role"}';

insert into public.shopping_list_item (id, household_id, name, checked, checked_by, checked_at, created_by) values
  ('aaaaaaaa-0000-0000-0000-000000000017', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'eggs', true,
   '22222222-2222-2222-2222-222222222222', '2026-10-20 10:00+00', '22222222-2222-2222-2222-222222222222');
select results_eq(
  $$select checked_by, checked_at, created_by from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000017'$$,
  $$values ('22222222-2222-2222-2222-222222222222'::uuid, '2026-10-20 10:00+00'::timestamptz, '22222222-2222-2222-2222-222222222222'::uuid)$$,
  'The backend can record who ticked and created an item'
);
update public.shopping_list_item set checked_by = '11111111-1111-1111-1111-111111111111'
  where id = 'aaaaaaaa-0000-0000-0000-000000000017';
select is(
  (select checked_by from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000017'),
  '11111111-1111-1111-1111-111111111111',
  'The backend can correct who ticked an item'
);
select throws_ok(
  $$insert into public.receipt (household_id, photo_path)
    values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/receipt.jpg')$$,
  '23514', null, 'Even the backend can''t point a receipt at another household''s photo'
);
insert into public.pantry_event (household_id, product_id, change, unit, reason, user_id) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'cccccccc-cccc-cccc-cccc-cccccccccccc', 250, 'g', 'bought', '22222222-2222-2222-2222-222222222222');
select is(
  (select count(*)::int from public.pantry_event where user_id = '22222222-2222-2222-2222-222222222222'),
  1,
  'The backend can record a pantry event for a member'
);

reset role;

select * from finish();
rollback;
