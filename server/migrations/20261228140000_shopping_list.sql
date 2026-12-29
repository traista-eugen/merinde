-- The shared shopping list (issues #13, #29 and #36).
--   private.food_category()   what kind of food a name is, for the aisle on the list and for the expiry
--                             estimate of food that isn't in the catalogue
--   private.food_shelf_life() how long food with that name keeps
-- Ticking is in 20261228150000.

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
  ('spices', false, 'boia, paprika, piper=, pepper=, sare=, salt=, scortisoara, cinnamon, cimbru, thyme, dafin, bay lea, chimen, cumin=, curry, turmeric, nucsoara, nutmeg, vanilie, vanilla, oregano, condiment=, condimente=, spice=, spices='),
  ('spices', true, 'garlic powder, usturoi praf, chili flakes, fulgi de chili'),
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

-- How many days food with this name keeps; null when no word says it. The category above is for the aisle, and
-- the longest word there may be a side dish: "Pui cu orez" isn't dry food. So here the word that keeps the
-- shortest decides, because a date that is too early does less harm than one that is too late. Except that
--   what is frozen or canned keeps, whatever it is;
--   what the name starts with decides when it is made of or for the rest: "suc de roșii", "condimente pentru pui";
--   a word inside a longer one that fits doesn't count: "unt de arahide" isn't butter.
create function private.food_shelf_life(p_name text) returns integer
language sql
stable
security definer
set search_path = ''
as $$
  with the_name as (select private.normalise_name(p_name) as words),
  fits as (
    select k.*, n.words
    from private.food_keyword k, the_name n
    where ' ' || n.words || ' ' like '% ' || k.word || case when k.whole then ' %' else '%' end
  ),
  hit as (
    select f.*, s.days
    from fits f left join public.category_shelf_life s on s.category = f.category
    where not exists (select 1 from fits longer where longer.word <> f.word and position(f.word in longer.word) > 0)
  )
  select case when not exists (select 1 from hit h where h.category = 'non_food') then coalesce(
    (select min(h.days) from hit h where h.strong and h.category in ('frozen', 'canned')),
    (select h.days from hit h
     where h.words ~ ('^' || h.word || case when h.whole then '' else '[^ ]*' end || ' (de|pentru|for) ')
     order by char_length(h.word) desc, h.word limit 1),
    (select min(h.days) from hit h)
  ) end
$$;

revoke all on function private.food_shelf_life(text) from public, anon, authenticated;

alter table public.product add column category_from_name boolean not null default false;

comment on column public.product.category_from_name is
  'Nobody gave this product a category; it was guessed. Then its shelf life comes from its name too.';

create or replace function private.estimate_expiry(p_product_id uuid, p_from date) returns date
language sql
stable
security definer
set search_path = ''
as $$
  select p_from + case
    when p.category_from_name then private.food_shelf_life(p.canonical_name)
    else (select s.days from public.category_shelf_life s where s.category = p.category)
  end
  from public.product p
  where p.id = p_product_id
$$;

-- A product nobody gave a category, such as one a household typed in, gets one from its name. So its
-- expiry can be estimated too.
create function private.set_product_category() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.category is null then
    new.category := private.food_category(new.canonical_name);
    new.category_from_name := new.category is not null;
  elsif tg_op = 'INSERT' or new.category is distinct from old.category then
    new.category_from_name := false;
  end if;
  return new;
end;
$$;

create trigger set_product_category before insert or update of canonical_name, category on public.product
  for each row execute function private.set_product_category();

update public.product set category = null where category is null; -- the trigger fills it in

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
  -- What was said about this item is better than its words: "lapte de corp" isn't milk.
  if new.is_food = false then
    new.category := 'non_food';
  elsif new.is_food and new.category = 'non_food' then
    new.category := null;
  end if;
  return new;
end;
$$;

create trigger set_list_category before insert or update of name, product_id, is_food, category on public.shopping_list_item
  for each row execute function private.set_list_category();

update public.shopping_list_item set name = name;

-- Members tick through tick_shopping_items() only, so who and when are always true.
revoke insert, update on public.shopping_list_item from authenticated;
grant insert (id, household_id, product_id, name, quantity, unit, is_food, created_by, created_at),
  update (product_id, name, quantity, unit, is_food)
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
