-- Accounts with and without an email or a name work the same way with the access rules (#1).
-- Email sign-up gives an email; Sign in with Apple may give a relay email or none ("Hide My Email").
-- The rows are inserted straight into auth.users, so this does not exercise sign-in (internal/auth does); it
-- proves the schema never needs an email or a name. The app doesn't save a name yet, so null is the usual one.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

insert into auth.users (id, email, password_hash, apple_user_id, full_name) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test', '$argon2id$made-up', null, null),
  ('22222222-2222-2222-2222-222222222222', 'relay@relay.example.test', null, 'made-up-apple-2', 'Bogdan Ionescu'),
  ('33333333-3333-3333-3333-333333333333', null, null, 'made-up-apple-3', null);

---------------------------------------------------------------------------------------------------
-- Email account, no name.
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select lives_ok($$select set_config('tests.ana', public.create_household('Ana')::text, true)$$,
  'An email account creates a household');
select results_eq(
  $$select role, display_name from public.member$$,
  $$values ('owner', null::text)$$,
  'Without a name the member has no display name; the app asks for one later'
);

---------------------------------------------------------------------------------------------------
-- The name on the account becomes the display name.
set local merinde.user_id to '22222222-2222-2222-2222-222222222222';

select lives_ok($$select set_config('tests.bogdan', public.create_household('Ionescu')::text, true)$$,
  'An account with a relay email and a name creates a household');
select results_eq(
  $$select role, display_name from public.member$$,
  $$values ('owner', 'Bogdan Ionescu')$$,
  'The name on the account becomes the display name'
);

---------------------------------------------------------------------------------------------------
-- No email and no name: it can't join with a bad code, but it can with a real invite.
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select lives_ok($$select set_config('tests.code', (public.create_invite()).code, true)$$, 'Ana creates an invite');

set local merinde.user_id to '33333333-3333-3333-3333-333333333333';
select throws_ok($$select public.join_household('NOSUCHCODE')$$, 'P0002', null, 'An unknown code is refused');
select lives_ok($$select public.join_household(current_setting('tests.code'))$$,
  'An account with no email and no name joins with a real invite');
select results_eq(
  $$select role, display_name from public.member where user_id = auth.uid()$$,
  $$values ('member', null::text)$$,
  'It is a member with no display name'
);

---------------------------------------------------------------------------------------------------
-- Each account sees only its own household.
select is((select count(*) from public.household)::int, 1, 'It sees Ana''s household only');
select is((select id from public.household), current_setting('tests.ana')::uuid, 'And that is Ana''s household');

select * from finish();
rollback;
