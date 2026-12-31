-- Receipts (#16, #40, #41; decision 0014).
--   save_receipt()     one receipt a person has checked: what was spent, the pantry, the names learned and the prices
--                      shared with everyone, all or nothing.
--   delete_receipt()   takes a receipt away, and on request what it put in the pantry.
--   search_products()  finds a product by part of its name, to correct a line.
-- What is shared names a chain, a product, a price and a week. Never a branch, a day, a household or a receipt.

---------------------------------------------------------------------------------------------------
-- Shops: a chain in a country. The branch tells where somebody lives, so it stays on their receipt.
alter table public.shop
  drop constraint shop_chain_branch_country_key,
  drop column branch,
  add column household_id uuid references public.household (id) on delete cascade;
create unique index shop_is_one on public.shop (private.normalise_name(chain), country, currency, household_id)
  nulls not distinct;
create index on public.shop (household_id) where household_id is not null;

comment on column public.shop.household_id is
  'Null for a chain read on a receipt; set for a name a member typed, which only that household sees.';

drop policy "Signed-in users read shops" on public.shop;
create policy "Read shared shops and your household's own" on public.shop
  for select to authenticated
  using (
    (household_id is null and (select auth.uid()) is not null)
    or household_id in (select private.user_household_ids())
  );

---------------------------------------------------------------------------------------------------
-- What a text on a chain's receipts means.
alter table public.product_alias
  add column pack_amount numeric(12, 3) check (pack_amount > 0),
  add column pack_unit public.measure_unit,
  add constraint product_alias_pack_is_whole check ((pack_amount is null) = (pack_unit is null));

comment on column public.product_alias.chain is 'As private.normalise_name() writes it.';
comment on column public.product_alias.raw_text is 'The name part of the line, without amounts and prices (aliasKey in the program).';

-- Each household's own answer comes first for it, and is one vote for everyone's.
create table public.receipt_name (
  household_id uuid not null references public.household (id) on delete cascade,
  chain text not null,
  raw_text text not null,
  product_id uuid not null references public.product (id) on delete cascade,
  pack_amount numeric(12, 3) check (pack_amount > 0),
  pack_unit public.measure_unit,
  -- Whether it counts for everyone: the text came from a photo and hides no allergen.
  shared boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (household_id, chain, raw_text),
  check ((pack_amount is null) = (pack_unit is null))
);
create index on public.receipt_name (chain, raw_text) where shared;
create index on public.receipt_name (product_id);

alter table public.receipt_name enable row level security;
revoke all on public.receipt_name from anon, authenticated, service_role;
grant select on public.receipt_name to authenticated;
create policy "Members read their household's names" on public.receipt_name
  for select to authenticated using (household_id in (select private.user_household_ids()));

-- What came from one receipt shares its created_at, its xmin and its place in the table, as with prices. So only these
-- columns can be read. Add new ones to these lists.
revoke select on public.product, public.shop, public.product_alias from authenticated;
grant select (id, canonical_name, category, category_from_name, default_unit, barcode, nutrition, allergens, household_id)
  on public.product to authenticated;
grant select (id, chain, country, currency, household_id) on public.shop to authenticated;
grant select (id, chain, raw_text, product_id, pack_amount, pack_unit) on public.product_alias to authenticated;

---------------------------------------------------------------------------------------------------
-- Receipts and their lines. Only the functions here write them. The photo isn't kept (decision 0014).
alter table public.receipt
  drop column photo_path,
  drop column prices_recorded_at,
  add column branch text check (char_length(branch) <= 80),
  add column purchased_time time;

alter table public.receipt_line
  drop column unit_price,
  add column kind text not null default 'item' check (kind in ('item', 'deposit', 'return')),
  add column name text,
  add column paid numeric(12, 2) not null default 0 check (paid >= 0),
  add column discount_label text,
  add column pack_amount numeric(12, 3) check (pack_amount > 0),
  add column pack_unit public.measure_unit,
  add column is_food boolean not null default true,
  add constraint receipt_line_pack_is_whole check ((pack_amount is null) = (pack_unit is null));
alter table public.receipt_line rename column loyalty_card_discount to loyalty_card;

comment on column public.receipt_line.kind is 'item, deposit (SGR and the like), or return: money given back, also written as a positive amount.';
comment on column public.receipt_line.paid is 'For the whole line, after its discount.';
comment on column public.receipt_line.pack_amount is
  'What one piece holds. Null: not known, so the line has no price per kg, litre or piece. 1 pc: sold by the piece.';

create index on public.receipt (household_id, purchased_on desc);
create index on public.receipt_line (product_id);

revoke insert, update, delete on public.receipt, public.receipt_line from authenticated;

-- Receipts that were deleted: a phone that sends one again late doesn't bring it back.
create table private.deleted_receipt (
  household_id uuid not null references public.household (id) on delete cascade,
  id uuid not null,
  primary key (household_id, id)
);

create trigger tell_added after insert on public.receipt
  referencing new table as changed for each statement execute function private.tell_household();
create trigger tell_deleted after delete on public.receipt
  referencing old table as changed for each statement execute function private.tell_household();

---------------------------------------------------------------------------------------------------
-- Allergies are strict: what the text on the receipt names counts for this food, whatever product it was matched to.
alter table public.pantry_item add column allergens text[] not null default '{}';

comment on column public.pantry_item.allergens is
  'Allergens named on the receipt this food came with, on top of the product''s own.';

---------------------------------------------------------------------------------------------------
-- Prices.
alter table public.price_observation
  add column pack_amount numeric(12, 3),
  add column pack_unit public.measure_unit,
  add constraint price_observation_is_plausible check (unit_price between 0.05 and 5000),
  add constraint price_observation_names_a_week check (extract(isodow from observed_on) = 1);
grant select (pack_amount, pack_unit) on public.price_observation to authenticated;

comment on column public.price_observation.observed_on is
  'The Monday of the week it was bought. The day itself would let everything bought together be put together again.';

-- What a household has already given: one price a week per product and chain. So a receipt saved twice, or deleted and
-- saved again, counts once, and nobody can outvote the others. Nobody reads this table but the function below.
create table private.price_given (
  household_id uuid not null references public.household (id) on delete cascade,
  product_id uuid not null references public.product (id) on delete cascade,
  shop_id uuid not null references public.shop (id) on delete cascade,
  week date not null,
  primary key (household_id, product_id, shop_id, week)
);
create index on private.price_given (product_id);
create index on private.price_given (shop_id);

-- How much one line holds in all, in kg, l or pc. No row when that isn't known: pieces of an unknown size.
create function private.line_amount(
  quantity numeric, unit public.measure_unit, pack_amount numeric, pack_unit public.measure_unit
) returns table (amount numeric, price_unit text)
language sql
immutable
set search_path = ''
as $$
  select case when a.unit in ('g', 'ml') then a.amount / 1000 else a.amount end,
    case a.unit when 'g' then 'kg' when 'ml' then 'l' else a.unit::text end
  from (select case when unit = 'pc' then quantity * pack_amount else quantity end as amount,
          case when unit = 'pc' then pack_unit else unit end as unit) a
  where a.amount > 0
$$;
revoke all on function private.line_amount(numeric, public.measure_unit, numeric, public.measure_unit) from public, anon;
grant execute on function private.line_amount(numeric, public.measure_unit, numeric, public.measure_unit)
  to authenticated, service_role;

drop function public.record_price_observations(uuid, jsonb);

-- The only way to add prices: from the lines of a saved receipt. `line_nos` are those read from a photo; what somebody
-- typed isn't shared. Only shared products and shops, so nothing a member named. Demo households give nothing.
create function private.share_prices(p_receipt_id uuid, line_nos integer[]) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  source record;
  added integer;
begin
  select r.household_id, r.shop_id, s.currency, date_trunc('week', r.purchased_on)::date as week
  into source
  from public.receipt r
  join public.household h on h.id = r.household_id and not h.is_demo
  join public.shop s on s.id = r.shop_id and s.household_id is null
  where r.id = p_receipt_id and r.purchased_on between current_date - 365 and current_date + 1;
  if not found then
    return 0;
  end if;

  with priced as (
    -- The same food twice on one receipt is one price.
    select distinct on (l.product_id) l.product_id, l.loyalty_card, l.discount > 0 as is_reduced,
      l.pack_amount, l.pack_unit, a.price_unit, l.paid / a.amount as unit_price,
      -- For one piece, or for a kilo or litre of what is weighed.
      l.paid / each.pieces as paid, (l.paid + l.discount) / each.pieces as regular
    from public.receipt_line l
    join public.product p on p.id = l.product_id and p.household_id is null
    cross join lateral private.line_amount(l.quantity, l.unit, l.pack_amount, l.pack_unit) a
    cross join lateral (select case when l.unit = 'pc' then l.quantity else a.amount end as pieces) each
    where l.receipt_id = p_receipt_id and l.kind = 'item' and l.line_no = any (line_nos)
      and round(l.paid / a.amount, 4) between 0.05 and 5000
    order by l.product_id, l.line_no
  ), given as (
    insert into private.price_given (household_id, product_id, shop_id, week)
    select source.household_id, p.product_id, source.shop_id, source.week from priced p
    on conflict do nothing
    returning product_id
  )
  insert into public.price_observation (
    product_id, shop_id, price_paid, regular_price, loyalty_card_needed, unit_price, price_unit, currency, observed_on,
    pack_amount, pack_unit
  )
  select p.product_id, source.shop_id, p.paid, case when p.is_reduced then p.regular end, p.loyalty_card, p.unit_price,
    p.price_unit, source.currency, source.week, p.pack_amount, p.pack_unit
  from priced p join given using (product_id);
  get diagnostics added = row_count;
  return added;
end;
$$;
revoke all on function private.share_prices(uuid, integer[]) from public, anon, authenticated;

---------------------------------------------------------------------------------------------------
-- The food somebody ticked on the list that a receipt line stands for: the same product or name, ticked from the day
-- before to two days after, and no receipt yet. It is in the pantry already.
create function private.ticked_food(p_household_id uuid, p_product_id uuid, p_purchased_on date) returns uuid
language sql
stable
set search_path = ''
as $$
  select e.id
  from public.pantry_event e
  join public.product ticked on ticked.id = e.product_id
  join public.product p on p.id = p_product_id
  where e.household_id = p_household_id and e.shopping_list_item_id is not null and e.receipt_line_id is null
    and e.reason = 'bought' and e.pantry_item_id is not null
    and e.occurred_at >= p_purchased_on - 1 and e.occurred_at < p_purchased_on + 3
    and (ticked.id = p.id or private.normalise_name(ticked.canonical_name) = private.normalise_name(p.canonical_name))
  order by ticked.id = p.id desc, e.occurred_at, e.id
  limit 1
$$;
revoke all on function private.ticked_food(uuid, uuid, date) from public, anon;
grant execute on function private.ticked_food(uuid, uuid, date) to authenticated;

-- Puts one saved line in the pantry, once. Ticked food is there already: then the receipt only says how much, as long as
-- nobody touched it. Food the household tracks by level is refilled. `named` are the allergens on the receipt.
create function private.stock_receipt_line(p_line public.receipt_line, bought_at timestamptz, purchased_on date, named text[])
returns void
language plpgsql
set search_path = ''
as $$
declare
  ticked public.pantry_event;
  item public.pantry_item;
  amount numeric := p_line.quantity;
  measured_in public.measure_unit := p_line.unit;
begin
  if p_line.unit = 'pc' and p_line.pack_unit <> 'pc' then
    amount := p_line.quantity * p_line.pack_amount;
    measured_in := p_line.pack_unit;
  end if;

  select e.* into ticked from public.pantry_event e
  where e.id = private.ticked_food(p_line.household_id, p_line.product_id, purchased_on);
  if found then
    select * into item from public.pantry_item i where i.id = ticked.pantry_item_id for update;
    if ticked.quantity_before is null and ticked.level_before is null
       and (item.quantity, item.unit, item.level) is not distinct from (ticked.change, ticked.unit, ticked.level)
       and not exists (select 1 from public.pantry_event e where e.pantry_item_id = item.id and e.id <> ticked.id) then
      update public.pantry_item i
      set quantity = amount, unit = measured_in, level = null where i.id = item.id;
      update public.pantry_event e
      set change = amount, unit = measured_in, level = null where e.id = ticked.id;
    end if;
    update public.pantry_event e set receipt_line_id = p_line.id where e.id = ticked.id;
  else
    select * into item from public.pantry_item i
    where i.household_id = p_line.household_id and i.level is not null and i.product_id in (
      select same.id from public.product p
      join public.product same on private.normalise_name(same.canonical_name) = private.normalise_name(p.canonical_name)
      where p.id = p_line.product_id)
    order by i.level = 'low' desc, i.level = 'have' desc, i.stocked_at desc, i.id
    limit 1 for update;
    if found then
      -- While there still is some, the older date stays: it comes first.
      if item.level <> 'have' then
        update public.pantry_item i
        set level = 'have', stocked_at = greatest(i.stocked_at, bought_at),
            expires_on = case when i.expiry_estimated or item.level = 'out' then null else i.expires_on end
        where i.id = item.id;
      end if;
      insert into public.pantry_event
        (household_id, pantry_item_id, product_id, level, reason, level_before, stocked_at_before, receipt_line_id, occurred_at)
      values (item.household_id, item.id, item.product_id, 'have', 'bought', item.level, item.stocked_at, p_line.id, bought_at);
    else
      select * into item from public.add_pantry_items(p_line.household_id, jsonb_build_array(jsonb_build_object(
        'product_id', p_line.product_id, 'quantity', amount, 'unit', measured_in)));
      update public.pantry_item i set stocked_at = bought_at, expires_on = null where i.id = item.id;
      update public.pantry_event e set receipt_line_id = p_line.id, occurred_at = bought_at where e.pantry_item_id = item.id;
    end if;
  end if;

  update public.pantry_item i
  set allergens = array(select distinct a from unnest(i.allergens || named) a order by a)
  where i.id = item.id and not named <@ i.allergens;
end;
$$;
revoke all on function private.stock_receipt_line(public.receipt_line, timestamptz, date, text[]) from public, anon, authenticated;

-- The other way round: as before (20261228150000), but what a receipt has brought isn't added again by ticking it.
create or replace function private.stock_list_item(p_item public.shopping_list_item, p_made_at timestamptz) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  stocked uuid;
  staple public.pantry_item;
  item_name text := left(btrim(p_item.name), 80);
  food uuid := coalesce(p_item.product_id, private.product_named(p_item.household_id, item_name));
begin
  if p_item.category = 'non_food' then -- also when is_food says so
    return null;
  end if;

  -- A receipt has brought it already: this was still on the list when that was saved, or the tick comes late from a phone
  -- without signal.
  update public.pantry_event e set shopping_list_item_id = p_item.id
  where e.id = (
    select b.id from public.pantry_event b
    join public.receipt_line l on l.id = b.receipt_line_id
    join public.receipt r on r.id = l.receipt_id
    where b.household_id = p_item.household_id and b.product_id = food and b.shopping_list_item_id is null
      and b.reason = 'bought' and b.pantry_item_id is not null and r.created_at > p_item.created_at
      and b.occurred_at between p_made_at - interval '2 days' and p_made_at + interval '1 day'
    order by b.occurred_at desc, b.id limit 1)
  returning e.pantry_item_id into stocked;
  if found then
    return stocked;
  end if;

  if p_item.quantity is null then
    select * into staple from public.pantry_item i
    where i.household_id = p_item.household_id and i.level is not null
      and i.product_id = food
    order by i.level = 'low' desc, i.level = 'have' desc, i.stocked_at desc, i.id
    limit 1 for update;
    if found then
      -- What was nearly gone is new now. While there still is some, the older date stays: it comes first.
      if staple.level <> 'have' then
        update public.pantry_item i
        set level = 'have', stocked_at = greatest(i.stocked_at, p_made_at),
            expires_on = case when i.expiry_estimated or staple.level = 'out' then null else i.expires_on end
        where i.id = staple.id;
      end if;
      insert into public.pantry_event
        (household_id, pantry_item_id, product_id, level, reason, level_before, stocked_at_before, shopping_list_item_id, occurred_at)
      values (staple.household_id, staple.id, staple.product_id, 'have', 'bought', staple.level, staple.stocked_at, p_item.id, p_made_at);
      return staple.id;
    end if;
  end if;

  select a.id into stocked from public.add_pantry_items(p_item.household_id, jsonb_build_array(jsonb_build_object(
    'name', item_name, 'product_id', p_item.product_id, 'quantity', p_item.quantity, 'unit', p_item.unit
  ))) a;
  -- Bought when it was ticked, not when the phone had signal again; the estimate counts from there.
  update public.pantry_item i set stocked_at = p_made_at, expires_on = null where i.id = stocked;
  update public.pantry_event e set shopping_list_item_id = p_item.id, occurred_at = p_made_at
  where e.pantry_item_id = stocked and e.reason = 'bought';
  return stocked;
end;
$$;

-- What a chain's text means for everyone: what most households say, and the newest answer when they are even. So one
-- wrong correction doesn't stay, and one household can't change what others agree on.
create function private.agree_on_name(p_chain text, p_text text) returns void
language sql
set search_path = ''
as $$
  insert into public.product_alias (chain, raw_text, product_id, pack_amount, pack_unit)
  select p_chain, p_text, most.product_id, pack.pack_amount, pack.pack_unit
  from (
    select n.product_id from public.receipt_name n
    where n.chain = p_chain and n.raw_text = p_text and n.shared
    group by n.product_id
    order by count(*) desc, max(n.updated_at) desc, n.product_id
    limit 1
  ) most
  left join lateral (
    select n.pack_amount, n.pack_unit from public.receipt_name n
    where n.chain = p_chain and n.raw_text = p_text and n.shared and n.product_id = most.product_id and n.pack_amount is not null
    group by n.pack_amount, n.pack_unit
    order by count(*) desc, max(n.updated_at) desc
    limit 1
  ) pack on true
  on conflict (chain, raw_text) do update
  set product_id = excluded.product_id, pack_amount = excluded.pack_amount, pack_unit = excluded.pack_unit
$$;
revoke all on function private.agree_on_name(text, text) from public, anon, authenticated;

-- Saves a receipt a person has checked. The program has validated and cleaned `sent`; money is whole bani (or cents):
--   { request_id?, save_anyway, chain?, country, currency, branch?, date, time?, total,
--     lines: [{ kind, raw_text, key, name?, product_id?, quantity, unit, pack_amount?, pack_unit?, paid, discount,
--               discount_label?, loyalty_card, is_food, pantry, allergens, hides_allergen }] }
-- `key` is raw_text without amounts, for the names; `allergens` are those the text names; `hides_allergen`: the product
-- doesn't have them all, so the match is never everyone's.
-- What everyone gets comes from the photo: `request_id` is its reading (ai_request), and only a chain, a text or a new
-- product's name that is in that answer is shared. A name somebody typed becomes the household's own product.
-- Returns {"result": "saved" | "same" (this id is saved already) | "deleted" (and was deleted) | "exists", "id": …}:
-- "exists" is another receipt from the same chain, day and time with the same total, unless save_anyway.
create function public.save_receipt(p_household_id uuid, p_id uuid, sent jsonb) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  reading jsonb;
  is_demo boolean;
  the_chain text := nullif(btrim(sent ->> 'chain'), '');
  chain_key text := private.normalise_name(the_chain);
  the_date date := (sent ->> 'date')::date;
  the_time time := (sent ->> 'time')::time;
  the_total numeric := (sent ->> 'total')::bigint / 100.0;
  the_shop public.shop;
  bought_at timestamptz;
  other uuid;
  item record;
  product uuid;
  is_read boolean;
  is_common boolean;
  line public.receipt_line;
  shared_lines integer[] := '{}';
  shared_names text[] := '{}';
  a_name text;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if p_id is null or the_date is null or the_total is null
     or jsonb_typeof(sent -> 'lines') is distinct from 'array' then
    raise exception 'a receipt needs an id, a date, a total and lines' using errcode = '22023';
  end if;
  if jsonb_array_length(sent -> 'lines') > 200 then
    raise exception 'at most 200 lines' using errcode = '22023';
  end if;
  if the_date > current_date + 1 then
    raise exception 'a receipt can''t be from the future' using errcode = '22023';
  end if;

  -- One after the other per household, also with ticking the list.
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || p_household_id::text, 0));
  if exists (select 1 from public.receipt r where r.id = p_id and r.household_id = p_household_id) then
    return jsonb_build_object('result', 'same', 'id', p_id);
  end if;
  if exists (select 1 from private.deleted_receipt d where d.id = p_id and d.household_id = p_household_id) then
    return jsonb_build_object('result', 'deleted', 'id', p_id);
  end if;
  if not coalesce((sent ->> 'save_anyway')::boolean, false) then
    select r.id into other
    from public.receipt r left join public.shop s on s.id = r.shop_id
    where r.household_id = p_household_id and r.purchased_on = the_date and r.total = the_total
      and r.currency = sent ->> 'currency'
      and (chain_key is null or s.id is null or private.normalise_name(s.chain) = chain_key)
      and (the_time is null or r.purchased_time is null or r.purchased_time = the_time)
    order by r.created_at, r.id limit 1;
    if found then
      return jsonb_build_object('result', 'exists', 'id', other);
    end if;
  end if;

  select h.is_demo into is_demo from public.household h where h.id = p_household_id;
  if not is_demo then
    select a.answer::jsonb into reading from public.ai_request a
    where a.user_id = auth.uid() and a.id = (sent ->> 'request_id')::uuid and a.household_id = p_household_id;
    -- One receipt at a time changes what is everyone's, so two never make the same product or wait for each other.
    perform pg_advisory_xact_lock(hashtextextended('catalogue', 0));
  end if;

  if chain_key <> '' then
    select * into the_shop from public.shop s
    where private.normalise_name(s.chain) = chain_key and s.country = sent ->> 'country' and s.currency = sent ->> 'currency'
      and (s.household_id is null or s.household_id = p_household_id)
    order by s.household_id is null desc limit 1;
    if not found then
      insert into public.shop (chain, country, currency, household_id)
      values (the_chain, sent ->> 'country', (sent ->> 'currency')::public.currency_code,
        case when coalesce(private.normalise_name(reading #>> '{shop,chain}') = chain_key
                and reading #>> '{shop,country}' = sent ->> 'country' and reading ->> 'currency' = sent ->> 'currency', false)
          then null else p_household_id end)
      returning * into the_shop;
    end if;
  end if;

  insert into public.receipt (id, household_id, shop_id, branch, purchased_on, purchased_time, total, currency)
  values (p_id, p_household_id, the_shop.id, sent ->> 'branch', the_date, the_time, the_total,
    (sent ->> 'currency')::public.currency_code);

  bought_at := least(now(), (the_date + coalesce(the_time, time '12:00')) at time zone 'Europe/Bucharest');
  perform set_config('merinde.pantry_batch', p_id::text, true);

  for item in
    select e.n::integer as n, l.*
    from jsonb_array_elements(sent -> 'lines') with ordinality as e(value, n)
    cross join lateral jsonb_to_record(e.value) as l(
      kind text, raw_text text, key text, name text, product_id uuid, quantity numeric, unit public.measure_unit,
      pack_amount numeric, pack_unit public.measure_unit, paid bigint, discount bigint, discount_label text,
      loyalty_card boolean, is_food boolean, pantry boolean, allergens text[], hides_allergen boolean)
    order by e.n
  loop
    product := null;
    is_read := reading is not null and item.raw_text <> '' and exists (
      select 1 from jsonb_array_elements(reading -> 'lines') r where r ->> 'raw_text' = item.raw_text);

    if item.kind = 'item' then
      if item.product_id is not null then
        select p.id into product from public.product p
        where p.id = item.product_id and (p.household_id is null or p.household_id = p_household_id);
        if not found then
          raise exception 'unknown product' using errcode = '23503';
        end if;
        -- The household's own "Lapte" and everyone's are the same food, and only everyone's can have shared prices.
        select common.id into product
        from (select product as id) chosen
        join public.product own on own.id = chosen.id and own.household_id is not null
        join public.product common on common.household_id is null and own.allergens <@ common.allergens
          and private.normalise_name(common.canonical_name) = private.normalise_name(own.canonical_name)
        order by common.id limit 1;
        if not found then
          product := item.product_id;
        end if;
      elsif btrim(item.name) <> '' then
        product := private.product_named(p_household_id, item.name);
        if product is null then
          insert into public.product (canonical_name, default_unit, category, allergens, household_id)
          values (btrim(item.name), coalesce(item.pack_unit, item.unit), case when not item.is_food then 'non_food' end,
            coalesce(item.allergens, '{}'),
            -- A name for everyone is short and plain, and one the photo gave.
            case when is_read and item.name ~ '^[A-Za-z0-9\u00c0-\u024f\u0370-\u03ff\u0400-\u052f][A-Za-z0-9\u00c0-\u024f\u0370-\u03ff\u0400-\u052f %.,''’&()/+-]{1,59}$'
                and array_length(string_to_array(item.name, ' '), 1) <= 8
                and exists (select 1 from jsonb_array_elements(reading -> 'lines') r
                  where r ->> 'raw_text' = item.raw_text and r ->> 'name' = item.name)
              then null else p_household_id end)
          returning id into product;
        end if;
      end if;
    end if;

    insert into public.receipt_line (
      household_id, receipt_id, line_no, kind, raw_text, name, product_id, quantity, unit, pack_amount, pack_unit,
      paid, discount, discount_label, loyalty_card, is_food
    ) values (
      p_household_id, p_id, item.n, item.kind, item.raw_text, nullif(btrim(item.name), ''), product, item.quantity,
      item.unit, item.pack_amount, item.pack_unit, item.paid / 100.0, item.discount / 100.0, item.discount_label,
      item.loyalty_card, item.is_food
    ) returning * into line;
    continue when product is null;

    -- What everyone gets: read from a photo, with a product everyone has, and hiding none of the allergens it names.
    -- The program compares them for a product_id, where the product's name counts too.
    select is_read and p.household_id is null
      and case when item.product_id is not null then not item.hides_allergen else item.allergens <@ p.allergens end
    into is_common from public.product p where p.id = product;
    if is_common then
      shared_lines := shared_lines || item.n;
    end if;
    if chain_key <> '' and item.key <> '' then
      insert into public.receipt_name as known (household_id, chain, raw_text, product_id, pack_amount, pack_unit, shared, updated_at)
      values (p_household_id, chain_key, item.key, product, item.pack_amount, item.pack_unit,
        is_common and the_shop.household_id is null, clock_timestamp())
      on conflict (household_id, chain, raw_text) do update
      set product_id = excluded.product_id,
        pack_amount = case when known.product_id = excluded.product_id then coalesce(excluded.pack_amount, known.pack_amount) else excluded.pack_amount end,
        pack_unit = case when known.product_id = excluded.product_id then coalesce(excluded.pack_unit, known.pack_unit) else excluded.pack_unit end,
        shared = excluded.shared, updated_at = excluded.updated_at;
      if is_common then
        shared_names := shared_names || item.key;
      end if;
    end if;

    if item.pantry and item.is_food then
      perform private.stock_receipt_line(line, bought_at, the_date, coalesce(item.allergens, '{}'));
    end if;
  end loop;

  perform set_config('merinde.pantry_batch', '', true);
  -- A household that changed its mind takes its vote back only by giving another: the last answer stays.
  foreach a_name in array shared_names loop
    perform private.agree_on_name(chain_key, a_name);
  end loop;
  perform private.share_prices(p_id, shared_lines);
  return jsonb_build_object('result', 'saved', 'id', p_id);
end;
$$;

comment on function public.save_receipt(uuid, uuid, jsonb) is
  'Saves a checked receipt with its pantry items, names and shared prices, all or nothing. The same id twice changes nothing.';
revoke all on function public.save_receipt(uuid, uuid, jsonb) from public, anon;
grant execute on function public.save_receipt(uuid, uuid, jsonb) to authenticated;

-- Deletes a receipt. With p_undo also what it put in the pantry, as far as it is still there: what was ticked on the
-- list stays. The prices it gave stay too: nothing says any more which they were. False when there is no such receipt.
create function public.delete_receipt(p_id uuid, p_undo boolean) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  home uuid;
  refilled jsonb;
begin
  select r.household_id into home from public.receipt r
  where r.id = p_id and r.household_id in (select private.user_household_ids());
  if not found then
    return false;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || home::text, 0));

  if p_undo then
    -- undo_pantry_changes() goes by the batch alone, and here no access rule holds it back.
    if exists (select 1 from public.pantry_event e where e.batch_id = p_id and e.household_id <> home) then
      raise exception 'not this household''s changes' using errcode = '42501';
    end if;
    select jsonb_agg(jsonb_build_object('item', e.pantry_item_id, 'level', e.level_before,
      'before', e.stocked_at_before, 'bought', e.occurred_at)) into refilled
    from public.pantry_event e
    where e.batch_id = p_id and e.level_before <> 'have';
    perform public.undo_pantry_changes(p_id);
    -- As old as it was, so an estimated date doesn't stay too late.
    update public.pantry_item i
    set stocked_at = r.before, expires_on = case when i.expiry_estimated then null else i.expires_on end
    from jsonb_to_recordset(refilled) as r(item uuid, level text, before timestamptz, bought timestamptz)
    where i.id = r.item and i.level = r.level and i.stocked_at = r.bought;
  end if;

  delete from public.receipt r where r.id = p_id and r.household_id = home;
  if not found then
    return false; -- somebody else was first
  end if;
  insert into private.deleted_receipt (household_id, id) values (home, p_id) on conflict do nothing;
  return true;
end;
$$;
revoke all on function public.delete_receipt(uuid, boolean) from public, anon;
grant execute on function public.delete_receipt(uuid, boolean) to authenticated;

-- Products with `query` in their name, ignoring case and diacritics: first those that start with it, then those with a
-- word that does. Security definer for the index, like match_products().
create function public.search_products(query text, at_most integer)
returns table (id uuid, canonical_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.canonical_name
  from public.product p, (select private.normalise_name(query) as words) q
  where char_length(q.words) >= 2 and private.normalise_name(p.canonical_name) like '%' || q.words || '%'
    and (p.household_id is null and auth.uid() is not null or p.household_id in (select private.user_household_ids()))
  order by private.normalise_name(p.canonical_name) like q.words || '%' desc,
    private.normalise_name(p.canonical_name) like '% ' || q.words || '%' desc,
    char_length(p.canonical_name), p.canonical_name, p.id
  limit least(at_most, 50)
$$;
revoke all on function public.search_products(text, integer) from public, anon;
grant execute on function public.search_products(text, integer) to authenticated;
