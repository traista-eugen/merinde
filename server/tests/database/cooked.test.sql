-- The "cooked" action of change_pantry(), and its Undo (issue #10).
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'mihai@example.test');
insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '33333333-3333-3333-3333-333333333333', 'member');
insert into public.product (id, canonical_name, default_unit) values
  ('00000000-0000-0000-0000-0000000000b1', 'Spanac', 'g'),
  ('00000000-0000-0000-0000-0000000000b2', 'Lapte', 'l'),
  ('00000000-0000-0000-0000-0000000000b3', 'Sare', 'g'),
  ('00000000-0000-0000-0000-0000000000b4', 'Usturoi', 'pc');
insert into public.pantry_item (id, household_id, product_id, quantity, unit, level) values
  ('c0000000-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b1', 500, 'g', null),
  ('c0000000-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b2', 1, 'l', null),
  ('c0000000-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b3', null, null, 'have'),
  ('c0000000-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000b4', 2, 'pc', null);

create function pg_temp.stock() returns setof text language sql as $$
  select concat_ws(' ', p.canonical_name, trim_scale(i.quantity), i.unit, i.level)
  from public.pantry_item i join public.product p on p.id = i.product_id order by 1
$$;
create function pg_temp.cook(batch text, changes text) returns integer language sql as $$
  select count(*)::int from public.change_pantry(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', ('ba000000-0000-0000-0000-00000000000' || batch)::uuid, changes::jsonb)
$$;

set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select is(
  pg_temp.cook('1', '[
    {"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000001", "quantity": 400, "unit": "g"},
    {"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000002", "quantity": 250, "unit": "ml"},
    {"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000003", "quantity": 5, "unit": "g"},
    {"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000004", "quantity": 10, "unit": "g"},
    {"action": "cooked", "item_id": "c0000000-0000-0000-0000-0000000000ff", "quantity": 1, "unit": "pc"}]'),
  2, 'cooks what it can: not from staples, other kinds of units or deleted food'
);
select results_eq(
  'select pg_temp.stock()', $$values ('Lapte 0.75 l'), ('Sare have'), ('Spanac 100 g'), ('Usturoi 2 pc')$$, 'and leaves the rest alone'
);
select results_eq(
  $$select e.reason, trim_scale(e.change) from public.pantry_event e where e.batch_id = 'ba000000-0000-0000-0000-000000000001' order by 2$$,
  $$values ('cooked', -400::numeric), ('cooked', -0.25)$$, 'as cooked, for each food'
);

-- Mihai opened the same recipe before Ana cooked, when there were 500 g.
set local request.jwt.claims to '{"sub": "33333333-3333-3333-3333-333333333333", "role": "authenticated"}';
select is(
  pg_temp.cook('2', '[{"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000001", "quantity": 400, "unit": "g"}]'),
  1, 'someone else cooks from what is left'
);
select results_eq(
  $$select quantity::int from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'$$, 'values (0)', 'which ends at nothing, not below'
);
select is(
  (select trim_scale(change) from public.pantry_event where batch_id = 'ba000000-0000-0000-0000-000000000002'), -100::numeric,
  'and only what was there counts as used'
);
select is(
  pg_temp.cook('3', '[{"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000001", "quantity": 400, "unit": "g"}]'),
  0, 'a third time there is nothing to subtract'
);

select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000001'), 2, 'undo of the first one');
select results_eq(
  'select pg_temp.stock()', $$values ('Lapte 1 l'), ('Sare have'), ('Spanac 400 g'), ('Usturoi 2 pc')$$,
  'gives back what it took, and keeps what the other one used'
);
select is(public.undo_pantry_changes('ba000000-0000-0000-0000-000000000002'), 1, 'undo of the second one');
select results_eq(
  $$select quantity::int from public.pantry_item where id = 'c0000000-0000-0000-0000-000000000001'$$, 'values (500)', 'brings back the rest'
);
select throws_ok(
  $$select pg_temp.cook('4', '[{"action": "cooked", "item_id": "c0000000-0000-0000-0000-000000000001"}]')$$, '22023', null,
  'cooking needs a quantity'
);
reset role;

select * from finish();
rollback;
