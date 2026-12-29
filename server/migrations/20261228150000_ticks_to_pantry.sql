-- Ticking the shopping list, also without signal (issues #29 and #36), and what is ticked goes to the pantry,
-- once (issue #14).

alter table public.shopping_list_item
  -- The last tick by the clock of the phone that made it, and that phone's session. See tick_shopping_items().
  add column tick_at timestamptz,
  add column tick_session_id uuid,
  -- The pantry item its tick made or refilled, to take back when it is unticked.
  add column pantry_item_id uuid,
  add foreign key (pantry_item_id, household_id)
    references public.pantry_item (id, household_id) on delete set null (pantry_item_id);

create index on public.shopping_list_item (pantry_item_id) where pantry_item_id is not null;

alter table public.receipt_line add unique (id, household_id);

alter table public.pantry_event
  -- Bought by ticking this list item. No foreign key: the list is cleared after shopping, the event stays.
  add column shopping_list_item_id uuid,
  -- The receipt line that turned out to be this purchase (issue #16).
  add column receipt_line_id uuid,
  add foreign key (receipt_line_id, household_id)
    references public.receipt_line (id, household_id) on delete set null (receipt_line_id);

create index on public.pantry_event (receipt_line_id) where receipt_line_id is not null;
-- What a receipt can still be matched to.
create index pantry_event_ticked_idx on public.pantry_event (household_id, occurred_at)
  where shopping_list_item_id is not null and receipt_line_id is null;

comment on column public.pantry_event.shopping_list_item_id is
  'Bought by ticking this list item, which may be gone. A receipt line for the same food must not add it again: set receipt_line_id instead.';

-- Puts a list item that was ticked at p_made_at in the pantry. Null when it isn't food. Without an amount,
-- food the household tracks by level is refilled instead of standing there twice.
create function private.stock_list_item(p_item public.shopping_list_item, p_made_at timestamptz) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  stocked uuid;
  staple public.pantry_item;
  item_name text := left(btrim(p_item.name), 80);
begin
  if p_item.category = 'non_food' then -- also when is_food says so
    return null;
  end if;

  if p_item.quantity is null then
    select * into staple from public.pantry_item i
    where i.household_id = p_item.household_id and i.level is not null
      and i.product_id = coalesce(p_item.product_id, private.product_named(p_item.household_id, item_name))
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

-- Takes back what a tick put in the pantry, as far as it is still there. Food nobody touched goes without
-- a trace, and a refilled level goes back to what it was. If some was used, that stays used: only the rest
-- goes, as a correction, never more than the tick brought. Once a receipt proves the purchase, the food
-- stays. Returns the item that stays, so ticking again doesn't add it twice.
create function private.unstock_list_item(p_item public.shopping_list_item) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  item public.pantry_item;
  bought public.pantry_event;
  other uuid;
  brought numeric;
begin
  select * into item from public.pantry_item i where i.id = p_item.pantry_item_id for update;
  if not found then
    return null;
  end if;
  select * into bought from public.pantry_event e
  where e.pantry_item_id = item.id and e.shopping_list_item_id = p_item.id and e.reason = 'bought'
  order by e.occurred_at desc limit 1;
  if bought.receipt_line_id is not null then
    return item.id;
  end if;

  -- Another list item that is still ticked brought the same food, so it stays. What was there before the two is now
  -- what was there before the other: nothing, if this one made the item. So the last one to be unticked takes it back.
  select l.id into other from public.shopping_list_item l
  where l.pantry_item_id = item.id and l.id <> p_item.id and l.checked
  order by l.tick_changed_at, l.id limit 1;
  if found then
    delete from public.pantry_event e where e.id = bought.id;
    if bought.id is not null and bought.level_before is distinct from 'have' then
      update public.pantry_event e
      set level_before = bought.level_before, stocked_at_before = bought.stocked_at_before
      where e.pantry_item_id = item.id and e.shopping_list_item_id = other and e.reason = 'bought'
        and (e.level_before = 'have' or e.level_before is not null and bought.level_before is null);
    end if;
    return null;
  end if;

  if bought.level_before is not null then
    delete from public.pantry_event e where e.id = bought.id;
    if item.level = bought.level and bought.level_before <> bought.level then
      update public.pantry_item i
      set level = bought.level_before, stocked_at = bought.stocked_at_before,
          expires_on = case when i.expiry_estimated then null else i.expires_on end
      where i.id = item.id;
    end if;
    return null;
  end if;

  if not exists (select 1 from public.pantry_event e where e.pantry_item_id = item.id and e.id is distinct from bought.id)
     and (item.quantity, item.unit, item.level) is not distinct from (bought.change, bought.unit, bought.level) then
    delete from public.pantry_event e where e.id = bought.id;
    delete from public.pantry_item i where i.id = item.id;
    return null;
  end if;

  if item.level is not null then
    if item.level <> 'out' then
      update public.pantry_item i set level = 'out' where i.id = item.id;
      insert into public.pantry_event (household_id, pantry_item_id, product_id, level, reason, level_before)
      values (item.household_id, item.id, item.product_id, 'out', 'corrected', item.level);
    end if;
  elsif item.quantity > 0 then
    -- Without an amount to compare, the tick brought all of it.
    brought := least(item.quantity, coalesce(private.convert_amount(bought.change, bought.unit, item.unit), item.quantity));
    update public.pantry_item i set quantity = item.quantity - brought where i.id = item.id;
    insert into public.pantry_event
      (household_id, pantry_item_id, product_id, change, unit, reason, quantity_before, unit_before)
    values (item.household_id, item.id, item.product_id, -brought, item.unit, 'corrected', item.quantity, item.unit);
  end if;
  return null;
end;
$$;

revoke all on function private.stock_list_item(public.shopping_list_item, timestamptz) from public, anon, authenticated;
revoke all on function private.unstock_list_item(public.shopping_list_item) from public, anon, authenticated;

-- `ticks` is a JSON array of at most 200 { item_id, checked, at }, `at` being when the person tapped by
-- the phone's clock, and `p_sent_at` the same clock now. Only the time between the two counts, so a phone
-- whose clock is wrong can't win or lose by it; a tap can't be in the future or older than 30 days.
-- That time still has the sending in it, which is never twice the same. So two taps on one phone (`p_session_id`)
-- are compared by its own clock, as long as nobody has set that clock in between.
-- Per item the last tap wins, whoever's and whenever it arrives. What changes from unticked to ticked goes
-- to the pantry, and back. Sending the same ticks again, or ticking what someone ticked already, changes
-- nothing, so it adds nothing.
-- Returns a row per tick, `n` being its place from 1:
--   saved     the item is now as asked
--   outdated  somebody changed it later, and that stays
--   gone      the item isn't on the list any more
--   refused   this tick can't be used, now or later. It doesn't hold up the others
create function public.tick_shopping_items(p_household_id uuid, ticks jsonb, p_sent_at timestamptz, p_session_id uuid default null)
returns table (n integer, item_id uuid, result text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  tick record;
  item public.shopping_list_item;
  made_at timestamptz;
  is_older boolean;
  outcome text;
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
  if p_sent_at is null then
    raise exception 'say when the ticks are sent' using errcode = '22023';
  end if;

  -- One after the other per household, also with add_to_shopping_list().
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || p_household_id::text, 0));

  for tick in
    select e.n::integer as n, t.item_id, t.checked, t.at
    from jsonb_array_elements(ticks) with ordinality as e(value, n)
    cross join lateral jsonb_to_record(e.value) as t(item_id uuid, checked boolean, at timestamptz)
    order by t.at, e.n
  loop
    if tick.item_id is null or tick.checked is null or tick.at is null then
      return query select tick.n, tick.item_id, 'refused';
      continue;
    end if;
    select * into item from public.shopping_list_item i
    where i.id = tick.item_id and i.household_id = p_household_id for update;
    if not found then
      return query select tick.n, tick.item_id, 'gone';
      continue;
    end if;

    made_at := now() - least(greatest(p_sent_at - tick.at, interval '0'), interval '30 days');
    is_older := made_at < item.tick_changed_at;
    if p_session_id = item.tick_session_id
       -- How far the phone's clock is from ours, now and then. More than sending can take: it was set.
       and abs(extract(epoch from (made_at - tick.at) - (item.tick_changed_at - item.tick_at))) < 120 then
      is_older := tick.at < item.tick_at;
    end if;
    if is_older then
      return query select tick.n, tick.item_id, case when item.checked = tick.checked then 'saved' else 'outdated' end;
      continue;
    end if;

    begin
      if tick.checked and not item.checked then
        item.pantry_item_id := coalesce(item.pantry_item_id, private.stock_list_item(item, made_at));
      elsif item.checked and not tick.checked then
        item.pantry_item_id := private.unstock_list_item(item);
      end if;
      update public.shopping_list_item i
      set checked = tick.checked, tick_changed_at = made_at, tick_at = tick.at, tick_session_id = p_session_id,
          pantry_item_id = item.pantry_item_id,
          -- Two people ticking the same item: the first one has it.
          checked_by = case when item.checked then item.checked_by else auth.uid() end,
          checked_at = case when item.checked then item.checked_at else made_at end
      where i.id = item.id;
      outcome := 'saved';
    exception when data_exception or integrity_constraint_violation then
      -- Only what will fail every time. Anything else, such as a deadlock, fails the request, to be sent again.
      outcome := 'refused';
    end;
    return query select tick.n, tick.item_id, outcome;
  end loop;
end;
$$;

comment on function public.tick_shopping_items(uuid, jsonb, timestamptz, uuid) is
  'Ticks and unticks list items, and puts what is ticked in the pantry. Per item the last change wins by when it was made. Safe to send twice.';

revoke all on function public.tick_shopping_items(uuid, jsonb, timestamptz, uuid) from public, anon;
grant execute on function public.tick_shopping_items(uuid, jsonb, timestamptz, uuid) to authenticated, service_role;
