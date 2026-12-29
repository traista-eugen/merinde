-- Quick-add pantry items (issue #8): match what the user typed or said to the catalogue,
-- and save the reviewed items.
--   match_products()    read-only lookup, used when typed or spoken text is parsed.
--   add_pantry_items()  the review screen's "Add" button: finds or creates each product, then adds
--                       the pantry item and its 'bought' event.
-- What a member types is private to the household (decision 0005), so a name the shared catalogue
-- lacks becomes a household-private product (product.household_id), never a global one. Global
-- products stay backend-written; members still can't insert into product themselves.

create extension if not exists pg_trgm with schema extensions;
create extension if not exists unaccent with schema extensions;

-- "Ouă", "OUA " and "ou-a" compare alike: lower case, no diacritics (ă â î ș ț ...), single spaces,
-- punctuation as a space. Letters of the Latin, Greek and Cyrillic scripts are kept, so "мляко
-- Dobrogea" and "хляб Dobrogea" stay different. The letter ranges are written out, not [[:alpha:]],
-- because those classes follow the database's collation and drop Cyrillic under a C collation.
-- Only emoji and the like normalise to ''.
-- Immutable so it can back an index: unaccent is only marked stable because its dictionary could
-- change, but we name the dictionary and never change it.
create function private.normalise_name(name text) returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select btrim(regexp_replace(
    lower(extensions.unaccent('extensions.unaccent'::regdictionary, name)),
    '[^a-z0-9\u00c0-\u024f\u0370-\u03ff\u0400-\u052f]+', ' ', 'g'
  ))
$$;

revoke all on function private.normalise_name(text) from public, anon;
grant execute on function private.normalise_name(text) to authenticated, service_role;

-- Null: shared catalogue product. Set: made by that household's quick-add, visible only to it.
alter table public.product
  add column household_id uuid references public.household (id) on delete cascade;
create index on public.product (household_id) where household_id is not null;

comment on column public.product.household_id is 'Null for the shared catalogue; set for a product only that household can see (made from names its members typed).';

drop policy "Signed-in users read products" on public.product;
create policy "Read shared products and your household's own" on public.product
  for select to authenticated
  using (
    (household_id is null and (select auth.uid()) is not null)
    or household_id in (select private.user_household_ids())
  );

create index product_name_trgm on public.product
  using gin (private.normalise_name(canonical_name) extensions.gin_trgm_ops);

-- The closest product for each name, if it is close enough. `ordinal` is the 1-based place in
-- `names`; names without a match get no row. An exact match (ignoring case and diacritics) scores 1.
-- At most 60 names of 80 characters, like add_pantry_items().
-- Sees the shared catalogue and the caller's own household's private products, never another
-- household's. That filter is written out here and the function is security definer, instead of
-- relying on row-level security as the caller: with RLS the planner won't put the non-leakproof
-- `%` ahead of the policy, so it can't use the trigram index and scans every product per name.
create function public.match_products(names text[])
returns table (
  ordinal integer,
  product_id uuid,
  canonical_name text,
  default_unit public.measure_unit,
  score real
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if cardinality(names) > 60 then
    raise exception 'at most 60 names at a time' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(names) as n(name) where char_length(n.name) > 80) then
    raise exception 'names are at most 80 characters' using errcode = '22023';
  end if;

  return query
  select n.ordinal::integer, m.id, m.canonical_name, m.default_unit, m.score
  from unnest(names) with ordinality as n(name, ordinal)
  cross join lateral (
    select
      p.id,
      p.canonical_name,
      p.default_unit,
      extensions.similarity(
        private.normalise_name(p.canonical_name), private.normalise_name(n.name)
      ) as score
    from public.product p
    -- The index narrows candidates (pg_trgm's default threshold, 0.3); the cut-off below decides.
    where private.normalise_name(p.canonical_name) operator(extensions.%) private.normalise_name(n.name)
      and (p.household_id is null or p.household_id in (select private.user_household_ids()))
    order by score desc, p.canonical_name, p.id
    limit 1
  ) m
  where m.score >= 0.5;
end;
$$;

comment on function public.match_products(text[]) is
  'Closest product per name that the caller can see (trigram similarity >= 0.5 on normalised names); one row per matched name.';

revoke all on function public.match_products(text[]) from public, anon;
grant execute on function public.match_products(text[]) to authenticated, service_role;

-- The household's or the shared product with exactly this name, ignoring case and diacritics; a shared one
-- wins. For the functions below; it doesn't check who asks.
create function private.product_named(p_household_id uuid, p_name text) returns uuid
language sql
stable
set search_path = ''
as $$
  select p.id
  from public.product p
  where case
      -- Nothing left after normalising (emoji and the like): '' would equal every other
      -- such name, so compare the names themselves.
      when private.normalise_name(p_name) = '' then lower(btrim(p.canonical_name)) = lower(btrim(p_name))
      else private.normalise_name(p.canonical_name) = private.normalise_name(p_name)
    end
    and (p.household_id is null or p.household_id = p_household_id)
  order by (p.household_id is null) desc, p.created_at, p.id
  limit 1
$$;

revoke all on function private.product_named(uuid, text) from public, anon, authenticated;

-- Adds reviewed items to a household's pantry. `items` is a JSON array of
--   { name, product_id?, quantity?, unit?, level?, expires_on?, expiry_estimated? }
-- With product_id the item uses that product, which must be a shared one or the household's own.
-- Without it the name is looked up among those (exact, ignoring case and diacritics), and a
-- product private to this household is created when there is none. An item with no quantity is
-- tracked by level, "have" unless given. Returns the new pantry rows in order.
-- Security definer: members can't insert products; it checks membership itself.
create function public.add_pantry_items(p_household_id uuid, items jsonb)
returns setof public.pantry_item
language plpgsql
security definer
set search_path = ''
as $$
declare
  item jsonb;
  item_name text;
  item_product uuid;
  item_quantity numeric;
  item_unit public.measure_unit;
  sent_unit public.measure_unit;
  item_level text;
  row_ public.pantry_item;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if jsonb_typeof(items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023';
  end if;
  if jsonb_array_length(items) > 60 then
    raise exception 'at most 60 items at a time' using errcode = '22023';
  end if;

  for item in select value from jsonb_array_elements(items) loop
    item_name := btrim(item ->> 'name');
    item_quantity := nullif(item ->> 'quantity', '')::numeric;
    sent_unit := nullif(item ->> 'unit', '')::public.measure_unit;
    item_unit := sent_unit;
    item_product := nullif(item ->> 'product_id', '')::uuid;

    if item_quantity is not null and item_quantity > 0 then
      item_unit := coalesce(item_unit, 'pc');
      item_level := null;
    else
      item_quantity := null;
      item_unit := null;
      item_level := coalesce(nullif(item ->> 'level', ''), 'have');
    end if;

    if item_product is null then
      if item_name is null or item_name = '' or char_length(item_name) > 80 then
        raise exception 'every item needs a name of 1 to 80 characters' using errcode = '22023';
      end if;
      item_product := private.product_named(p_household_id, item_name);
      if item_product is null then
        insert into public.product (canonical_name, default_unit, household_id)
        values (item_name, coalesce(sent_unit, 'pc'), p_household_id)
        returning id into item_product;
      end if;
    elsif not exists (
      select 1 from public.product p
      where p.id = item_product and (p.household_id is null or p.household_id = p_household_id)
    ) then
      raise exception 'unknown product' using errcode = '23503';
    end if;

    insert into public.pantry_item
      (household_id, product_id, quantity, unit, level, expires_on, expiry_estimated)
    values (
      p_household_id,
      item_product,
      item_quantity,
      item_unit,
      item_level,
      nullif(item ->> 'expires_on', '')::date,
      coalesce((item ->> 'expiry_estimated')::boolean, false)
        and nullif(item ->> 'expires_on', '') is not null
    )
    returning * into row_;

    insert into public.pantry_event
      (household_id, pantry_item_id, product_id, change, unit, level, reason)
    values (p_household_id, row_.id, item_product, item_quantity, item_unit, item_level, 'bought');

    return next row_;
  end loop;
end;
$$;

comment on function public.add_pantry_items(uuid, jsonb) is
  'Saves reviewed quick-add items: finds or creates (household-private) each product, adds the pantry item and a bought event.';

revoke all on function public.add_pantry_items(uuid, jsonb) from public, anon;
grant execute on function public.add_pantry_items(uuid, jsonb) to authenticated, service_role;
