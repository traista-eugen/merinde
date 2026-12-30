-- Nutrition (#37, docs/nutrition.md). What a serving has is worked out by the program and never stored; only what it is
-- worked out from is:
--   product.nutrition  what a package says, shared like the product, written by the backend only
--   food_estimate      what the AI estimated for a food, once per household

comment on column public.product.nutrition is
  'What the package says of 100 g or 100 ml: { source: open_food_facts | label, per: 100g | 100ml, kcal, protein, carbs, fat, saturated_fat, fibre, alcohol }, null for what it doesn''t say. Never an AI estimate: those are in food_estimate, because products are shared.';

create table public.food_estimate (
  household_id uuid not null references public.household (id) on delete cascade,
  -- The name in small letters, without accents and punctuation (nutrition.Key in the program).
  food text not null check (octet_length(food) between 1 and 200),
  -- Of 100 g of what is eaten. All null: the AI's answer couldn't be true.
  kcal numeric(6, 2),
  protein numeric(5, 2),
  carbs numeric(5, 2),
  fat numeric(5, 2),
  saturated_fat numeric(5, 2),
  -- How much of the food is eaten: less than 100 with bones, shell or peel.
  edible_percent numeric(4, 1),
  -- What one weighs, in grams. Null: nobody knows, or there is no such thing.
  ml_grams numeric(8, 3) check (ml_grams > 0),
  piece_grams numeric(8, 3) check (piece_grams > 0),
  clove_grams numeric(8, 3) check (clove_grams > 0),
  slice_grams numeric(8, 3) check (slice_grams > 0),
  bunch_grams numeric(8, 3) check (bunch_grams > 0),
  -- The units whose weight a recipe needed when the AI was asked. A weight that is null and in here isn't asked again.
  asked_units text[] not null default '{}' check (asked_units <@ array['ml', 'pc', 'clove', 'slice', 'bunch']),
  estimated_at timestamptz not null default now(),
  primary key (household_id, food),
  constraint food_estimate_whole_or_nothing check (
    num_nulls(kcal, protein, carbs, fat, saturated_fat, edible_percent) in (0, 6)),
  constraint food_estimate_possible check (
    kcal between 0 and 902 and least(protein, carbs, saturated_fat) >= 0 and saturated_fat <= fat
    and protein + carbs + fat <= 102 and edible_percent between 1 and 100)
);

comment on table public.food_estimate is
  'AI estimates per food name, private to the household: the names come from its recipes. Used for ~ values, never for allergies.';

alter table public.food_estimate enable row level security;
revoke all on public.food_estimate from anon, authenticated, service_role;
grant select, insert on public.food_estimate to authenticated;
grant update (kcal, protein, carbs, fat, saturated_fat, edible_percent, ml_grams, piece_grams, clove_grams, slice_grams,
  bunch_grams, asked_units, estimated_at) on public.food_estimate to authenticated;
grant all on public.food_estimate to service_role;
create policy "Members have their household's estimates" on public.food_estimate
  for all to authenticated
  using (household_id in (select private.user_household_ids()))
  with check (household_id in (select private.user_household_ids()));

-- What is known stays, whoever asks again: a later answer only fills what was missing. So with two people at once the
-- first answer that can be used stays, and a weight that nobody knew can still come. Without anything new the row isn't
-- touched, and the phones hear nothing.
create function private.keep_estimate() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.asked_units := array(select distinct u from unnest(old.asked_units || new.asked_units) as u order by u);
  if old.kcal is not null then
    new.kcal := old.kcal;
    new.protein := old.protein;
    new.carbs := old.carbs;
    new.fat := old.fat;
    new.saturated_fat := old.saturated_fat;
    new.edible_percent := old.edible_percent;
    new.ml_grams := coalesce(old.ml_grams, new.ml_grams);
    new.piece_grams := coalesce(old.piece_grams, new.piece_grams);
    new.clove_grams := coalesce(old.clove_grams, new.clove_grams);
    new.slice_grams := coalesce(old.slice_grams, new.slice_grams);
    new.bunch_grams := coalesce(old.bunch_grams, new.bunch_grams);
    new.estimated_at := old.estimated_at;
  end if;
  if new is not distinct from old then
    return null;
  end if;
  return new;
end;
$$;

create trigger keep_estimate before update on public.food_estimate
  for each row execute function private.keep_estimate();

-- The recipes have other numbers now, so the phones read them again.
create function private.tell_recipes() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform pg_catalog.pg_notify('merinde_live', 'recipe ' || c.household_id)
  from (select distinct household_id from changed) c;
  return null;
end;
$$;

create trigger tell_added after insert on public.food_estimate
  referencing new table as changed for each statement execute function private.tell_recipes();
create trigger tell_changed after update on public.food_estimate
  referencing new table as changed for each statement execute function private.tell_recipes();
