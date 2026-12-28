-- The shopping list's categories and tick_shopping_items() (issues #13, #29 and #36).
begin;
create extension if not exists pgtap with schema extensions;
select plan(32);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'ioana@example.test'),
  ('33333333-3333-3333-3333-333333333333', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'member'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '33333333-3333-3333-3333-333333333333', 'owner');

-- Categories
select is(private.food_category(n), c, n || ' is ' || coalesce(c, 'nothing known'))
from (values
  ('Roșii cherry', 'vegetables_fresh'), ('Cartofi noi', 'vegetables_root'), ('mere', 'fruit_fresh'),
  ('Lapte 3,5%', 'dairy_fresh'), ('Lapte de cocos', 'canned'), ('Unt de arahide', 'oils_condiments'),
  ('Piept de pui', 'meat_fresh'), ('Ouă', 'eggs'), ('Pâine integrală', 'bread'), ('Suc de roșii', 'drinks'),
  ('Olive oil', 'oils_condiments'), ('Telemea', 'cheese_soft'), ('Puiet', null), ('Detergent de rufe', 'non_food'),
  ('Spring onions', 'vegetables_fresh'), ('Xyz', null)
) as t(n, c);
select is(
  (select count(*)::int from (select distinct category from private.food_keyword) k
   where category <> 'non_food' and not exists (select 1 from public.category_shelf_life s where s.category = k.category)),
  0, 'every kind of food has a shelf life'
);
insert into public.product (id, canonical_name, category, default_unit) values
  ('00000000-0000-0000-0000-0000000000c1', 'Lapte bătut', null, 'l'),
  ('00000000-0000-0000-0000-0000000000c2', 'Lapte praf', 'dry_goods', 'g');
select results_eq(
  $$select category from public.product where canonical_name like 'Lapte%' order by canonical_name$$,
  $$values ('dairy_fresh'), ('dry_goods')$$, 'a product gets a category from its name, unless it has one'
);

insert into public.shopping_list_item (id, household_id, name, product_id) values
  ('aaaaaaaa-0000-0000-0000-000000000001', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Lapte', null),
  ('aaaaaaaa-0000-0000-0000-000000000002', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Lapte', '00000000-0000-0000-0000-0000000000c2'),
  ('bbbbbbbb-0000-0000-0000-000000000001', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Pâine', null);
select results_eq(
  $$select category from public.shopping_list_item where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' order by id$$,
  $$values ('dairy_fresh'), ('dry_goods')$$, 'a list item has its product''s category, else one from its name'
);

-- Ticks. `made` and `sent` are minutes from now by a clock that is `wrong` minutes off.
create function pg_temp.tick(as_user text, checked boolean, made int, wrong int default 0, item text default 'aaaaaaaa-0000-0000-0000-000000000001')
returns integer language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', as_user, 'role', 'authenticated')::text, true);
  return (select count(*) from public.tick_shopping_items(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    jsonb_build_array(jsonb_build_object('item_id', item, 'checked', checked, 'at', now() + make_interval(mins => made + wrong))),
    now() + make_interval(mins => wrong)));
end;
$$;
create function pg_temp.state() returns text language sql as $$
  select concat_ws(' ', checked, case checked_by when '11111111-1111-1111-1111-111111111111' then 'Ana' when '22222222-2222-2222-2222-222222222222' then 'Ioana' end,
    round(extract(epoch from now() - checked_at) / 60))
  from public.shopping_list_item where id = 'aaaaaaaa-0000-0000-0000-000000000001'
$$;
set local role authenticated;

select is(pg_temp.tick('11111111-1111-1111-1111-111111111111', true, -60), 1, 'a tick is taken');
select is(pg_temp.state(), 't Ana 60', 'with who and when it was made, not when it arrived');
select pg_temp.tick('11111111-1111-1111-1111-111111111111', true, -60);
select pg_temp.tick('22222222-2222-2222-2222-222222222222', true, -50);
select is(pg_temp.state(), 't Ana 60', 'the same tick again, or someone else''s, changes nothing');
select is(pg_temp.tick('22222222-2222-2222-2222-222222222222', false, -55), 0, 'an untick made before the last tick is too late');
select is(pg_temp.tick('22222222-2222-2222-2222-222222222222', false, -40), 1, 'a later one counts');
select is(pg_temp.state(), 'f', 'and clears who and when');
-- Ana's phone was offline, and its clock is a day ahead: her tick from 45 minutes ago is older.
select is(pg_temp.tick('11111111-1111-1111-1111-111111111111', true, -45, 24 * 60), 0, 'a clock that runs ahead can''t win with an older tick');
select is(pg_temp.tick('11111111-1111-1111-1111-111111111111', true, -30, -24 * 60), 1, 'a clock that runs behind can''t lose with a newer one');
select is(pg_temp.state(), 't Ana 30', 'and the time is right');
select is(pg_temp.tick('22222222-2222-2222-2222-222222222222', false, 90), 1, 'a tap can''t be in the future');
select is(pg_temp.tick('11111111-1111-1111-1111-111111111111', true, 0, 0, 'bbbbbbbb-0000-0000-0000-000000000001'), 0, 'another household''s item, or one that is gone, is left out');
select throws_ok(
  $$select * from public.tick_shopping_items('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '[]', now())$$, '42501', null, 'only for members'
);
select throws_ok(
  $$select * from public.tick_shopping_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"checked": true}]', now())$$, '22023', null,
  'a tick needs its item and time'
);

select * from finish();
rollback;
