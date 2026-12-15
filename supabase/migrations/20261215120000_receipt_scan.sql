-- Receipt scanning (#16): what the receipt-parse and receipt-save edge functions need from the database.
-- All three functions are for the backend only (service role); the app reaches them through the edge functions.

-- Products a receipt line might be, for the AI to pick from: the best-known shared ones first (most aliases).
-- Household-private products (product.household_id) are never offered: the names would reach another household's scan.
create function public.receipt_candidates(max_rows integer default 300)
returns table (id uuid, canonical_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id, p.canonical_name
  from public.product p
  left join (
    select a.product_id, count(*) as aliases from public.product_alias a group by a.product_id
  ) c on c.product_id = p.id
  where p.household_id is null
  order by coalesce(c.aliases, 0) desc, p.created_at desc
  limit greatest(least(coalesce(max_rows, 300), 1000), 0)
$$;

-- Known aliases at a shop chain. Aliases are stored under the chain in lower case, trimmed, so
-- "Lidl" and "LIDL" share them whatever the shop row's spelling.
-- keys: normalised receipt texts, as the backend saved them.
create function public.match_receipt_aliases(chain_name text, keys text[])
returns table (raw_text text, product_id uuid, canonical_name text)
language sql
stable
security definer
set search_path = ''
as $$
  select a.raw_text, a.product_id, p.canonical_name
  from public.product_alias a
  join public.product p on p.id = a.product_id
  where a.chain = lower(btrim(match_receipt_aliases.chain_name))
    and a.raw_text = any (match_receipt_aliases.keys)
    and p.household_id is null
$$;

-- Saves a reviewed receipt in one transaction: the shop, new products, the receipt and its lines, the pantry
-- (an item and a 'bought' event per food line), corrections as shared aliases, and anonymous price observations.
--
-- receipt: {
--   id?, photo_path?, purchased_on, total, currency,
--   shop: {chain, branch, country},
--   lines: [{
--     raw_text, quantity, unit, unit_price, discount, loyalty_card_needed,
--     is_food, product_id | new_product_name, alias_key (set when the user fixed the match),
--     stock: {quantity, unit} (what goes in the pantry),
--     price: {price_paid, regular_price, unit_price, price_unit} (null when there is nothing to record)
--   }]
-- }
-- Only food lines reach the pantry, the catalogue, aliases and prices; the others are spending only.
-- A new product is private to the household; aliases and prices are written only for shared products.
-- Returns {receipt_id, pantry_items, aliases, prices}. Errors: 42501 not a member, 23505 receipt id already
-- saved (a retry), 22023 unusable input.
create function public.save_receipt(household uuid, saved_by uuid, receipt jsonb) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  receipt_id uuid := coalesce((receipt ->> 'id')::uuid, gen_random_uuid());
  shop_in jsonb := receipt -> 'shop';
  chain_in text := nullif(btrim(shop_in ->> 'chain'), '');
  branch_in text := nullif(btrim(shop_in ->> 'branch'), '');
  country_in text := coalesce(nullif(btrim(shop_in ->> 'country'), ''), 'RO');
  currency_in text := coalesce(nullif(receipt ->> 'currency', ''), 'RON');
  the_shop public.shop;
  demo boolean;
  product_owner uuid;
  shared boolean;
  -- New catalogue rows get the day, not the moment: a transaction's now() would let anyone group the
  -- products one receipt added, and join their prices to rebuild the basket (see the price_observation notes).
  today timestamptz := date_trunc('day', now());
  line jsonb;
  line_no integer := 0;
  product uuid;
  item uuid;
  stock jsonb;
  prices jsonb := '[]';
  pantry_added integer := 0;
  aliases_saved integer := 0;
  prices_added integer := 0;
begin
  if not exists (
    select 1 from public.member m where m.household_id = save_receipt.household and m.user_id = saved_by
  ) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  select h.is_demo into demo from public.household h where h.id = save_receipt.household;
  if chain_in is null or (receipt ->> 'purchased_on') is null then
    raise exception 'the receipt needs a shop and a date' using errcode = '22023';
  end if;
  if jsonb_typeof(receipt -> 'lines') <> 'array' then
    raise exception 'lines must be a JSON array' using errcode = '22023';
  end if;

  -- The shop: one row per chain and branch, the chain compared without regard to case.
  select s.* into the_shop from public.shop s
  where lower(s.chain) = lower(chain_in)
    and lower(s.branch) is not distinct from lower(branch_in)
    and s.country = country_in;
  if not found then
    insert into public.shop (chain, branch, country, currency, created_at)
    values (chain_in, branch_in, country_in, currency_in, today)
    on conflict (chain, branch, country) do update set chain = public.shop.chain
    returning * into the_shop;
  end if;
  if the_shop.currency <> currency_in then
    raise exception 'the receipt is in %, but this shop sells in %', currency_in, the_shop.currency
      using errcode = '22023';
  end if;

  insert into public.receipt (id, household_id, shop_id, purchased_on, total, currency, photo_path, created_by)
  values (
    receipt_id, save_receipt.household, the_shop.id, (receipt ->> 'purchased_on')::date,
    (receipt ->> 'total')::numeric, currency_in, nullif(receipt ->> 'photo_path', ''), saved_by
  );

  for line in select * from jsonb_array_elements(receipt -> 'lines') loop
    line_no := line_no + 1;
    product := null;

    if coalesce((line ->> 'is_food')::boolean, false) then
      product := (line ->> 'product_id')::uuid;
      shared := true;
      if product is not null then
        -- The shared catalogue or this household's own private products; never another household's.
        select p.household_id into product_owner from public.product p
        where p.id = product and (p.household_id is null or p.household_id = save_receipt.household);
        if not found then
          raise exception 'unknown product' using errcode = '23503';
        end if;
        shared := product_owner is null;
      elsif nullif(btrim(line ->> 'new_product_name'), '') is not null then
        -- The name was typed or edited by a member, and the shared catalogue never holds raw member input
        -- (decision 0005). It matches a shared product with the same name, or this household's own
        -- product, or becomes a new product private to the household; the backend can promote it later.
        select p.id, p.household_id into product, product_owner from public.product p
        where lower(p.canonical_name) = lower(btrim(line ->> 'new_product_name'))
          and (p.household_id is null or p.household_id = save_receipt.household)
        order by (p.household_id is null) desc, p.created_at, p.id
        limit 1;
        if not found then
          insert into public.product (canonical_name, default_unit, household_id, created_at)
          values (
            btrim(line ->> 'new_product_name'),
            coalesce(line -> 'stock' ->> 'unit', line ->> 'unit', 'pc')::public.measure_unit,
            save_receipt.household,
            today
          )
          returning id, household_id into product, product_owner;
        end if;
        shared := product_owner is null;
      end if;
    end if;

    insert into public.receipt_line (
      household_id, receipt_id, line_no, raw_text, product_id, quantity, unit, unit_price, discount,
      loyalty_card_discount
    ) values (
      save_receipt.household, receipt_id, line_no, line ->> 'raw_text', product,
      coalesce((line ->> 'quantity')::numeric, 1), coalesce(line ->> 'unit', 'pc')::public.measure_unit,
      (line ->> 'unit_price')::numeric, coalesce((line ->> 'discount')::numeric, 0),
      coalesce((line ->> 'loyalty_card_needed')::boolean, false)
    );

    continue when product is null;

    stock := line -> 'stock';
    if stock is not null and jsonb_typeof(stock) = 'object' then
      insert into public.pantry_item (household_id, product_id, quantity, unit)
      values (
        save_receipt.household, product, (stock ->> 'quantity')::numeric, (stock ->> 'unit')::public.measure_unit
      )
      returning id into item;
      insert into public.pantry_event (household_id, pantry_item_id, product_id, change, unit, reason, user_id)
      values (
        save_receipt.household, item, product, (stock ->> 'quantity')::numeric,
        (stock ->> 'unit')::public.measure_unit, 'bought', saved_by
      );
      pantry_added := pantry_added + 1;
    end if;

    -- A fix made on the review screen teaches everyone; the last fix wins.
    -- A demo household's fixes stay its own: anyone can open the demo, and aliases are shared.
    -- (A household-private product has no business in shared aliases or pooled prices.)
    if nullif(line ->> 'alias_key', '') is not null and not demo and shared then
      insert into public.product_alias (chain, raw_text, product_id, created_at)
      values (lower(btrim(the_shop.chain)), line ->> 'alias_key', product, today)
      on conflict (chain, raw_text) do update set product_id = excluded.product_id;
      aliases_saved := aliases_saved + 1;
    end if;

    if shared and line -> 'price' is not null and jsonb_typeof(line -> 'price') = 'object' then
      prices := prices || jsonb_build_array((line -> 'price') || jsonb_build_object(
        'product_id', product, 'loyalty_card_needed', coalesce((line ->> 'loyalty_card_needed')::boolean, false)
      ));
    end if;
  end loop;

  if jsonb_array_length(prices) > 0 then
    prices_added := public.record_price_observations(receipt_id, prices);
  end if;

  return jsonb_build_object(
    'receipt_id', receipt_id, 'pantry_items', pantry_added, 'aliases', aliases_saved, 'prices', prices_added
  );
end;
$$;

-- The catalogue is read column by column, like price_observation: rows added by one receipt share an xmin and
-- sit next to each other by ctid, which would group them. Add new columns to these lists.
revoke select on public.product, public.shop, public.product_alias from authenticated;
grant select (
  id, canonical_name, category, default_unit, barcode, nutrition, allergens, created_at, household_id
)
  on public.product to authenticated;
grant select (id, chain, branch, country, currency, created_at) on public.shop to authenticated;
grant select (id, chain, raw_text, product_id, created_at) on public.product_alias to authenticated;

revoke all on function
  public.receipt_candidates(integer),
  public.match_receipt_aliases(text, text[]),
  public.save_receipt(uuid, uuid, jsonb)
  from public, anon, authenticated;
grant execute on function
  public.receipt_candidates(integer),
  public.match_receipt_aliases(text, text[]),
  public.save_receipt(uuid, uuid, jsonb)
  to service_role;
