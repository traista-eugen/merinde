-- Accounts created by the two sign-in methods (#1) work the same way with the access rules.
-- Email sign-up gives an email and maybe a name; Sign in with Apple can give neither
-- (the name only arrives on the first sign-in, and "Hide My Email" may be turned on).
begin;
create extension if not exists pgtap with schema extensions;
select plan(8);

insert into auth.users (id, email, raw_app_meta_data, raw_user_meta_data) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test',
   '{"provider": "email", "providers": ["email"]}', '{}'),
  ('22222222-2222-2222-2222-222222222222', 'relay@privaterelay.appleid.com',
   '{"provider": "apple", "providers": ["apple"]}', '{"full_name": "Bogdan Ionescu"}'),
  ('33333333-3333-3333-3333-333333333333', null,
   '{"provider": "apple", "providers": ["apple"]}', '{}');

---------------------------------------------------------------------------------------------------
-- Email sign-up, no name.
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select lives_ok($$select set_config('tests.ana', public.create_household('Ana')::text, true)$$,
  'An email account creates a household');
select results_eq(
  $$select role, display_name from public.member$$,
  $$values ('owner', null::text)$$,
  'Without a name the member has no display name; the app asks for one later'
);

---------------------------------------------------------------------------------------------------
-- Sign in with Apple, name given: it is used.
set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';

select lives_ok($$select set_config('tests.bogdan', public.create_household('Ionescu')::text, true)$$,
  'An Apple account with a relay email creates a household');
select results_eq(
  $$select role, display_name from public.member$$,
  $$values ('owner', 'Bogdan Ionescu')$$,
  'The name from Apple becomes the display name'
);

---------------------------------------------------------------------------------------------------
-- Sign in with Apple, no email and no name.
set local request.jwt.claims to '{"sub": "33333333-3333-3333-3333-333333333333", "role": "authenticated"}';

select throws_ok($$select public.join_household('NOSUCHCODE')$$, 'P0002', null,
  'An Apple account without an email can use the join RPC (an unknown code is refused, not the account)');
select lives_ok($$select public.create_household('Solo')$$, 'An Apple account with no email or name creates a household');
select results_eq(
  $$select role, display_name from public.member$$,
  $$values ('owner', null::text)$$,
  'It has no display name either'
);

---------------------------------------------------------------------------------------------------
-- Nobody sees another account's household.
select is((select count(*) from public.household)::int, 1, 'Each account sees only its own household');

select * from finish();
rollback;
