-- Nutrition (#37): estimates belong to one household, the first good one stays, and members can't write a product's values.
begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');
insert into public.product (id, canonical_name) values ('00000000-0000-0000-0000-000000000001', 'Lapte');

create function pg_temp.save(house uuid, name text, kcal numeric, fat numeric default 1, saturated numeric default 0.5, edible numeric default 100)
returns integer language plpgsql as $$
declare n integer;
begin
  insert into public.food_estimate (household_id, food, kcal, protein, carbs, fat, saturated_fat, edible_percent)
  values (house, name, kcal, case when kcal is not null then 10 end, case when kcal is not null then 70 end,
    case when kcal is not null then fat end, case when kcal is not null then saturated end, case when kcal is not null then edible end)
  on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then -- without asking whether there is one already: the policy does
    update public.food_estimate e set kcal = save.kcal, protein = 10, carbs = 70, fat = save.fat, saturated_fat = save.saturated, edible_percent = edible
    where e.household_id = house and e.food = name;
  end if;
  get diagnostics n = row_count;
  return n;
end;
$$;

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select is(pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'faina', 350), 1, 'Ana saves an estimate');
select is(pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'faina', 340), 0, 'A second one changes nothing');
select is(pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ceva', null), 1, 'An answer that couldn''t be true is remembered');
select is(pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ceva', 350), 1, 'And gives way to a good one');
select results_eq('select food, kcal from public.food_estimate order by food', $$values ('ceva', 350.00), ('faina', 350.00)$$, 'That is what is there');
update public.food_estimate set kcal = 1;
select is((select max(kcal) from public.food_estimate), 350.00, 'A good one can''t be changed');
select throws_ok('delete from public.food_estimate', '42501', null, 'Nor deleted');
select throws_ok($$select pg_temp.save('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'faina', 100)$$, '42501', null, 'Ana can''t save one for household B');
select throws_ok($$update public.product set nutrition = '{"kcal": 1}'$$, '42501', null, 'Nor change what a product says');

-- What can't be true isn't stored, whatever the program thinks.
select throws_ok($$select pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 903)$$, '23514', null, 'More calories than fat has');
select throws_ok($$select pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 350, 1, 2)$$, '23514', null, 'More saturated fat than fat');
select throws_ok($$select pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 350, 30)$$, '23514', null, 'More than 100 g in 100 g');
select throws_ok($$select pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 350, 1, -1)$$, '23514', null, 'Less than nothing');
select throws_ok($$select pg_temp.save('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 350, 1, 0.5, 0)$$, '23514', null, 'Nothing of it is eaten');
select throws_ok($$insert into public.food_estimate (household_id, food, kcal) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 350)$$, '23514', null, 'Only a part of the values');
select throws_ok($$insert into public.food_estimate (household_id, food, piece_grams) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x', 0)$$, '23514', null, 'A piece without weight');
select throws_ok($$insert into public.food_estimate (household_id, food) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '')$$, '23514', null, 'No name');

set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is_empty('select 1 from public.food_estimate', 'Bogdan sees none of them');
select is(pg_temp.save('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'faina', 340), 1, 'And has his own for the same food');
select results_eq('select kcal from public.food_estimate', 'values (340.00)', 'With his own numbers');

set local role anon;
set local merinde.user_id to '';
select throws_ok('select 1 from public.food_estimate', '42501', null, 'Anon can''t read any');
select throws_ok($$insert into public.food_estimate (household_id, food) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'x')$$, '42501', null, 'Nor save any');

reset role;
delete from public.household where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
select results_eq('select household_id from public.food_estimate', $$values ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'::uuid)$$, 'They go with the household');

select * from finish();
rollback;
