-- Photos (#116): only the household has them, nobody learns of another household's, and which of them go by themselves.
begin;
create extension if not exists pgtap with schema extensions;
select plan(29);

-- Ana is in household A, Bogdan in household B. Both have a photo with the same id.
insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.photo (id, household_id, kind, bytes, width, height) values
  ('00000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 9, 60, 40),
  ('00000000-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40),
  ('00000000-0000-0000-0000-000000000002', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40);

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select results_eq('select distinct household_id from public.photo', $$values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid)$$,
  'Ana sees only her household''s photos');
select lives_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height)
    values ('00000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 9, 60, 40)$$,
  'An id that B uses is free for Ana, so she learns nothing');
select throws_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height)
    values ('00000000-0000-0000-0000-000000000003', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40)$$,
  '42501', null, 'Ana can''t add a photo to B');
select throws_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height)
    values ('00000000-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40)
    on conflict (household_id, id) do update set bytes = 1$$,
  '42501', null, 'Nor write over B''s');
select is((select created_by from public.photo where id = '00000000-0000-0000-0000-000000000002'),
  '11111111-1111-1111-1111-111111111111', 'A photo is by whoever sent it');
select throws_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height, created_by) values ('00000000-0000-0000-0000-000000000003',
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 9, 60, 40, '22222222-2222-2222-2222-222222222222')$$,
  '42501', null, 'Nobody can say it was someone else');
select throws_ok('update public.photo set created_at = now()', '42501', null, 'Nor when');
select throws_ok('update public.photo set household_id = ''bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb''', '42501', null, 'A photo can''t move to B');
update public.photo set bytes = 10;
delete from public.photo where household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
select throws_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height)
    values ('00000000-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'selfie', 9, 60, 40)$$,
  '23514', null, 'Only known kinds');
select throws_ok(
  $$insert into public.photo (id, household_id, kind, bytes, width, height)
    values ('00000000-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 9, 2049, 40)$$,
  '23514', null, 'At most 2048 pixels');
select throws_ok('select public.delete_unused_photos()', '42501', null, 'Ana can''t start the clean-up');
select throws_ok('select private.photo_is_used(p) from public.photo p', '42501', null, 'Nor ask what it asks');

set local role anon;
set local merinde.user_id to '';
select throws_ok('select 1 from public.photo', '42501', null, 'Anon can''t read photos');
set local role service_role;
select throws_ok('select 1 from public.photo', '42501', null, 'The backend has no use for them either');
reset role;
select results_eq('select bytes from public.photo where household_id = ''bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb''', 'values (9), (9)',
  'B''s photos are all still there, unchanged');

---------------------------------------------------------------------------------------------------
-- The clean-up. Today nobody can say what is used, so nothing goes.
update public.photo set created_at = now() - interval '1 year';
set local role service_role;
select is(public.delete_unused_photos(), 0, 'Nothing goes while nobody can say what is used');
reset role;
select is((select count(*)::int from public.photo), 4, 'All are there');

-- How a table that shows photos joins in, as in docs/recipe-photos.md.
create table public.album (
  household_id uuid not null references public.household (id) on delete cascade,
  photo_id uuid not null,
  foreign key (photo_id, household_id) references public.photo (id, household_id) on delete cascade
);
alter table public.album owner to merinde; -- as in a migration
create or replace function private.photo_is_used(one public.photo) returns boolean
language sql stable set search_path = ''
as $$
  select case one.kind when 'recipe' then
    exists (select 1 from public.album a where a.photo_id = one.id and a.household_id = one.household_id)
  end
$$;
insert into public.album values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-000000000001');
select throws_ok(
  $$insert into public.album values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-000000000009')$$,
  '23503', null, 'Nothing can show a photo that isn''t there');
insert into public.photo (id, household_id, kind, bytes, width, height, created_at) values
  ('00000000-0000-0000-0000-000000000004', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40, now() - interval '23 hours');
select throws_ok(
  $$insert into public.album values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-000000000004')$$,
  '23503', null, 'Nor another household''s');
set local role service_role;
select is(public.delete_unused_photos(), 3, 'Photos nothing shows go');
select is(public.delete_unused_photos(), 0, 'Once');
reset role;
select results_eq('select left(household_id::text, 1), right(id::text, 1) from public.photo order by 1', $$values ('a', '1'), ('b', '4')$$,
  'The one that is shown stays, and one that is a day old at most');

-- A kind nobody has a rule for stays, whatever its age.
alter table public.photo drop constraint photo_kind_check;
insert into public.photo (id, household_id, kind, bytes, width, height, created_at) values
  ('00000000-0000-0000-0000-000000000005', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'later', 9, 60, 40, now() - interval '1 year');
select is(public.delete_unused_photos(), 0, 'A new kind without a rule stays');

-- Someone puts a photo to use while the clean-up is at it: it asks again before it deletes. The first answer here is no.
create sequence public.asked owned by none;
alter sequence public.asked owner to merinde;
create or replace function private.photo_is_used(one public.photo) returns boolean
language sql volatile set search_path = ''
as $$ select case when one.id = '00000000-0000-0000-0000-000000000001' then nextval('public.asked') > 1 end $$;
select is(public.delete_unused_photos(), 0, 'One that is put to use meanwhile stays');
select is((select last_value::int from public.asked), 2, 'It was asked about twice');

---------------------------------------------------------------------------------------------------
-- What goes with what.
delete from public.photo where id = '00000000-0000-0000-0000-000000000001';
select is((select count(*)::int from public.album), 0, 'A deleted photo is nowhere any more');
delete from auth.users where email = 'bogdan@example.test';
select is((select count(*)::int from public.photo where household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'), 2,
  'Photos of someone whose account is removed stay with the household');
select is((select count(created_by)::int from public.photo), 0, 'without their name');
delete from public.household where id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
select is((select count(*)::int from public.photo), 0, 'A deleted household has no photos');

select * from finish();
rollback;
