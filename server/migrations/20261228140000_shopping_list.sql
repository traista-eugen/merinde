-- The shared shopping list (issues #13, #29 and #36).
--   private.food_category()   what kind of food a name is, for the aisle on the list and for the expiry
--                             estimate of food that isn't in the catalogue
--   tick_shopping_items()     ticks and unticks, also those made without signal: per item the last change
--                             wins, by when it was made

-- Kinds of food by the words in their names, in English and Romanian, as private.normalise_name() writes
-- them. A word counts at the start of a word in the name ("rosi" fits "roșii"), or only as a whole word.
create table private.food_keyword (
  word text primary key check (word = private.normalise_name(word) and word <> ''),
  category text not null,
  whole boolean not null default false,
  -- What it is made into says more than what it is made of: "suc de roșii" is a drink.
  strong boolean not null default false
);

insert into private.food_keyword (word, category, whole, strong)
select private.normalise_name(btrim(w.word, ' =')), k.category, w.word like '%=%', k.strong
from (values
  ('vegetables_fresh', false, 'rosi, tomat, castravet, cucumber, ardei, bell pepper, peppers, salata, lettuce, spanac, spinach, broccoli, conopida, cauliflower, dovlecel, zucchini, courgette, vinete, vanata, aubergine, eggplant, ciuperc, mushroom, fasole verde, green bean, mazare, peas=, porumb, corn=, praz, leek, patrunjel, parsley, marar=, dill=, busuioc, basil, leustean, lovage, coriandru, coriander, cilantro, menta=, mint=, rozmarin, rosemary, rucola, arugula, sparanghel, asparagus, fenicul, fennel, kale=, celery, urzici, macris, ceapa verde, spring onion, avocado, verdeata, herbs=, chives, chili=, chilli=, jalapeno'),
  ('vegetables_fresh', true, 'rosii cherry, cherry tomato'),
  ('vegetables_root', false, 'cartof, potato, ceapa, cepe=, onion, usturoi, garlic, morcov, carrot, telina, celeriac, sfecla, beetroot, pastarnac, parsnip, ridich, radish, dovleac, pumpkin, squash, ghimbir, ginger, varza, cabbage'),
  ('fruit_fresh', false, 'mar=, mere=, apple, para=, pere=, pear=, pears=, banan, portocal, orange, mandarin, clementin, lamai, lemon, lime=, limes=, grapefruit, struguri, grape=, grapes=, capsun, strawberr, zmeura, raspberr, afine, blueberr, mure=, cirese, cherr, visine, piersic, peach, nectarin, caise, apricot, prune=, plum, kiwi, ananas, pineapple, mango, pepene, melon, watermelon, rodie, pomegranate, fructe, fruit'),
  ('dairy_fresh', false, 'lapte, milk, iaurt, yogurt, yoghurt, smantana, cream=, sour cream, chefir, kefir, sana=, buttermilk, frisca, humus, hummus'),
  ('butter', false, 'unt=, butter=, margarin'),
  ('cheese_soft', false, 'telemea, branza, cheese, cottage, mozzarella, ricotta, feta=, mascarpone, urda, cas=, brie=, camembert, burrata, tofu'),
  ('cheese_hard', false, 'cascaval, parmezan, parmesan, cheddar, gouda, emmental, pecorino, svaiter, halloumi'),
  ('eggs', false, 'ou=, oua=, egg=, eggs='),
  ('meat_fresh', false, 'pui=, chicken, carne, meat, porc=, pork, vita=, beef, vitel, veal, miel=, lamb=, curcan, turkey, rata=, duck, cotlet, muschi, ceafa, pulpe, pulpa, piept, carnat, sausage, mici=, sunca, ham=, salam, bacon, ficat, liver, tocata, mince, steak, friptura, parizer, crenvurst, hot dog, cabanos, slanina'),
  ('fish_fresh', false, 'peste=, fish=, somon, salmon, pastrav, trout, cod=, crap=, carp=, macrou, mackerel, creveti, shrimp, prawn, midii, mussel, calamar, squid, dorada, icre'),
  ('bread', false, 'paine, bread, franzela, bagheta, baguette, chifl, bun=, buns=, lipie, lipii, tortilla, pita=, croissant, cozonac, toast'),
  ('dry_goods', false, 'faina, flour, zahar, sugar, orez, rice=, paste=, pasta=, spaghet, macaroane, taitei, noodle, malai, cornmeal, polenta, gris=, semolina, ovaz, oats=, oatmeal, cereal, quinoa, bulgur, couscous, cuscus, linte, lentil, fasole, beans=, naut, chickpea, amidon, starch, nuci=, nuca=, walnut, nuts=, almond, migdale, alune, hazelnut, peanut, arahide, cashew, caju, seminte, seeds=, stafide, raisin, cacao, cocoa, gelatin'),
  ('dry_goods', true, 'pesmet, breadcrumb, drojdie, yeast, bicarbonat, baking soda, praf de copt, baking powder, dried bean, fasole uscata, stock cube, cub de supa'),
  ('canned', false, 'masline, olives=, ton=, tuna, sardin'),
  ('canned', true, 'conserva, canned, pasta de tomate, pasta de rosii, tomato paste, bulion, passata, pasata, rosii decojite, chopped tomatoes, compot, zacusca, muraturi, murat, pickle, lapte de cocos, coconut milk'),
  ('oils_condiments', true, 'ulei, oil=, otet, vinegar, sos=, sauce, mustar, ketchup, maioneza, mayonnaise, mayo=, miere, honey, dulceata, gem=, jam=, tahini, unt de arahide, peanut butter'),
  ('spices', false, 'boia, paprika, piper=, pepper=, sare=, salt=, scortisoara, cinnamon, cimbru, thyme, dafin, bay lea, chimen, cumin=, curry, turmeric, nucsoara, nutmeg, vanilie, vanilla, oregano'),
  ('spices', true, 'condiment, spice, garlic powder, usturoi praf, chili flakes, fulgi de chili'),
  ('snacks', false, 'ciocolata, chocolate, biscui, cookie, cracker, chips, bomboane, candy, popcorn, napolitane'),
  ('coffee_tea', true, 'cafea, coffee, ceai, tea='),
  ('drinks', false, 'apa=, water=, bere=, beer=, vin=, wine, cola='),
  ('drinks', true, 'suc=, sucuri=, juice, apa minerala, limonada, lemonade'),
  ('frozen', true, 'congelat, frozen, inghetata, ice cream, foi de placinta, filo, phyllo, puff pastry, foietaj'),
  -- On the list, but not food.
  ('non_food', true, 'detergent, tablete=, dishwasher, washing, masina de spalat, masina de vase, hartie, toilet paper, kitchen paper, paper towel, servetel, napkin, sapun, soap, sampon, shampoo, pasta de dinti, toothpaste, periuta, saci, bin bag, burete, sponge, baterii, batteries, balsam de rufe, dezinfectant, scutece, diaper, nappies, folie, foil=')
) as k(category, strong, words)
cross join lateral regexp_split_to_table(k.words, ',\s*') as w(word);

insert into public.category_shelf_life (category, days) values ('butter', 45);

-- Null when no word says it.
create function private.food_category(p_name text) returns text
language sql
stable
security definer
set search_path = ''
as $$
  select k.category
  from private.food_keyword k
  where ' ' || private.normalise_name(p_name) || ' ' like '% ' || k.word || case when k.whole then ' %' else '%' end
  order by k.strong desc, char_length(k.word) desc, k.word
  limit 1
$$;

revoke all on function private.food_category(text) from public, anon, authenticated;

-- A product nobody gave a category, such as one a household typed in, gets one from its name. So its
-- expiry can be estimated too.
create function private.set_product_category() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.category := coalesce(new.category, private.food_category(new.canonical_name));
  return new;
end;
$$;

create trigger set_product_category before insert or update of canonical_name, category on public.product
  for each row execute function private.set_product_category();

update public.product set category = private.food_category(canonical_name) where category is null;

alter table public.shopping_list_item
  -- From the product, else from the name; the app groups the list by it.
  add column category text,
  -- When the last tick or untick was made, which may be before it arrived.
  add column tick_changed_at timestamptz;

create function private.set_list_category() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.category := coalesce(
    (select p.category from public.product p where p.id = new.product_id), private.food_category(new.name));
  return new;
end;
$$;

create trigger set_list_category before insert or update of name, product_id, category on public.shopping_list_item
  for each row execute function private.set_list_category();

update public.shopping_list_item set name = name;

-- Members tick through tick_shopping_items() only, so who and when are always true.
revoke insert, update on public.shopping_list_item from authenticated;
grant insert (id, household_id, product_id, name, quantity, unit, created_by, created_at),
  update (product_id, name, quantity, unit)
  on public.shopping_list_item to authenticated;

create or replace function private.stamp_checked_by() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.checked then
    new.checked_at := coalesce(new.checked_at, now());
  else
    new.checked_by := null;
    new.checked_at := null;
  end if;
  return new;
end;
$$;

-- `ticks` is a JSON array of at most 200 { item_id, checked, at }, `at` being when the person tapped by
-- the phone's clock, and `p_sent_at` the same clock now. Only the time between the two counts, so a phone
-- whose clock is wrong can't win or lose by it; a tap can't be in the future or older than 30 days.
-- Per item the last tap wins, whoever's and whenever it arrives. Sending the same ticks again changes
-- nothing. Items that are gone are left out. Returns the items whose tick now is as asked.
create function public.tick_shopping_items(p_household_id uuid, ticks jsonb, p_sent_at timestamptz)
returns setof uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  tick record;
  item public.shopping_list_item;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if jsonb_typeof(ticks) is distinct from 'array' then
    raise exception 'ticks must be a JSON array' using errcode = '22023';
  end if;
  if jsonb_array_length(ticks) > 200 then
    raise exception 'at most 200 ticks at a time' using errcode = '22023';
  end if;

  -- One after the other per household, also with add_to_shopping_list().
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || p_household_id::text, 0));

  for tick in
    select t.item_id, t.checked, now() - least(greatest(p_sent_at - t.at, interval '0'), interval '30 days') as made_at
    from jsonb_to_recordset(ticks) as t(item_id uuid, checked boolean, at timestamptz)
    order by t.at
  loop
    if tick.item_id is null or tick.checked is null or tick.made_at is null then
      raise exception 'every tick needs item_id, checked and at' using errcode = '22023';
    end if;
    select * into item from public.shopping_list_item i
    where i.id = tick.item_id and i.household_id = p_household_id for update;
    continue when not found;

    if item.tick_changed_at is null or tick.made_at >= item.tick_changed_at then
      update public.shopping_list_item i
      set checked = tick.checked, tick_changed_at = tick.made_at,
          -- Two people ticking the same item: the first one has it.
          checked_by = case when item.checked then item.checked_by else auth.uid() end,
          checked_at = case when item.checked then item.checked_at else tick.made_at end
      where i.id = item.id;
      return next item.id;
    elsif item.checked = tick.checked then
      return next item.id;
    end if;
  end loop;
end;
$$;

comment on function public.tick_shopping_items(uuid, jsonb, timestamptz) is
  'Ticks and unticks list items; per item the last change wins by when it was made. Safe to send twice.';

revoke all on function public.tick_shopping_items(uuid, jsonb, timestamptz) from public, anon;
grant execute on function public.tick_shopping_items(uuid, jsonb, timestamptz) to authenticated, service_role;

-- So that a phone listening to its own household hears of deleted rows too.
alter table public.shopping_list_item replica identity full;
alter table public.meal_plan_entry replica identity full;
alter table public.pantry_item replica identity full;
