-- AI requests (#95): only the person who asked reaches the answer, and an answer is there or it still runs.
-- And the admin website's sign-in tables, which no API role reaches.
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

-- Ana and Ioana share a household; Bogdan has his own.
insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'ioana@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'member'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '33333333-3333-3333-3333-333333333333', 'owner');

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select lives_ok($$
  insert into public.ai_request (id, household_id, fingerprint, attempt, running_until) values
    ('00000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', sha256('x'), gen_random_uuid(), now() + interval '1 minute')$$,
  'Ana starts a request');
select lives_ok($$
  update public.ai_request set answer = '{"allergy": "nuts"}', running_until = null where id = '00000000-0000-0000-0000-000000000001'$$,
  'And it is answered');
select throws_ok($$update public.ai_request set answer = null where id = '00000000-0000-0000-0000-000000000001'$$,
  '23514', null, 'A request runs, is answered or is stopped');
select throws_ok($$update public.ai_request set stopped = true where id = '00000000-0000-0000-0000-000000000001'$$,
  '23514', null, 'One that is answered can''t be stopped');
select throws_ok($$
  insert into public.ai_request (id, household_id, fingerprint, attempt, running_until) values
    ('00000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', sha256('x'), gen_random_uuid(), now())$$,
  '23505', null, 'The same id can''t start twice');
select throws_ok($$
  insert into public.ai_request (id, household_id, fingerprint, attempt, running_until) values
    ('00000000-0000-0000-0000-000000000002', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', sha256('x'), gen_random_uuid(), now())$$,
  '42501', null, 'Not in another household');
select throws_ok($$
  insert into public.ai_request (user_id, id, household_id, fingerprint, attempt, running_until) values
    ('22222222-2222-2222-2222-222222222222', '00000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', sha256('x'), gen_random_uuid(), now())$$,
  '42501', null, 'Nor in someone else''s name');

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is_empty('select id from public.ai_request', 'Ioana doesn''t see Ana''s request, though they share a household');
select lives_ok($$
  insert into public.ai_request (id, household_id, fingerprint, attempt, running_until) values
    ('00000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', sha256('x'), gen_random_uuid(), now())$$,
  'The same id from two people is two requests');
delete from public.ai_request where user_id = '11111111-1111-1111-1111-111111111111';

set local role service_role;
select is((select count(*)::int from public.ai_request), 2, 'And she can''t delete it; the clean-up sees both');
select throws_ok('update public.ai_request set created_at = now()', '42501', null, 'The clean-up only deletes');
reset role;

delete from auth.users where id = '11111111-1111-1111-1111-111111111111';
select is((select count(*)::int from public.ai_request), 1, 'An account''s requests go with it');

---------------------------------------------------------------------------------------------------
insert into public.app_admin (user_id) values ('33333333-3333-3333-3333-333333333333');
insert into auth.admin_codes (user_id) values ('33333333-3333-3333-3333-333333333333');
insert into auth.admin_sessions (user_id, token_hash, expires_at) values
  ('33333333-3333-3333-3333-333333333333', sha256('t'), now() + interval '1 hour');
select is(
  (select count(*)::int
   from unnest(array['anon', 'authenticated', 'service_role', 'merinde_api']) r,
     unnest(array['admin_codes', 'admin_sessions']) t, unnest(array['select', 'insert', 'update', 'delete']) p
   where has_table_privilege(r, 'auth.' || t, p)),
  0, 'No API role has any right on the admin sign-in tables');
select ok(
  not has_table_privilege('merinde_backend', 'auth.admin_codes', 'insert')
  and not has_table_privilege('merinde_backend', 'public.app_admin', 'insert'),
  'The running program can''t make an admin, or a first-time setup');
select throws_ok($$update auth.admin_codes set confirmed_at = now()$$, '23514', null, 'No authenticator is confirmed without a secret');
select throws_ok($$update auth.admin_codes set secret_encrypted = 'JBSWY3DPEHPK3PXP'$$, '23514', null, 'A plain secret is too short to be stored');
delete from public.app_admin;
select is(
  (select count(*)::int from auth.admin_codes) + (select count(*)::int from auth.admin_sessions),
  0, 'Someone who is no admin any more loses the code and the sessions');

select * from finish();
rollback;
