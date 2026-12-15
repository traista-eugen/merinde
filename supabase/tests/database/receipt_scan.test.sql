-- Saving a reviewed receipt (#16): pantry, spending, shared aliases and anonymous prices in one step.
begin;
create extension if not exists pgtap with schema extensions;
select plan(55);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'eve@example.test'),
  ('55555555-5555-5555-5555-555555555555', 'judge@example.test');
insert into public.household (id, name, is_demo) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Real', false),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'Demo', true);
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '55555555-5555-5555-5555-555555555555', 'owner');
insert into public.product (id, canonical_name, default_unit) values
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'garlic', 'g'),
  ('cccccccc-cccc-cccc-cccc-000000000002', 'milk', 'l'),
  ('cccccccc-cccc-cccc-cccc-000000000003', 'butter', 'g');
-- Household-private products (quick-add): one in the real household, one in the demo's.
insert into public.product (id, canonical_name, default_unit, household_id) values
  ('cccccccc-cccc-cccc-cccc-000000000004', 'my cheese', 'g', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
  ('cccccccc-cccc-cccc-cccc-000000000005', 'red onion', 'g', 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee');
-- Milk is the best-known product: two aliases.
insert into public.product_alias (chain, raw_text, product_id) values
  ('kaufland', 'lapte uht', 'cccccccc-cccc-cccc-cccc-000000000002'),
  ('mega image', 'lapte 1l', 'cccccccc-cccc-cccc-cccc-000000000002'),
  ('kaufland', 'privat', 'cccccccc-cccc-cccc-cccc-000000000005');

---------------------------------------------------------------------------------------------------
-- The app reaches these only through the edge functions.
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-03", "shop": {"chain": "Lidl"}, "lines": []}')$$,
  '42501', null, 'A member can''t call save_receipt directly'
);
select throws_ok($$select * from public.receipt_candidates()$$, '42501', null, 'A member can''t list candidates');
select throws_ok(
  $$select * from public.match_receipt_aliases('Kaufland', array['lapte uht'])$$,
  '42501', null, 'A member can''t look aliases up through the function'
);

---------------------------------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role": "service_role"}';

select results_eq(
  $$select canonical_name::text from public.receipt_candidates(1)$$,
  $$values ('milk')$$,
  'Candidates: the product with the most aliases first, up to the limit'
);
select is((select count(*)::int from public.receipt_candidates()), 3, 'Candidates: all shared products when there are few, never a household''s private ones');
select results_eq(
  $$select raw_text::text, canonical_name::text from public.match_receipt_aliases(' KAUFLAND ', array['lapte uht', 'lapte 1l', 'privat', 'nope'])$$,
  $$values ('lapte uht', 'milk')$$,
  'Aliases are looked up for that chain, without regard to case, only for the keys asked for, never to a private product'
);

select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222',
      '{"purchased_on": "2026-11-03", "shop": {"chain": "Lidl"}, "lines": []}')$$,
  '42501', null, 'Someone outside the household can''t save a receipt into it'
);
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-03", "shop": {"branch": "Cluj"}, "lines": []}')$$,
  '22023', null, 'A receipt needs a shop'
);

-- A first receipt: garlic matched and corrected, a new product by weight, and a carrier bag.
select is(
  public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', $$
    {
      "id": "bbbbbbbb-0000-0000-0000-000000000001",
      "purchased_on": "2026-11-03", "total": 17.58, "currency": "RON",
      "shop": {"chain": "Lidl", "branch": "Cluj", "country": "RO"},
      "lines": [
        {"raw_text": "GARL 250G 2 x 5,49 10,98 B", "quantity": 2, "unit": "pc", "unit_price": 5.49, "discount": 0,
         "is_food": true, "product_id": "cccccccc-cccc-cccc-cccc-cccccccccccc", "alias_key": "garl 250g",
         "stock": {"quantity": 500, "unit": "g"},
         "price": {"price_paid": 5.49, "regular_price": null, "unit_price": 21.96, "price_unit": "kg"}},
        {"raw_text": "CEAPA ROSIE 0,350 KG 6,60", "quantity": 0.35, "unit": "kg", "unit_price": 8, "discount": 1.2,
         "loyalty_card_needed": true,
         "is_food": true, "new_product_name": "Red onion", "alias_key": null,
         "stock": {"quantity": 0.35, "unit": "kg"},
         "price": {"price_paid": 6.6, "regular_price": 8, "unit_price": 6.6, "price_unit": "kg"}},
        {"raw_text": "SAC BIO", "quantity": 1, "unit": "pc", "unit_price": 0.5, "discount": 0,
         "is_food": false, "stock": null, "price": null}
      ]
    }
  $$),
  '{"receipt_id": "bbbbbbbb-0000-0000-0000-000000000001", "pantry_items": 2, "aliases": 1, "prices": 1}'::jsonb,
  'A receipt saves its pantry items, one alias and the one price of a shared product'
);

select results_eq(
  $$select chain::text, branch::text, country::text, currency::text from public.shop$$,
  $$values ('Lidl', 'Cluj', 'RO', 'RON')$$,
  'The shop is created'
);
select results_eq(
  $$select household_id::text, purchased_on::text, total, currency::text, created_by::text
    from public.receipt where id = 'bbbbbbbb-0000-0000-0000-000000000001'$$,
  $$values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-11-03', 17.58, 'RON', '11111111-1111-1111-1111-111111111111')$$,
  'The receipt belongs to the household and records who saved it'
);
select results_eq(
  $$select line_no::int, product_id is not null, quantity, unit::text, unit_price, discount, loyalty_card_discount
    from public.receipt_line order by line_no$$,
  $$values (1, true, 2.000, 'pc', 5.49, 0.00, false),
           (2, true, 0.350, 'kg', 8.00, 1.20, true),
           (3, false, 1.000, 'pc', 0.50, 0.00, false)$$,
  'Every line is kept for spending; the bag has no product'
);
select results_eq(
  $$select canonical_name::text, default_unit::text, household_id::text from public.product where canonical_name = 'Red onion'$$,
  $$values ('Red onion', 'kg', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')$$,
  'A new product is private to the household, not added to the shared catalogue'
);
select results_eq(
  $$select p.canonical_name::text, i.quantity, i.unit::text, i.expires_on is null
    from public.pantry_item i join public.product p on p.id = i.product_id
    where i.household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' order by 1$$,
  $$values ('garlic', 500.000, 'g', true), ('Red onion', 0.350, 'kg', true)$$,
  'Food goes to the pantry in the amount bought'
);
select results_eq(
  $$select reason::text, change, user_id::text from public.pantry_event order by change desc$$,
  $$values ('bought', 500.000, '11111111-1111-1111-1111-111111111111'),
           ('bought', 0.350, '11111111-1111-1111-1111-111111111111')$$,
  'Each pantry item has a bought event by the member'
);
select results_eq(
  $$select chain::text, raw_text::text, product_id::text from public.product_alias where raw_text = 'garl 250g'$$,
  $$values ('lidl', 'garl 250g', 'cccccccc-cccc-cccc-cccc-cccccccccccc')$$,
  'The fix became an alias at that chain, stored in lower case'
);
select is(
  (select count(*)::int from public.product_alias where chain = 'lidl'), 1,
  'Only a fixed line becomes an alias'
);
select results_eq(
  $$select o.price_paid, o.regular_price, o.loyalty_card_needed, o.unit_price, o.price_unit::text, o.currency::text,
           o.observed_on::text
    from public.price_observation o join public.product p on p.id = o.product_id order by p.canonical_name$$,
  $$values (5.49, null::numeric, false, 21.9600, 'kg', 'RON', '2026-11-03')$$,
  'A shared product''s line becomes an anonymous price observation; the household''s new product is not pooled'
);
select isnt(
  (select prices_recorded_at from public.receipt where id = 'bbbbbbbb-0000-0000-0000-000000000001'), null,
  'The receipt is marked as having fed the price pool'
);

-- A retry of the same save.
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"id": "bbbbbbbb-0000-0000-0000-000000000001", "purchased_on": "2026-11-03", "currency": "RON",
        "shop": {"chain": "Lidl", "branch": "Cluj"},
        "lines": [{"raw_text": "GARL 250G", "is_food": true, "product_id": "cccccccc-cccc-cccc-cccc-cccccccccccc",
                   "stock": {"quantity": 250, "unit": "g"}}]}')$$,
  '23505', null, 'Saving the same receipt id twice is refused'
);
select is((select count(*)::int from public.pantry_item), 2, 'The retry added nothing to the pantry');

-- A second receipt, with the chain in other capitals: the same shop, the same product, and a newer fix.
select is(
  public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', $$
    {
      "purchased_on": "2026-11-10", "total": 9, "currency": "RON",
      "shop": {"chain": "LIDL", "branch": "cluj"},
      "lines": [
        {"raw_text": "CEAPA ROSIE", "quantity": 1, "unit": "kg", "unit_price": 9, "discount": 0,
         "is_food": true, "new_product_name": "red ONION", "alias_key": "ceapa rosie",
         "stock": {"quantity": 1, "unit": "kg"},
         "price": {"price_paid": 9, "regular_price": null, "unit_price": 9, "price_unit": "kg"}},
        {"raw_text": "GARL 250G", "quantity": 1, "unit": "pc", "unit_price": 5, "discount": 0,
         "is_food": true, "product_id": "cccccccc-cccc-cccc-cccc-000000000003", "alias_key": "garl 250g",
         "stock": {"quantity": 250, "unit": "g"}, "price": null}
      ]
    }
  $$) - 'receipt_id',
  '{"pantry_items": 2, "aliases": 1, "prices": 0}'::jsonb,
  'A second receipt: no alias or price for the private product'
);
select is((select count(*)::int from public.shop), 1, 'The shop is found again, whatever the case');
select is(
  (select count(*)::int from public.product
   where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and lower(canonical_name) = 'red onion'), 1,
  'The household''s own product with the same name is reused, not added again (not another household''s)'
);
select results_eq(
  $$select product_id::text from public.product_alias where chain = 'lidl' and raw_text = 'garl 250g'$$,
  $$values ('cccccccc-cccc-cccc-cccc-000000000003')$$,
  'A newer fix replaces the older alias'
);
select is((select count(*)::int from public.product_alias where chain = 'lidl'), 1, 'Aliases stay one per chain and text');

-- What can't be saved.
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-10", "currency": "EUR", "shop": {"chain": "Lidl", "branch": "Cluj"}, "lines": []}')$$,
  '22023', null, 'A receipt in another currency than its shop is refused'
);
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-10", "currency": "RON", "shop": {"chain": "Lidl"},
        "lines": [{"raw_text": "X", "is_food": true, "product_id": "99999999-9999-9999-9999-999999999999",
                   "stock": {"quantity": 1, "unit": "pc"}}]}')$$,
  '23503', null, 'A product that doesn''t exist is refused'
);
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-10", "currency": "RON", "shop": {"chain": "Lidl"},
        "photo_path": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/r.jpg", "lines": []}')$$,
  '23514', null, 'A photo outside the household''s folder is refused'
);
select is((select count(*)::int from public.receipt), 2, 'The refused receipts left nothing behind');

-- Private products: a household's own can be stocked, but never shared; another household's can't be used.
select throws_ok(
  $$select public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111',
      '{"purchased_on": "2026-11-13", "currency": "RON", "shop": {"chain": "Lidl", "branch": "Cluj"},
        "lines": [{"raw_text": "SECRET", "is_food": true, "product_id": "cccccccc-cccc-cccc-cccc-000000000005",
                   "stock": {"quantity": 1, "unit": "pc"}}]}')$$,
  '23503', null, 'Another household''s private product can''t be used'
);
select is(
  public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', $$
    {
      "purchased_on": "2026-11-13", "currency": "RON", "shop": {"chain": "Lidl", "branch": "Cluj"},
      "lines": [{"raw_text": "BRANZA CASEI", "quantity": 1, "unit": "pc", "unit_price": 8, "is_food": true,
                 "product_id": "cccccccc-cccc-cccc-cccc-000000000004", "alias_key": "branza casei",
                 "stock": {"quantity": 300, "unit": "g"},
                 "price": {"price_paid": 8, "regular_price": null, "unit_price": 26.6667, "price_unit": "kg"}}]
    }
  $$) - 'receipt_id',
  '{"pantry_items": 1, "aliases": 0, "prices": 0}'::jsonb,
  'A household''s own private product is stocked, but gets no shared alias and no pooled price'
);

-- A typed name that matches a shared product reuses it, so that line still feeds aliases and prices.
select is(
  public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', $$
    {
      "purchased_on": "2026-11-13", "currency": "RON", "shop": {"chain": "Lidl", "branch": "Cluj"},
      "lines": [{"raw_text": "USTUROI", "quantity": 1, "unit": "pc", "unit_price": 3, "is_food": true,
                 "new_product_name": "GARLIC", "stock": {"quantity": 100, "unit": "g"},
                 "price": {"price_paid": 3, "regular_price": null, "unit_price": 30, "price_unit": "kg"}}]
    }
  $$) - 'receipt_id',
  '{"pantry_items": 1, "aliases": 0, "prices": 1}'::jsonb,
  'A typed name that matches a shared product reuses it and is pooled'
);
select is((select count(*)::int from public.product where lower(canonical_name) = 'garlic'), 1, 'No second garlic');

-- A demo household saves receipts, but they never feed the pool.
select is(
  public.save_receipt('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '55555555-5555-5555-5555-555555555555', $$
    {
      "purchased_on": "2026-11-11", "currency": "RON", "shop": {"chain": "Lidl", "branch": "Cluj"},
      "lines": [{"raw_text": "GARL 250G", "quantity": 1, "unit": "pc", "unit_price": 5, "is_food": true,
                 "product_id": "cccccccc-cccc-cccc-cccc-cccccccccccc", "alias_key": "demo garl",
                 "stock": {"quantity": 250, "unit": "g"},
                 "price": {"price_paid": 5, "regular_price": null, "unit_price": 20, "price_unit": "kg"}}]
    }
  $$) - 'receipt_id',
  '{"pantry_items": 1, "aliases": 0, "prices": 0}'::jsonb,
  'A demo household gets its pantry but adds no prices or aliases'
);
select is(
  (select count(*)::int from public.product_alias where raw_text = 'demo garl'), 0,
  'A demo household''s fix does not become a shared alias'
);
select is((select count(*)::int from public.price_observation), 2, 'Still only the real households'' prices of shared products');

-- Pooled prices keep no link to the household.
select is(
  (select count(*)::int from public.price_observation o
   where to_jsonb(o) ? 'household_id' or to_jsonb(o) ? 'receipt_id'), 0,
  'Prices carry no household or receipt'
);

-- Two branches of one chain, spelled differently on their receipts, share one alias; the newest fix wins.
select is(
  public.save_receipt('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', $$
    {
      "purchased_on": "2026-11-12", "currency": "RON", "shop": {"chain": "LIDL", "branch": "Brasov"},
      "lines": [{"raw_text": "GARL 250G", "quantity": 1, "unit": "pc", "unit_price": 5, "is_food": true,
                 "product_id": "cccccccc-cccc-cccc-cccc-000000000002", "alias_key": "garl 250g",
                 "stock": {"quantity": 250, "unit": "g"}, "price": null}]
    }
  $$) - 'receipt_id',
  '{"pantry_items": 1, "aliases": 1, "prices": 0}'::jsonb,
  'A receipt from another branch, with the chain spelled in capitals'
);
select results_eq(
  $$select chain::text, product_id::text from public.product_alias where raw_text = 'garl 250g'$$,
  $$values ('lidl', 'cccccccc-cccc-cccc-cccc-000000000002')$$,
  'Both spellings of the chain share one alias, and the newest fix replaced the older one'
);
select results_eq(
  $$select product_id::text from public.match_receipt_aliases(' LiDL ', array['garl 250g'])$$,
  $$values ('cccccccc-cccc-cccc-cccc-000000000002')$$,
  'Lookup finds it whatever the case of the chain'
);

-- Rows added by one save can't be grouped back into a basket: they carry the day, not the moment.
select is(
  (select count(*)::int from (
     select created_at from public.product where canonical_name = 'Red onion'
     union all select created_at from public.shop where chain in ('Lidl', 'LIDL')
     union all select created_at from public.product_alias where chain = 'lidl'
   ) c where c.created_at <> date_trunc('day', now())), 0,
  'New products, shops and aliases are stamped with the day, not the transaction''s moment'
);

set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select is(
  (select count(*)::int from public.product), 5,
  'A member reads the shared catalogue and their own private products, not another household''s'
);
select is((select count(household_id)::int from public.product), 2, 'A member can read household_id');
select lives_ok('select * from public.product', 'A member can select * from products');
select lives_ok('select * from public.shop', 'A member can select * from shops');
select lives_ok('select * from public.product_alias', 'A member can select * from aliases');
select is((select count(*)::int from public.shop), 2, 'A member still reads shops');
select is((select count(*)::int from public.product_alias), 4, 'A member still reads aliases');
select throws_ok('select xmin from public.product', '42501', null, 'A member can''t read xmin of products');
select throws_ok('select xmin from public.shop', '42501', null, 'A member can''t read xmin of shops');
select throws_ok('select xmin from public.product_alias', '42501', null, 'A member can''t read xmin of aliases');
select throws_ok('select ctid from public.product', '42501', null, 'A member can''t read ctid of products');
select throws_ok('select id from public.product order by ctid', '42501', null, 'A member can''t sort products by ctid');
select throws_ok('select ctid from public.product_alias', '42501', null, 'A member can''t read ctid of aliases');

select * from finish();
rollback;
