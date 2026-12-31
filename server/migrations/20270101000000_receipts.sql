-- Receipts (#16, #40, #41; decision 0014).
--   save_receipt()     one receipt a person has checked: what was spent, the pantry, the names learned and the prices
--                      shared with everyone, all or nothing.
--   delete_receipt()   takes a receipt away, and on request what it put in the pantry.
--   search_products()  finds a product by part of its name, to correct a line.
-- What is shared names a chain, a product, a price and a week. Never a branch, a day, a household or a receipt.
-- No program has written shops, receipts or prices before this. Rows somebody added by hand are kept where they fit.

---------------------------------------------------------------------------------------------------
-- Shops: a chain in a country. The branch tells where somebody lives, so it stays on their receipt.

-- The chains whose name everyone may see, as we spell them. Null for all others: such a name can be a person's
-- ("II Popescu Ana"), so it stays with the household.
create function private.known_chain(name text) returns text
language sql
immutable
set search_path = ''
as $$
  select k.chain from (values
    ('auchan', 'Auchan'), ('my auchan', 'Auchan'), ('myauchan', 'Auchan'), ('annabella', 'Annabella'),
    ('carrefour', 'Carrefour'), ('carrefour express', 'Carrefour Express'), ('carrefour market', 'Carrefour Market'),
    ('cora', 'Cora'), ('dm', 'dm'), ('dm drogerie markt', 'dm'), ('freshful', 'Freshful'), ('kaufland', 'Kaufland'),
    ('la doi pasi', 'La Doi Pași'), ('lidl', 'Lidl'), ('mega image', 'Mega Image'), ('metro', 'Metro'),
    ('penny', 'Penny'), ('penny market', 'Penny'), ('profi', 'Profi'), ('selgros', 'Selgros'),
    ('selgros cash carry', 'Selgros'), ('shop go', 'Shop&Go'), ('supeco', 'Supeco'), ('unicarm', 'Unicarm'),
    ('albert heijn', 'Albert Heijn'), ('aldi', 'Aldi'), ('biedronka', 'Biedronka'), ('billa', 'Billa'),
    ('colruyt', 'Colruyt'), ('conad', 'Conad'), ('coop', 'Coop'), ('delhaize', 'Delhaize'), ('edeka', 'Edeka'),
    ('esselunga', 'Esselunga'), ('hofer', 'Hofer'), ('intermarche', 'Intermarché'), ('jumbo', 'Jumbo'),
    ('leclerc', 'E.Leclerc'), ('e leclerc', 'E.Leclerc'), ('mercadona', 'Mercadona'), ('monoprix', 'Monoprix'),
    ('netto', 'Netto'), ('rewe', 'Rewe'), ('spar', 'Spar'), ('tesco', 'Tesco')
  ) k (key, chain) where k.key = private.normalise_name(name)
$$;
revoke all on function private.known_chain(text) from public, anon;
grant execute on function private.known_chain(text) to authenticated;

-- Two branches of a chain become one shop; the receipts keep their branch.
alter table public.receipt add column branch text check (char_length(branch) <= 80);
update public.receipt r set branch = left(btrim(s.branch), 80) from public.shop s where s.id = r.shop_id and btrim(s.branch) <> '';
create temporary table one_shop on commit drop as
  select id, first_value(id) over (partition by private.normalise_name(chain), country, currency order by created_at, id) as kept
  from public.shop;
update public.receipt r set shop_id = o.kept from one_shop o where o.id = r.shop_id and o.kept <> o.id;
update public.price_observation p set shop_id = o.kept from one_shop o where o.id = p.shop_id and o.kept <> o.id;
delete from public.shop s using one_shop o where o.id = s.id and o.kept <> o.id;

alter table public.shop
  drop constraint shop_chain_branch_country_key,
  drop column branch,
  add column household_id uuid references public.household (id) on delete cascade;
create unique index shop_is_one on public.shop (private.normalise_name(chain), country, currency, household_id)
  nulls not distinct;
create index on public.shop (household_id) where household_id is not null;

comment on column public.shop.household_id is
  'Null for a chain that known_chain() has; set for any other name, which only that household sees.';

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
  -- Whether it counts for everyone: the text came from a photo and hides no allergen. The pack too, only as it was read.
  shared boolean not null default false,
  pack_is_read boolean not null default false,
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
  add column purchased_time time;

alter table public.receipt_line
  add column kind text not null default 'item' check (kind in ('item', 'deposit', 'return')),
  add column name text,
  add column paid numeric(12, 2) not null default 0 check (paid >= 0),
  add column discount_label text,
  add column pack_amount numeric(12, 3) check (pack_amount > 0),
  add column pack_unit public.measure_unit,
  add column is_food boolean not null default true,
  add constraint receipt_line_pack_is_whole check ((pack_amount is null) = (pack_unit is null));
update public.receipt_line set paid = round(greatest(0, unit_price * quantity - discount), 2) where unit_price is not null;
alter table public.receipt_line drop column unit_price;
alter table public.receipt_line rename column loyalty_card_discount to loyalty_card;

comment on column public.receipt_line.kind is 'item, deposit (SGR and the like), or return: money given back, also written as a positive amount.';
comment on column public.receipt_line.paid is 'For the whole line, after its discount.';
comment on column public.receipt_line.pack_amount is
  'What one piece holds. Null: not known, so the line has no price per kg, litre or piece. 1 pc: sold by the piece.';

-- The purchase in the pantry that a line stands for. Two lines can be one: ticked "2 l", and 2 x 1 l on the receipt.
alter table public.pantry_event add unique (id, household_id);
alter table public.receipt_line
  add column pantry_event_id uuid,
  add foreign key (pantry_event_id, household_id)
    references public.pantry_event (id, household_id) on delete set null (pantry_event_id);
create index on public.receipt_line (pantry_event_id) where pantry_event_id is not null;

create index on public.receipt (household_id, purchased_on desc);
create index on public.receipt_line (product_id);

revoke insert, update, delete on public.receipt, public.receipt_line from authenticated;

-- Receipts that were deleted: a phone that sends one again late doesn't bring it back.
create table private.deleted_receipt (
  household_id uuid not null references public.household (id) on delete cascade,
  id uuid not null,
  primary key (household_id, id)
);

-- The receipt a reading was saved as. No foreign key: after that one was deleted, it still doesn't count again.
alter table public.ai_request add column receipt_id uuid;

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
delete from public.price_observation where unit_price not between 0.05 and 5000;
update public.price_observation set observed_on = date_trunc('week', observed_on)::date where extract(isodow from observed_on) <> 1;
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
-- Food ticked on the list that no receipt stands for yet, or only this one.
create function private.open_ticks(p_household_id uuid, p_receipt_id uuid) returns setof public.pantry_event
language sql
stable
set search_path = ''
as $$
  select e.* from public.pantry_event e
  where e.household_id = p_household_id and e.shopping_list_item_id is not null
    and e.reason = 'bought' and e.pantry_item_id is not null
    and (e.receipt_line_id is null
      or exists (select 1 from public.receipt_line l where l.id = e.receipt_line_id and l.receipt_id = p_receipt_id))
$$;
-- Bought together, as far as anybody can tell: from the day before the receipt to two days after.
create function private.is_near(moment timestamptz, purchased_on date) returns boolean
language sql
stable
set search_path = ''
as $$ select moment >= purchased_on - 1 and moment < purchased_on + 3 $$;

-- The one with the product or name of a receipt line. It is in the pantry already.
create function private.ticked_food(p_household_id uuid, p_product_id uuid, p_purchased_on date, p_receipt_id uuid default null)
returns uuid
language sql
stable
set search_path = ''
as $$
  select e.id
  from private.open_ticks(p_household_id, p_receipt_id) e
  join public.product ticked on ticked.id = e.product_id
  join public.product p on p.id = p_product_id
  where private.is_near(e.occurred_at, p_purchased_on)
    and (ticked.id = p.id or private.normalise_name(ticked.canonical_name) = private.normalise_name(p.canonical_name))
  order by e.receipt_line_id is null desc, ticked.id = p.id desc, e.occurred_at, e.id
  limit 1
$$;
revoke all on function private.open_ticks(uuid, uuid), private.is_near(timestamptz, date),
  private.ticked_food(uuid, uuid, date, uuid) from public, anon;
grant execute on function private.open_ticks(uuid, uuid), private.is_near(timestamptz, date),
  private.ticked_food(uuid, uuid, date, uuid) to authenticated;

-- What a line brought: a pack's size counts, also when it is in pieces ("OUA 10BUC").
create function private.line_brings(p_line public.receipt_line) returns table (amount numeric, unit public.measure_unit)
language sql
immutable
set search_path = ''
as $$
  select case when p_line.unit = 'pc' then p_line.quantity * coalesce(p_line.pack_amount, 1) else p_line.quantity end,
    case when p_line.unit = 'pc' then coalesce(p_line.pack_unit, 'pc') else p_line.unit end
$$;
revoke all on function private.line_brings(public.receipt_line) from public, anon, authenticated;

-- Puts one saved line in the pantry, once, and returns the purchase it stands for. Ticked food is there already: what
-- somebody pointed at (`p_ticked`), or what has the same name. Food the household tracks by level is refilled.
-- `named` are the allergens on the receipt, `of_product` those of the line's product, for food that is there as another.
create function private.stock_receipt_line(
  p_line public.receipt_line, bought_at timestamptz, purchased_on date, p_ticked uuid, named text[], of_product text[]
) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  bought public.pantry_event;
  item public.pantry_item;
  brings record;
  extra text[] := named;
begin
  select e.* into bought from private.open_ticks(p_line.household_id, p_line.receipt_id) e where e.id = p_ticked;
  if not found then
    select e.* into bought from public.pantry_event e
    where e.id = private.ticked_food(p_line.household_id, p_line.product_id, purchased_on, p_line.receipt_id);
  end if;
  if found then
    select * into item from public.pantry_item i where i.id = bought.pantry_item_id for update;
    update public.pantry_event e set receipt_line_id = p_line.id where e.id = bought.id and e.receipt_line_id is null;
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
      values (item.household_id, item.id, item.product_id, 'have', 'bought', item.level, item.stocked_at, p_line.id, bought_at)
      returning * into bought;
    else
      select * into brings from private.line_brings(p_line);
      select * into item from public.add_pantry_items(p_line.household_id, jsonb_build_array(jsonb_build_object(
        'product_id', p_line.product_id, 'quantity', brings.amount, 'unit', brings.unit)));
      update public.pantry_item i set stocked_at = bought_at, expires_on = null where i.id = item.id;
      update public.pantry_event e set receipt_line_id = p_line.id, occurred_at = bought_at where e.pantry_item_id = item.id
      returning * into bought;
    end if;
  end if;

  if item.product_id <> p_line.product_id then
    select named || of_product || p.allergens into extra from public.product p where p.id = p_line.product_id;
  end if;
  update public.pantry_item i
  set allergens = array(select distinct a from unnest(i.allergens || extra) a order by a)
  where i.id = item.id and not extra <@ i.allergens;
  return bought.id;
end;
$$;
revoke all on function private.stock_receipt_line(public.receipt_line, timestamptz, date, uuid, text[], text[])
  from public, anon, authenticated;

-- The receipt says how much of the ticked food was bought, all its lines together, as long as nobody touched the food
-- since. A line that says only "1 piece" doesn't change what the list said.
create function private.count_ticked_food(p_receipt_id uuid) returns void
language plpgsql
set search_path = ''
as $$
declare
  ticked public.pantry_event;
  receipt record;
begin
  for ticked in
    select e.* from public.pantry_event e
    where e.shopping_list_item_id is not null
      and e.id in (select l.pantry_event_id from public.receipt_line l where l.receipt_id = p_receipt_id)
  loop
    continue when ticked.level_before is not null or not exists (
      select 1 from public.pantry_item i
      where i.id = ticked.pantry_item_id
        and (i.quantity, i.unit, i.level) is not distinct from (ticked.change, ticked.unit, ticked.level)
        and not exists (select 1 from public.pantry_event e where e.pantry_item_id = i.id and e.id <> ticked.id));

    -- Null when one of the lines measures something else.
    select case when count(*) = count(in_first.amount) then sum(in_first.amount) end as amount, first.unit,
      bool_and(l.unit <> 'pc' or l.pack_unit is not null) as is_known
    into receipt
    from public.receipt_line l
    cross join lateral private.line_brings(l) b
    cross join lateral (
      select (private.line_brings(f)).unit from public.receipt_line f
      where f.receipt_id = p_receipt_id and f.pantry_event_id = ticked.id order by f.line_no limit 1) first
    cross join lateral (select private.convert_amount(b.amount, b.unit, first.unit) as amount) in_first
    where l.receipt_id = p_receipt_id and l.pantry_event_id = ticked.id
    group by first.unit;
    continue when receipt.amount is null
      or ticked.change is not null and not (receipt.is_known and (receipt.unit <> 'pc' or ticked.unit = 'pc'));

    update public.pantry_item i set quantity = receipt.amount, unit = receipt.unit, level = null where i.id = ticked.pantry_item_id;
    update public.pantry_event e set change = receipt.amount, unit = receipt.unit, level = null where e.id = ticked.id;
  end loop;
end;
$$;
revoke all on function private.count_ticked_food(uuid) from public, anon, authenticated;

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
  food_name text := private.normalise_name(coalesce(
    (select p.canonical_name from public.product p where p.id = p_item.product_id), item_name));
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
    join public.product p on p.id = b.product_id
    where b.household_id = p_item.household_id and b.shopping_list_item_id is null
      -- The name too: the household's own product becomes everyone's when a receipt has it.
      and (p.id = food or private.normalise_name(p.canonical_name) = food_name)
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
-- wrong correction doesn't stay, and one household can't change what two others agree on. When nobody says anything any more, it means nothing.
create function private.agree_on_name(p_chain text, p_text text) returns void
language sql
set search_path = ''
as $$
  delete from public.product_alias a where a.chain = p_chain and a.raw_text = p_text and not exists (
    select 1 from public.receipt_name n where n.chain = p_chain and n.raw_text = p_text and n.shared);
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
    where n.chain = p_chain and n.raw_text = p_text and n.shared and n.product_id = most.product_id
      and n.pack_is_read and n.pack_amount is not null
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
--               discount_label?, loyalty_card, is_food, pantry, ticked_id?, allergens, of_product, hides_allergen }] }
-- `key` is raw_text without amounts, for the names; `ticked_id` is the purchase somebody ticked that this line is;
-- `allergens` are those the receipt names, `of_product` those of the chosen product; `hides_allergen`: the product
-- doesn't have all of the receipt's, so the match is never everyone's.
-- What everyone gets comes from the photo. `request_id` is its reading (ai_request), which counts for one receipt, and
-- each of its lines for one line. A name needs the chain and the text as read; a price also the day and all its amounts.
-- A new product is everyone's when it is food with the name that was read, and no other allergens. Everything else stays with the household.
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
  used_lines integer[] := '{}';
  read_line record;
  is_same_chain boolean;
  is_same_receipt boolean;
  is_demo boolean;
  our_chain text := private.known_chain(sent ->> 'chain');
  the_chain text := coalesce(our_chain, nullif(btrim(sent ->> 'chain'), ''));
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
  purchase uuid;
  shared_lines integer[] := '{}';
  is_hiding boolean;
  had_vote boolean;
  has_vote boolean;
  voted_names text[] := '{}';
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
    update public.ai_request a set receipt_id = p_id
    where a.user_id = auth.uid() and a.id = (sent ->> 'request_id')::uuid and a.household_id = p_household_id
      and a.answer is not null and a.receipt_id is null
    returning a.answer::jsonb into reading;
    -- One receipt at a time changes what is everyone's, so two never make the same product or wait for each other.
    perform pg_advisory_xact_lock(hashtextextended('catalogue', 0));
  end if;

  is_same_chain := coalesce(our_chain = private.known_chain(reading #>> '{shop,chain}'), false);
  is_same_receipt := is_same_chain and coalesce(reading ->> 'date' = the_date::text
    and reading ->> 'currency' = sent ->> 'currency' and reading #>> '{shop,country}' = sent ->> 'country', false);

  if chain_key <> '' then
    select * into the_shop from public.shop s
    where private.normalise_name(s.chain) = chain_key and s.country = sent ->> 'country' and s.currency = sent ->> 'currency'
      and s.household_id is not distinct from case when our_chain is null then p_household_id end;
    if not found then
      insert into public.shop (chain, country, currency, household_id)
      values (the_chain, sent ->> 'country', (sent ->> 'currency')::public.currency_code,
        case when our_chain is null then p_household_id end)
      returning * into the_shop;
    end if;
  end if;

  insert into public.receipt (id, household_id, shop_id, branch, purchased_on, purchased_time, total, currency)
  values (p_id, p_household_id, the_shop.id, sent ->> 'branch', the_date, the_time, the_total,
    (sent ->> 'currency')::public.currency_code);

  bought_at := least(now(), (the_date + coalesce(the_time, time '12:00')) at time zone 'Europe/Bucharest');

  for item in
    select e.n::integer as n, l.*
    from jsonb_array_elements(sent -> 'lines') with ordinality as e(value, n)
    cross join lateral jsonb_to_record(e.value) as l(
      kind text, raw_text text, key text, name text, product_id uuid, quantity numeric, unit public.measure_unit,
      pack_amount numeric, pack_unit public.measure_unit, paid bigint, discount bigint, discount_label text,
      loyalty_card boolean, is_food boolean, pantry boolean, ticked_id uuid, allergens text[],
      of_product text[], hides_allergen boolean)
    order by e.n
  loop
    product := null;
    -- The line of the reading it was, of those with this text the one with the same amounts.
    select r.n::integer as n, r.value ->> 'name' as name, (r.value ->> 'is_food')::boolean as is_food,
      array(select jsonb_array_elements_text(coalesce(r.value -> 'allergens', '[]'))) as allergens,
      case when item.pack_amount is null then jsonb_typeof(r.value -> 'pack') is distinct from 'object' else exists (
        -- Not one that only this household said before: that comes back in its next readings.
        select 1 from jsonb_array_elements(coalesce(r.value -> 'shared_packs', '[]')) k
        where (k ->> 'amount')::numeric = item.pack_amount and k ->> 'unit' = item.pack_unit::text) end as has_pack,
      coalesce((r.value ->> 'paid')::bigint = item.paid and (r.value ->> 'discount')::bigint = item.discount
        and (r.value ->> 'loyalty_card')::boolean = item.loyalty_card and r.value ->> 'kind' = item.kind
        and (r.value ->> 'quantity')::numeric = item.quantity and r.value ->> 'unit' = item.unit::text, false) as has_amounts
    into read_line
    from jsonb_array_elements(reading -> 'lines') with ordinality as r(value, n)
    where item.raw_text <> '' and r.value ->> 'raw_text' = item.raw_text and r.n <> all (used_lines)
    order by has_amounts desc, has_pack desc, r.n limit 1;
    is_read := found;
    if is_read then
      used_lines := used_lines || read_line.n;
    end if;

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
            -- One for everyone is of food, with a short and plain name that the photo gave, and no allergen that it didn't:
            -- nobody could take that away again.
            case when is_read and item.is_food and read_line.is_food and item.name = read_line.name
                and item.allergens <@ read_line.allergens
                and item.name ~ '[[:alpha:]]{2}' and item.name ~ '^[A-Za-z0-9\u00c0-\u024f\u0370-\u03ff\u0400-\u052f][A-Za-z0-9\u00c0-\u024f\u0370-\u03ff\u0400-\u052f %.,''’&()/+-]{1,59}$'
                and array_length(string_to_array(item.name, ' '), 1) <= 8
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

    -- What everyone gets: read from a photo, food that everyone has, and hiding none of the allergens it names.
    -- The program compares them for a product_id, where the product's name counts too.
    select case when item.product_id is not null then item.hides_allergen else not item.allergens <@ p.allergens end,
      is_read and is_same_chain and item.is_food and p.household_id is null
    into is_hiding, is_common from public.product p where p.id = product;
    is_common := is_common and not is_hiding;
    if is_common and is_same_receipt and read_line.has_amounts and read_line.has_pack then
      shared_lines := shared_lines || item.n;
    end if;
    if chain_key <> '' and item.key <> '' then
      select n.shared into had_vote from public.receipt_name n
      where n.household_id = p_household_id and n.chain = chain_key and n.raw_text = item.key;
      insert into public.receipt_name as known
        (household_id, chain, raw_text, product_id, pack_amount, pack_unit, shared, pack_is_read, updated_at)
      values (p_household_id, chain_key, item.key, product, item.pack_amount, item.pack_unit, is_common,
        is_common and read_line.has_pack and item.pack_amount is not null, clock_timestamp())
      on conflict (household_id, chain, raw_text) do update
      set product_id = excluded.product_id,
        pack_amount = case when known.product_id = excluded.product_id then coalesce(excluded.pack_amount, known.pack_amount) else excluded.pack_amount end,
        pack_unit = case when known.product_id = excluded.product_id then coalesce(excluded.pack_unit, known.pack_unit) else excluded.pack_unit end,
        -- Saying the same again without a photo doesn't take the vote back, unless it hides an allergen now.
        shared = excluded.shared or known.shared and known.product_id = excluded.product_id and not is_hiding,
        pack_is_read = case when known.product_id = excluded.product_id and (excluded.pack_amount is null
            or (excluded.pack_amount, excluded.pack_unit) = (known.pack_amount, known.pack_unit))
          then excluded.pack_is_read or known.pack_is_read else excluded.pack_is_read end,
        updated_at = excluded.updated_at
      returning known.shared into has_vote;
      if is_common or had_vote and not has_vote then -- given, or taken back
        voted_names := voted_names || item.key;
      end if;
    end if;

    if item.pantry and item.is_food then
      purchase := private.stock_receipt_line(
        line, bought_at, the_date, item.ticked_id, coalesce(item.allergens, '{}'), coalesce(item.of_product, '{}'));
      update public.receipt_line l set pantry_event_id = purchase where l.id = line.id;
    end if;
  end loop;

  perform private.count_ticked_food(p_id);
  foreach a_name in array voted_names loop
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

-- Takes back what a receipt put in the pantry, as unstock_list_item() (20261228150000) does for a tick: food nobody touched
-- goes without a trace, a refilled level goes back to what it was, and of anything else only what is left of this
-- purchase goes, as a correction. `saved_at` is when the receipt was saved.
create function private.take_back_purchase(bought public.pantry_event, saved_at timestamptz) returns void
language plpgsql
set search_path = ''
as $$
declare
  item public.pantry_item;
  other uuid;
  brought numeric;
begin
  select * into item from public.pantry_item i where i.id = bought.pantry_item_id for update;
  if not found then
    return;
  end if;

  -- It was bought again since, so it stays. What was there before the two is now what was there before the other.
  select e.id into other from public.pantry_event e
  left join public.receipt_line l on l.id = e.receipt_line_id
  left join public.receipt r on r.id = l.receipt_id
  where e.pantry_item_id = item.id and e.id <> bought.id and e.reason = 'bought'
    and coalesce(r.created_at, e.occurred_at) > saved_at
  order by coalesce(r.created_at, e.occurred_at), e.id limit 1;
  if found then
    delete from public.pantry_event e where e.id = bought.id;
    update public.pantry_event e set level_before = bought.level_before, stocked_at_before = bought.stocked_at_before
    where e.id = other and e.level_before = 'have' and bought.level_before is distinct from 'have';
    return;
  end if;

  if bought.level_before is not null then
    delete from public.pantry_event e where e.id = bought.id;
    if item.level = bought.level and bought.level_before <> bought.level and not exists (
        select 1 from public.pantry_event e where e.pantry_item_id = item.id and e.reason <> 'bought' and e.occurred_at > saved_at) then
      -- As old as it was, so an estimated date doesn't stay too late.
      update public.pantry_item i
      set level = bought.level_before, stocked_at = bought.stocked_at_before,
          expires_on = case when i.expiry_estimated then null else i.expires_on end
      where i.id = item.id;
    end if;
    return;
  end if;

  if not exists (select 1 from public.pantry_event e where e.pantry_item_id = item.id and e.id <> bought.id)
     and (item.quantity, item.unit, item.level) is not distinct from (bought.change, bought.unit, bought.level) then
    delete from public.pantry_event e where e.id = bought.id;
    delete from public.pantry_item i where i.id = item.id;
  elsif item.level <> 'out' then
    update public.pantry_item i set level = 'out' where i.id = item.id;
    insert into public.pantry_event (household_id, pantry_item_id, product_id, level, reason, level_before)
    values (item.household_id, item.id, item.product_id, 'out', 'corrected', item.level);
  elsif item.quantity > 0 then
    brought := least(item.quantity, coalesce(private.convert_amount(bought.change, bought.unit, item.unit), item.quantity));
    update public.pantry_item i set quantity = item.quantity - brought where i.id = item.id;
    insert into public.pantry_event
      (household_id, pantry_item_id, product_id, change, unit, reason, quantity_before, unit_before)
    values (item.household_id, item.id, item.product_id, -brought, item.unit, 'corrected', item.quantity, item.unit);
  end if;
end;
$$;
revoke all on function private.take_back_purchase(public.pantry_event, timestamptz) from public, anon, authenticated;

-- Deletes a receipt. With p_undo also what it put in the pantry, as far as it is still there. What was ticked on the
-- list stays, before the receipt or after it. The prices it gave stay too: nothing says any more which they were. False
-- when there is no such receipt.
create function public.delete_receipt(p_id uuid, p_undo boolean) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  home uuid;
  saved_at timestamptz;
  bought public.pantry_event;
begin
  select r.household_id into home from public.receipt r
  where r.id = p_id and r.household_id in (select private.user_household_ids());
  if not found then
    return false;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || home::text, 0));
  select r.created_at into saved_at from public.receipt r where r.id = p_id and r.household_id = home;
  if not found then
    return false; -- somebody else was first
  end if;

  if p_undo then
    -- The last line first, so that a level goes back step by step.
    for bought in
      select e.* from public.pantry_event e join public.receipt_line l on l.pantry_event_id = e.id
      where l.receipt_id = p_id and e.shopping_list_item_id is null order by l.line_no desc
    loop
      perform private.take_back_purchase(bought, saved_at);
    end loop;
  end if;

  delete from public.receipt r where r.id = p_id;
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
