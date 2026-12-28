-- add_to_shopping_list() (issues #33 and #7).
begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.product (id, canonical_name, default_unit, household_id) values
  ('00000000-0000-0000-0000-0000000000b1', 'Făină', 'g', null),
  ('00000000-0000-0000-0000-0000000000b2', 'Secret', 'g', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');

create function pg_temp.add(items text) returns setof text language sql as $$
  select concat_ws(' ', l.name, case when a.added then 'added' else 'raised' end, trim_scale(a.previous_quantity), a.previous_unit)
  from public.add_to_shopping_list('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', items::jsonb) a
  join public.shopping_list_item l on l.id = a.id
$$;
-- The join above reads the rows as they were when the statement began, so this lists them afterwards.
create function pg_temp.list() returns setof text language sql as $$
  select concat_ws(' ', name, trim_scale(quantity), unit) from public.shopping_list_item where not checked order by 1
$$;

set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select is(
  (select count(*)::int from public.add_to_shopping_list('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "Făină", "product_id": "00000000-0000-0000-0000-0000000000b1", "quantity": 200, "unit": "g"},
      {"name": "Sare"}, {"name": "ouă", "quantity": 3}]')),
  3, 'adds every food'
);
select results_eq(
  'select pg_temp.list()', $$values ('Făină 200 g'), ('ouă 3 pc'), ('Sare')$$, 'with its amount, in pieces when no unit is given'
);
select is(
  (select created_by from public.shopping_list_item where name = 'Sare'), '11111111-1111-1111-1111-111111111111'::uuid,
  'with who added it'
);
select results_eq(
  $$select pg_temp.add('[{"name": "faina", "quantity": 0.5, "unit": "kg"}, {"name": "SARE", "quantity": 1, "unit": "kg"}, {"name": "Ouă", "quantity": 2}]')$$,
  $$values ('Făină raised 200 g')$$, 'a food on the list already is not added again; it is raised when more is needed'
);
select results_eq(
  'select pg_temp.list()', $$values ('Făină 500 g'), ('ouă 3 pc'), ('Sare')$$, 'in the unit it had, and never lowered'
);
select public.tick_shopping_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  (select jsonb_agg(jsonb_build_object('item_id', id, 'checked', true, 'at', now())) from public.shopping_list_item where name = 'Sare'), now());
select is(
  (select count(*)::int from public.add_to_shopping_list('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"name": "Sare"}, {"name": "sare"}]')),
  1, 'a ticked food is bought already, so it is added again, once'
);
select is(
  (select count(*)::int from public.add_to_shopping_list('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "Făină albă", "product_id": "00000000-0000-0000-0000-0000000000b1"}]')),
  0, 'the same product under another name is on the list'
);

select throws_ok($$select pg_temp.add('[{"name": " "}]')$$, '22023', null, 'a food needs a name');
select throws_ok($$select pg_temp.add('{}')$$, '22023', null, 'items must be a list');
select throws_ok(
  $$select pg_temp.add('[{"name": "x", "product_id": "00000000-0000-0000-0000-0000000000b2"}]')$$,
  '23503', null, 'another household''s product is unknown'
);

set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';
select throws_ok($$select pg_temp.add('[{"name": "x"}]')$$, '42501', null, 'another household''s list');
select is_empty('select pg_temp.list()', 'which they can''t see either');

reset role;
set local role anon;
select throws_ok(
  $$select public.add_to_shopping_list('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[]')$$, '42501', null, 'signed-out users'
);
reset role;

select * from finish();
rollback;
