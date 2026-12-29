-- The shopping list's categories and tick_shopping_items() (issues #13, #29 and #36).
begin;
create extension if not exists pgtap with schema extensions;
select plan(57);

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
select is(private.food_category(n), c, n || ' is ' || c)
from (values ('Piept de pui condimentat', 'meat_fresh'), ('Condimente pentru pui', 'spices')) as t(n, c);
-- How long it keeps isn't about the aisle (review of #100).
select is(private.food_shelf_life(n), d, n || ' keeps ' || coalesce(d::text, 'nobody knows how many') || ' days')
from (values
  ('Piept de pui condimentat', 3), ('Pui cu orez', 3), ('Iaurt cu cereale', 7), ('Iaurt cu ciocolată', 7), ('Salată cu ton', 7),
  ('Paste cu pui', 3), ('Pui în sos de roșii', 3), ('Chicken with rice', 3),
  ('Pui congelat', 120), ('Mazăre conservă', 540), ('Ton', 540),
  ('Suc de roșii', 365), ('Condimente pentru pui', 730), ('Unt de arahide', 365), ('Unt', 45), ('Orez', 365),
  ('Detergent cu lămâie', null), ('Xyz', null)
) as t(n, d);
insert into public.product (id, canonical_name, category) values
  ('00000000-0000-0000-0000-0000000000c3', 'Pui cu orez', null),
  ('00000000-0000-0000-0000-0000000000c4', 'Lapte cu cereale', 'dry_goods');
select results_eq(
  $$select private.estimate_expiry(id, date '2026-12-01') from public.product where id in
    ('00000000-0000-0000-0000-0000000000c3', '00000000-0000-0000-0000-0000000000c4') order by id$$,
  $$values (date '2026-12-04'), (date '2027-12-01')$$, 'a product keeps as long as its name says, unless someone gave it a category'
);
update public.product set category = 'frozen' where id = '00000000-0000-0000-0000-0000000000c3';
select is(private.estimate_expiry('00000000-0000-0000-0000-0000000000c3', '2026-12-01'), date '2027-03-31', 'also later');
delete from public.product where canonical_name like '%cu%';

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

-- What was said about an item counts, not its words (review of #103).
insert into public.shopping_list_item (id, household_id, name, is_food) values
  ('aaaaaaaa-0000-0000-0000-000000000003', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Lapte de corp', false),
  ('aaaaaaaa-0000-0000-0000-000000000004', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Burete de zahăr', true),
  ('aaaaaaaa-0000-0000-0000-000000000005', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Mere', true);
select results_eq(
  $$select name, category from public.shopping_list_item where is_food is not null order by id$$,
  $$values ('Lapte de corp', 'non_food'), ('Burete de zahăr', null), ('Mere', 'fruit_fresh')$$, 'what isn''t food goes to that aisle'
);
update public.shopping_list_item set is_food = null where name = 'Lapte de corp';
select is((select category from public.shopping_list_item where name = 'Lapte de corp'), 'dairy_fresh', 'without it, the words decide');

-- Ticks. `made` and `sent` are minutes from now by a clock that is `wrong` minutes off.
create function pg_temp.tick(as_user text, checked boolean, made int, wrong int default 0, item text default 'aaaaaaaa-0000-0000-0000-000000000001')
returns integer language plpgsql as $$
begin
  perform set_config('merinde.user_id', as_user::text, true);
  return (select count(*) filter (where result = 'saved') from public.tick_shopping_items(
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
  $$select * from public.tick_shopping_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[]', null)$$, '22023', null, 'the phone''s clock is needed'
);
select results_eq(
  $$select n, result from public.tick_shopping_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[
    {"item_id": "aaaaaaaa-0000-0000-0000-000000000003", "checked": true},
    {"item_id": "aaaaaaaa-0000-0000-0000-000000000003", "checked": true, "at": "2026-01-01T00:00:00Z"},
    {"checked": true, "at": "2026-01-01T00:00:00Z"},
    {"item_id": "aaaaaaaa-0000-0000-0000-0000000000ff", "checked": true, "at": "2026-01-01T00:00:00Z"},
    {"item_id": "aaaaaaaa-0000-0000-0000-000000000001", "checked": true, "at": "2026-01-01T00:00:00Z"}
  ]', '2026-01-01T00:20:00Z') order by n$$,
  $$values (1, 'refused'), (2, 'saved'), (3, 'refused'), (4, 'gone'), (5, 'outdated')$$,
  'a tick without a time or an item is refused, not taken as made now, and the others count'
);

select * from finish();
rollback;
