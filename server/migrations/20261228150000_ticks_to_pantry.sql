-- What is ticked on the shopping list goes to the pantry, once (issue #14).

alter table public.shopping_list_item
  -- The pantry item its tick made, to take back when it is unticked.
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

-- Puts a list item that was just ticked in the pantry. Null when it isn't food.
create function private.stock_list_item(p_item public.shopping_list_item) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  stocked uuid;
begin
  if p_item.category = 'non_food' then
    return null;
  end if;
  select a.id into stocked from public.add_pantry_items(p_item.household_id, jsonb_build_array(jsonb_build_object(
    'name', left(btrim(p_item.name), 80), 'product_id', p_item.product_id,
    'quantity', p_item.quantity, 'unit', p_item.unit
  ))) a;
  update public.pantry_event e set shopping_list_item_id = p_item.id
  where e.pantry_item_id = stocked and e.reason = 'bought';
  return stocked;
end;
$$;

-- Takes back what a tick put in the pantry, as far as it is still there. Food nobody touched goes without
-- a trace. If some was used, that stays used: only the rest goes, as a correction, never more than the
-- tick brought. Once a receipt proves the purchase, the food stays. Returns the item that stays, so
-- ticking again doesn't add it twice.
create function private.unstock_list_item(p_item public.shopping_list_item) returns uuid
language plpgsql
set search_path = ''
as $$
declare
  item public.pantry_item;
  bought public.pantry_event;
  brought numeric;
begin
  select * into item from public.pantry_item i where i.id = p_item.pantry_item_id for update;
  if not found then
    return null;
  end if;
  select * into bought from public.pantry_event e
  where e.pantry_item_id = item.id and e.shopping_list_item_id = p_item.id and e.reason = 'bought';
  if bought.receipt_line_id is not null then
    return item.id;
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

revoke all on function private.stock_list_item(public.shopping_list_item) from public, anon, authenticated;
revoke all on function private.unstock_list_item(public.shopping_list_item) from public, anon, authenticated;

-- As before (20261228140000), and what changes from unticked to ticked goes to the pantry, and back. A
-- tick that arrives twice, or for an item someone ticked already, changes nothing, so it adds nothing.
create or replace function public.tick_shopping_items(p_household_id uuid, ticks jsonb, p_sent_at timestamptz)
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
      if tick.checked and not item.checked then
        item.pantry_item_id := coalesce(item.pantry_item_id, private.stock_list_item(item));
      elsif item.checked and not tick.checked then
        item.pantry_item_id := private.unstock_list_item(item);
      end if;
      update public.shopping_list_item i
      set checked = tick.checked, tick_changed_at = tick.made_at, pantry_item_id = item.pantry_item_id,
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
