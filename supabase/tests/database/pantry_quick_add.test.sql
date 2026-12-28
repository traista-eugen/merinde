-- Quick-add pantry (issue #8): matching names to the catalogue, and saving reviewed items.
begin;
create extension if not exists pgtap with schema extensions;
select plan(60);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');

insert into public.product (id, canonical_name, default_unit) values
  ('00000000-0000-0000-0000-0000000000a1', 'Cartofi', 'kg'),
  ('00000000-0000-0000-0000-0000000000a2', 'Lapte', 'l'),
  ('00000000-0000-0000-0000-0000000000a3', 'Orez', 'g'),
  ('00000000-0000-0000-0000-0000000000a4', 'Ouă', 'pc'),
  ('00000000-0000-0000-0000-0000000000a5', 'Pâine', 'pc');

-- Normalising
select is(private.normalise_name('  Ouă  ȘI-Țuică! '), 'oua si tuica', 'normalise: lower case, no diacritics, single spaces');
select is(private.normalise_name('Ţară'), 'tara', 'normalise: the cedilla spelling of ț works too');
select is(private.normalise_name('---'), '', 'normalise: nothing left of pure punctuation');
select is(private.normalise_name('Мляко, Dobrogea! 200g'), 'мляко dobrogea 200g', 'normalise: Cyrillic letters are kept');
select is(private.normalise_name('Σοκολάτα-ΟΥΑ'), 'σοκολατα ουα', 'normalise: Greek letters are kept');
select is(private.normalise_name('🍞'), '', 'normalise: an emoji is nothing');

-- Matching, as a signed-in member
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';

select results_eq(
  $$select ordinal, canonical_name, score from public.match_products(array['cartofi', 'LAPTE', 'oua', 'paine'])
    order by ordinal$$,
  $$values (1, 'Cartofi', 1::real), (2, 'Lapte', 1::real), (3, 'Ouă', 1::real), (4, 'Pâine', 1::real)$$,
  'match: exact names match whatever the case or diacritics'
);
select results_eq(
  $$select ordinal, canonical_name from public.match_products(array['cartof', 'orezz'])
    order by ordinal$$,
  $$values (1, 'Cartofi'), (2, 'Orez')$$,
  'match: near misses (a missing or extra letter) still match'
);
select is_empty(
  $$select * from public.match_products(array['dragon fruit', 'zzz', ''])$$,
  'match: unrelated or empty names get no row'
);
select results_eq(
  $$select ordinal from public.match_products(array['dragon fruit', 'orez', 'zzz', 'lapte']) order by ordinal$$,
  $$values (2), (4)$$,
  'match: ordinal is the place in the input, so unmatched names leave gaps'
);
select is(
  (select product_id from public.match_products(array['orez'])),
  '00000000-0000-0000-0000-0000000000a3'::uuid,
  'match: returns the product id'
);
select is(
  (select default_unit::text from public.match_products(array['lapte'])), 'l',
  'match: returns the default unit'
);
select is_empty($$select * from public.match_products(null)$$, 'match: no names, no rows');

-- Saving
select is(
  (select count(*) from public.add_pantry_items(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[
      {"name": "ouă", "quantity": 6, "unit": "pc", "expires_on": "2026-12-10", "expiry_estimated": true},
      {"name": "Spanac", "quantity": 300, "unit": "g", "expires_on": "2026-12-20", "expiry_estimated": true},
      {"name": "lapte", "level": "low"},
      {"name": "sare"},
      {"name": "orez", "product_id": "00000000-0000-0000-0000-0000000000a3", "quantity": 500, "unit": "g"}
    ]'::jsonb)),
  5::bigint,
  'save: adds every item'
);
select is(
  (select count(*) from public.product where private.normalise_name(canonical_name) in ('oua', 'lapte', 'orez')),
  3::bigint,
  'save: names that match an existing product reuse it, whatever the case or diacritics'
);
select is(
  (select count(*) from public.product where canonical_name in ('Spanac', 'sare')), 2::bigint,
  'save: a name the catalogue lacks becomes a new product'
);
select is(
  (select default_unit::text from public.product where canonical_name = 'Spanac'), 'g',
  'save: the new product takes the item''s unit as its default'
);
select is(
  (select count(*) from public.product
   where canonical_name in ('Spanac', 'sare') and household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
  2::bigint,
  'save: new products are private to the household that typed them'
);
select is(
  (select count(*) from public.product where household_id is null and canonical_name in ('Spanac', 'sare')),
  0::bigint,
  'save: nothing a member types goes into the shared catalogue'
);
select throws_ok(
  $$insert into public.product (canonical_name) values ('Direct')$$,
  '42501', null, 'members still can''t insert products themselves'
);
select results_eq(
  $$select p.canonical_name, i.quantity, i.unit::text, i.level, i.expires_on, i.expiry_estimated
    from public.pantry_item i join public.product p on p.id = i.product_id
    where i.household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    order by p.canonical_name$$,
  $$values
    ('Lapte', null::numeric, null::text, 'low', current_date + 7, true),
    ('Orez', 500::numeric, 'g', null, current_date + 365, true),
    ('Ouă', 6::numeric, 'pc', null, date '2026-12-10', true),
    ('sare', null, null, 'have', current_date + 730, true),
    ('Spanac', 300, 'g', null, date '2026-12-20', true)$$,
  'save: amounts, levels (default "have") and expiry are stored as given; without a date it is estimated'
);
select is(
  (select count(*) from public.pantry_event
   where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and reason = 'bought'
     and user_id = '11111111-1111-1111-1111-111111111111' and pantry_item_id is not null),
  5::bigint,
  'save: each item has a bought event stamped with the member'
);
select results_eq(
  $$select change, unit::text, level from public.pantry_event e
    join public.product p on p.id = e.product_id where p.canonical_name = 'Ouă'$$,
  $$values (6::numeric, 'pc', null::text)$$,
  'save: the event records the amount added'
);
select results_eq(
  $$select quantity, unit::text, level, expiry_estimated from public.add_pantry_items(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '[{"name": "Borhot", "quantity": 0, "unit": "g", "expires_on": null, "expiry_estimated": true}]')$$,
  $$values (null::numeric, null::text, 'have', false)$$,
  'save: a zero amount counts as no amount, and an estimate needs a date'
);
select results_eq(
  $$select quantity, unit::text from public.add_pantry_items(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"name": "Mere", "quantity": 3}]')$$,
  $$values (3::numeric, 'pc')$$,
  'save: a count with no unit is pieces'
);
select results_eq(
  $$select quantity, unit::text, level from public.add_pantry_items(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"name": "Zahar", "unit": "kg"}]')$$,
  $$values (null::numeric, null::text, 'have')$$,
  'save: an item with a unit but no amount is stored by level'
);
select is(
  (select default_unit::text from public.product where canonical_name = 'Zahar'), 'kg',
  'save: and its new product still takes the unit that was sent'
);
select throws_ok(
  format($$select * from public.match_products(%L::text[])$$, (select array_agg('n' || i) from generate_series(1, 61) i)),
  '22023', 'at most 60 names at a time', 'match: at most 60 names'
);
select throws_ok(
  format($$select * from public.match_products(array[%L])$$, repeat('x', 81)),
  '22023', 'names are at most 80 characters', 'match: names are at most 80 characters'
);
select is(
  (select count(*) from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[]')), 0::bigint,
  'save: an empty list adds nothing'
);

-- Saving is all or nothing: a bad item rolls back the ones before it.
select throws_ok(
  $$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '[{"name": "Banane", "quantity": 2}, {"name": "  "}]')$$,
  '22023', 'every item needs a name of 1 to 80 characters', 'save: an item without a name is refused'
);
select is(
  (select count(*) from public.product where canonical_name = 'Banane'), 0::bigint,
  'save: and the items before it are not kept'
);
select throws_ok(
  $$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '[{"name": "x", "product_id": "99999999-9999-9999-9999-999999999999"}]')$$,
  '23503', 'unknown product', 'save: a product id that is not in the catalogue is refused'
);
select throws_ok(
  $$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '[{"name": "x", "quantity": 1, "unit": "cup"}]')$$,
  '23514', null, 'save: an unknown unit is refused'
);
select throws_ok(
  $$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '{"name": "x"}')$$,
  '22023', 'items must be a JSON array', 'save: items must be an array'
);
select throws_ok(
  format($$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', %L)$$,
    (select jsonb_agg(jsonb_build_object('name', 'item ' || n)) from generate_series(1, 61) n)),
  '22023', 'at most 60 items at a time', 'save: at most 60 items'
);

-- Names with no letters or digits (emoji) normalise to '' and must not be mistaken for each other.
select is(
  (select count(distinct product_id) from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "🍞"}, {"name": "🥚"}, {"name": "☺"}]')),
  3::bigint,
  'save: names that normalise to nothing each get their own product'
);
select is(
  (select count(distinct product_id) from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "🍞"}, {"name": "🥚"}]')),
  2::bigint,
  'save: and the same such name again reuses its product'
);
select is(
  (select count(*) from public.product where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
     and canonical_name in ('🍞', '🥚', '☺')),
  3::bigint,
  'save: so only three products exist for them'
);
select is_empty(
  $$select * from public.match_products(array['🍞', '---'])$$,
  'match: names that normalise to nothing match nothing'
);

-- Mixed-script names that share their Latin or digit part are different foods.
select is(
  (select count(distinct product_id) from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "мляко Dobrogea"}, {"name": "хляб Dobrogea"}, {"name": "Сыр 200g"}, {"name": "Масло 200g"}]')),
  4::bigint,
  'save: names that differ only in a non-Latin part get their own products'
);
select is(
  (select count(distinct product_id) from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
    '[{"name": "МЛЯКО DOBROGEA"}, {"name": "сыр 200G"}]')),
  2::bigint,
  'save: and the same name again, in any case, reuses its product'
);
select is(
  (select count(*) from public.product where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
     and canonical_name in ('мляко Dobrogea', 'хляб Dobrogea', 'Сыр 200g', 'Масло 200g')),
  4::bigint,
  'save: so only four products exist for them'
);
select results_eq(
  $$select ordinal, canonical_name from public.match_products(array['хляб Dobrogea', 'масло 200g']) order by ordinal$$,
  $$values (1, 'хляб Dobrogea'), (2, 'Масло 200g')$$,
  'match: each finds its own product, not the one that shares its Latin part'
);

-- Other households
select throws_ok(
  $$select * from public.add_pantry_items('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '[{"name": "Intrus"}]')$$,
  '42501', 'not a member of this household', 'save: not into a household you are not in'
);
select throws_ok(
  $$select * from public.add_pantry_items(null, '[{"name": "Intrus"}]')$$,
  '42501', 'not a member of this household', 'save: not without a household'
);

reset role;
select is((select count(*) from public.product where canonical_name = 'Intrus'), 0::bigint, 'save: the refused call created no product');
select is((select count(*) from public.pantry_item where household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'), 0::bigint, 'save: and added nothing to the other household');

-- A household's private products stay private.
select set_config('tests.ana_spanac',
  (select id::text from public.product where canonical_name = 'Spanac'), true);
reset role;
set local role authenticated;
set local request.jwt.claims to '{"sub": "22222222-2222-2222-2222-222222222222", "role": "authenticated"}';
select is_empty(
  $$select * from public.product where canonical_name in ('Spanac', 'sare')$$,
  'private: another household can''t read them'
);
select is_empty(
  $$select * from public.match_products(array['spanac', 'sare'])$$,
  'private: and they are never offered as matches to it'
);
select throws_ok(
  format($$select * from public.add_pantry_items('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
      '[{"name": "x", "product_id": "%s"}]')$$, current_setting('tests.ana_spanac')),
  '23503', 'unknown product', 'private: nor can it save an item under another household''s product id'
);
select is(
  (select count(*) from public.add_pantry_items('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '[{"name": "Spanac"}]')),
  1::bigint,
  'private: the same name in another household is saved'
);
select is(
  (select count(*) from public.product where canonical_name = 'Spanac'), 1::bigint,
  'private: as that household''s own product, which it alone sees'
);

reset role;
select is(
  (select count(*) from public.product where canonical_name = 'Spanac'), 2::bigint,
  'private: two households, two separate products'
);
select is(
  (select count(distinct product_id) from public.pantry_item
   where product_id in (select id from public.product where canonical_name = 'Spanac')),
  2::bigint,
  'private: and each pantry uses its own'
);

-- A shared product wins over a private one with the same name, once the catalogue gets it.
insert into public.product (id, canonical_name, default_unit) values
  ('00000000-0000-0000-0000-0000000000b1', 'Sare', 'g');
set local role authenticated;
set local request.jwt.claims to '{"sub": "11111111-1111-1111-1111-111111111111", "role": "authenticated"}';
select is(
  (select product_id from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"name": "SARE"}]')),
  '00000000-0000-0000-0000-0000000000b1'::uuid,
  'private: a shared product with the same name is preferred over the household''s own'
);

-- Not for anonymous callers
reset role;
set local role anon;
select throws_ok($$select * from public.match_products(array['lapte'])$$, '42501', null, 'anon cannot match products');
select throws_ok(
  $$select * from public.add_pantry_items('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '[{"name": "x"}]')$$,
  '42501', null, 'anon cannot save items'
);
reset role;

-- The index is there for the matching query
select ok(
  exists (select 1 from pg_indexes where indexname = 'product_name_trgm'),
  'the trigram index on normalised product names exists'
);
select is(
  (select prosecdef from pg_proc where oid = 'public.add_pantry_items(uuid, jsonb)'::regprocedure), true,
  'save runs with the definer''s rights (it writes the catalogue)'
);

select * from finish();
rollback;
