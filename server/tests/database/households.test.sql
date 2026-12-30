-- Creating a household, inviting with a code and joining (#2). A user belongs to one household.
begin;
create extension if not exists pgtap with schema extensions;
select plan(37);

insert into auth.users (id, email, full_name) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test', 'Ana Popescu'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test', null),
  ('33333333-3333-3333-3333-333333333333', 'carmen@example.test', null),
  ('44444444-4444-4444-4444-444444444444', 'dan@example.test', null);

---------------------------------------------------------------------------------------------------
-- Ana creates a household and becomes its owner.
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';

select throws_ok($$select public.create_household('   ')$$, '23514', null, 'A household needs a name');
select lives_ok(
  $$select set_config('tests.household', public.create_household('  Popescu  ')::text, true)$$,
  'Ana creates a household'
);
select results_eq(
  $$select id, name, is_demo from public.household$$,
  $$values (current_setting('tests.household')::uuid, 'Popescu', false)$$,
  'Ana sees her new household, trimmed and not a demo'
);
select results_eq(
  $$select user_id, role, display_name from public.member$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid, 'owner', 'Ana Popescu')$$,
  'Ana is its owner, named from her account'
);
select throws_ok($$select public.create_household('Second')$$, '23505', null, 'Ana can''t create a second household');
select throws_ok(
  $$update public.household set is_demo = true$$,
  '42501', null, 'Members can''t mark their household as a demo'
);
select lives_ok($$update public.household set name = 'Familia Popescu'$$, 'The owner can rename the household');

-- Ana creates an invite.
select lives_ok(
  $$select set_config('tests.code', (public.create_invite()).code, true)$$,
  'The owner creates an invite code'
);
select matches(current_setting('tests.code'), '^[A-HJ-NP-Z2-9]{8}$', 'The code is 8 characters without look-alikes');
select ok(
  (select expires_at between now() + interval '47 hours' and now() + interval '49 hours'
   from public.invite where code = current_setting('tests.code')),
  'The code expires in 48 hours'
);

---------------------------------------------------------------------------------------------------
-- Bogdan joins with the code, typed in lower case with a dash.
set local merinde.user_id to '22222222-2222-2222-2222-222222222222';

select is_empty('select 1 from public.household', 'Before joining, Bogdan sees no household');
select is(
  public.join_household(lower(substr(current_setting('tests.code'), 1, 4) || '-' || substr(current_setting('tests.code'), 5))),
  current_setting('tests.household')::uuid,
  'Bogdan joins with the invite code'
);
select results_eq(
  $$select name from public.household$$,
  $$values ('Familia Popescu')$$,
  'Bogdan now sees the household'
);
select results_eq(
  $$select user_id, role from public.member order by role desc$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid, 'owner'), ('22222222-2222-2222-2222-222222222222'::uuid, 'member')$$,
  'Bogdan is a member next to Ana'
);
select throws_ok($$select public.join_household(current_setting('tests.code'))$$, '23505', null, 'Bogdan can''t join twice');
select results_eq(
  $$select uses, max_uses from public.invite where code = current_setting('tests.code')$$,
  $$values (1::smallint, 5::smallint)$$,
  'Joining used one of the code''s 5 places'
);
select throws_ok($$select public.create_household('Mine')$$, '23505', null, 'Bogdan can''t also create a household');
select throws_ok($$select public.create_invite()$$, '42501', null, 'Only the owner creates invites');
select lives_ok(
  $$update public.household set name = 'Renamed by Bogdan'$$,
  'A member''s rename runs but changes nothing'
);
select results_eq($$select name from public.household$$, $$values ('Familia Popescu')$$, 'Only the owner renames the household');

-- Bogdan records his own allergies, but can't change Ana's.
update public.member set allergies = '{nuts}' where user_id = '22222222-2222-2222-2222-222222222222';
update public.member set allergies = '{gluten}' where user_id = '11111111-1111-1111-1111-111111111111';
select results_eq(
  $$select user_id, allergies from public.member order by role desc$$,
  $$values ('11111111-1111-1111-1111-111111111111'::uuid, '{}'::text[]), ('22222222-2222-2222-2222-222222222222'::uuid, '{nuts}'::text[])$$,
  'Members edit only their own allergies'
);
select throws_ok(
  $$update public.member set role = 'owner' where user_id = '22222222-2222-2222-2222-222222222222'$$,
  '42501', null, 'Members can''t make themselves owner'
);

-- Bogdan sets how much Ana eats. Only through the function: the row itself stays hers.
select ok(public.set_portion('11111111-1111-1111-1111-111111111111', 1.25), 'Any member sets anyone''s portion');
select is(
  (select portion from public.member where user_id = '11111111-1111-1111-1111-111111111111'), 1.25, 'Everyone in the household sees it');
select throws_ok(
  $$update public.member set portion = 2$$, '42501', null, 'It can''t be changed without the function');
select throws_ok(
  $$select public.set_portion('11111111-1111-1111-1111-111111111111', 1.1)$$, '23514', null, 'Only quarters');
select throws_ok(
  $$select public.set_portion('11111111-1111-1111-1111-111111111111', 2.25)$$, '23514', null, 'At most two');

---------------------------------------------------------------------------------------------------
-- Carmen already has her own household, so she can't join a second one.
set local merinde.user_id to '33333333-3333-3333-3333-333333333333';

select lives_ok($$select public.create_household('Ionescu')$$, 'Carmen creates her own household');
select throws_ok(
  $$select public.join_household(current_setting('tests.code'))$$,
  '23505', null, 'Joining a second household is refused'
);

select ok(not public.set_portion('11111111-1111-1111-1111-111111111111', 2), 'Nobody sets a portion in another household');

---------------------------------------------------------------------------------------------------
-- Dan has no household: wrong and expired codes are refused.
set local merinde.user_id to '44444444-4444-4444-4444-444444444444';

select throws_ok($$select public.join_household('ZZZZ-ZZZZ')$$, 'P0002', null, 'An unknown code is refused');

reset role;
update public.invite set uses = max_uses where code = current_setting('tests.code');
set local role authenticated;

select throws_ok(
  $$select public.join_household(current_setting('tests.code'))$$,
  'P0002', null, 'A used-up code is refused'
);

reset role;
select throws_ok(
  $$update public.invite set uses = max_uses + 1 where code = current_setting('tests.code')$$,
  '23514', null, 'A code can''t be used more often than its limit'
);
update public.invite set uses = 1, expires_at = now() - interval '1 minute' where code = current_setting('tests.code');
set local role authenticated;

select throws_ok(
  $$select public.join_household(current_setting('tests.code'))$$,
  'P0002', null, 'An expired code is refused'
);
select is_empty('select 1 from public.member', 'Dan is still in no household');

reset role;

select results_eq(
  $$select h.name, count(*)::int from public.member m join public.household h on h.id = m.household_id group by h.name order by h.name$$,
  $$values ('Familia Popescu', 2), ('Ionescu', 1)$$,
  'Each user is in exactly one household'
);
select throws_ok(
  $$insert into public.member (household_id, user_id) values (current_setting('tests.household')::uuid, '33333333-3333-3333-3333-333333333333')$$,
  '23505', null, 'The database itself refuses a second membership, even from the backend'
);

select * from finish();
rollback;
