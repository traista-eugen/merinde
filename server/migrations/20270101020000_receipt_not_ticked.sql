-- Two things the app's review screen needs of a receipt (#16):
--   receipt_line.not_ticked   somebody said "It isn't that one": nothing links this line to food ticked on the list.
--   delete_receipt()          also remembers an id that was never saved, as its receipt may still be on the way.

alter table public.receipt_line add column not_ticked boolean not null default false;
comment on column public.receipt_line.not_ticked is
  'Somebody said that it isn''t what was ticked on the list, before the receipt or after it. So it is more food.';

-- As before, but for the line that isn't what was ticked: marked "-- not_ticked".
create or replace function private.stock_receipt_line(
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
  select e.* into bought from private.open_ticks(p_line.household_id, p_line.receipt_id) e
  where e.id = p_ticked and not p_line.not_ticked; -- not_ticked
  if not found and not p_line.not_ticked then -- not_ticked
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
      -- not_ticked: what the tick brought or refilled is that one, so this is next to it.
      and not (p_line.not_ticked and exists (
        select 1 from private.open_ticks(p_line.household_id, p_line.receipt_id) e
        where e.pantry_item_id = i.id and private.is_near(e.occurred_at, purchased_on)))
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
    where b.household_id = p_item.household_id and b.shopping_list_item_id is null and not l.not_ticked -- not_ticked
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

create or replace function public.save_receipt(p_household_id uuid, p_id uuid, sent jsonb) returns jsonb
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
      of_product text[], hides_allergen boolean, not_ticked boolean) -- not_ticked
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
      paid, discount, discount_label, loyalty_card, is_food, not_ticked
    ) values (
      p_household_id, p_id, item.n, item.kind, item.raw_text, nullif(btrim(item.name), ''), product, item.quantity,
      item.unit, item.pack_amount, item.pack_unit, item.paid / 100.0, item.discount / 100.0, item.discount_label,
      item.loyalty_card, item.is_food, coalesce(item.not_ticked, false) -- not_ticked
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

---------------------------------------------------------------------------------------------------
-- Receipts thrown away before they were saved. Null: it was saved, and then deleted.
alter table private.deleted_receipt add column never_saved_at timestamptz;
create index on private.deleted_receipt (household_id, never_saved_at) where never_saved_at is not null;

-- Deletes a receipt. With p_undo also what it put in the pantry, as far as it is still there. What was ticked on the
-- list stays, before the receipt or after it. The prices it gave stay too: nothing says any more which they were.
-- False when the caller's household has no such receipt, whoever else has. Its id is then remembered for that household
-- alone, so that a phone's save_receipt() that is still on its way brings nothing back: the last 100, for 30 days.
create or replace function public.delete_receipt(p_id uuid, p_undo boolean) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  home uuid;
  saved_at timestamptz;
  bought public.pantry_event;
begin
  select h.id into home from private.user_household_ids() as h(id) limit 1; -- nobody is in two
  if home is null or p_id is null then
    return false;
  end if;
  -- After a save that is running now, if there is one.
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || home::text, 0));
  select r.created_at into saved_at from public.receipt r where r.id = p_id and r.household_id = home;
  if not found then
    insert into private.deleted_receipt (household_id, id, never_saved_at) values (home, p_id, clock_timestamp())
    on conflict do nothing; -- deleted before
    delete from private.deleted_receipt d
    where d.household_id = home and d.never_saved_at is not null and (d.never_saved_at < now() - interval '30 days'
      or d.id not in (
        select k.id from private.deleted_receipt k where k.household_id = home and k.never_saved_at is not null
        order by k.never_saved_at desc, k.id limit 100));
    return false;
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
