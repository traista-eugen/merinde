-- Pantry corrections with a reason, and their Undo (issue #32).
--   change_pantry()        adds, uses up, throws away or corrects several items at once.
--   undo_pantry_changes()  takes one such batch back.
-- Every change writes a pantry_event with its reason, which feeds the waste stats.

-- What a batch did, so Undo can reverse it. The app makes the batch id, so sending the same batch
-- again after a lost answer changes nothing.
alter table public.pantry_event
  -- change_pantry() sets this for its transaction, so add_pantry_items() stamps its events too.
  add column batch_id uuid default nullif(current_setting('merinde.pantry_batch', true), '')::uuid;

create index on public.pantry_event (batch_id) where batch_id is not null;

comment on column public.pantry_event.batch_id is 'Changes made together, which Undo takes back together.';

-- Null when the units measure different things.
create function private.convert_amount(p_amount numeric, p_from public.measure_unit, p_to public.measure_unit)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when p_from = p_to then p_amount
    when (p_from, p_to) in (('kg', 'g'), ('l', 'ml')) then p_amount * 1000
    when (p_from, p_to) in (('g', 'kg'), ('ml', 'l')) then p_amount / 1000
  end
$$;

revoke all on function private.convert_amount(numeric, public.measure_unit, public.measure_unit) from public, anon;
grant execute on function private.convert_amount(numeric, public.measure_unit, public.measure_unit)
  to authenticated, service_role;

-- `changes` is a JSON array of at most 60:
--   { action: "add", ... }                             as in add_pantry_items()
--   { action: "used" | "thrown_away", item_id, quantity?, unit? }
--                                                      that much of it (never more than there is),
--                                                      or all of it without a quantity
--   { action: "cooked", item_id, quantity, unit? }     as used, but it leaves out what it can't
--                                                      subtract from: food tracked roughly, in another
--                                                      kind of unit, or deleted since the recipe was
--                                                      opened. Those are not returned
--   { action: "set", item_id, quantity, unit } or { action: "set", item_id, level }
--                                                      what there is now, as a correction
-- All or nothing. An item can be changed once per batch. Food that is already gone, or already at
-- the new amount, stays as it is and gets no event. Food that ran out hours ago and is there again counts as
-- bought today, so an estimated date starts again. Runs as the caller, under row-level security.
-- Returns the added and changed rows in order.
create function public.change_pantry(p_household_id uuid, p_batch_id uuid, changes jsonb)
returns setof public.pantry_item
language plpgsql
set search_path = ''
as $$
declare
  change_ jsonb;
  action text;
  item public.pantry_item;
  before_ public.pantry_item;
  seen uuid[] := '{}';
  amount numeric;
  is_back boolean;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if p_batch_id is null then
    raise exception 'a batch id is needed' using errcode = '22023';
  end if;
  if jsonb_typeof(changes) is distinct from 'array' then
    raise exception 'changes must be a JSON array' using errcode = '22023';
  end if;
  if jsonb_array_length(changes) > 60 then
    raise exception 'at most 60 changes at a time' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_batch_id::text, 0));
  if exists (select 1 from public.pantry_event e where e.batch_id = p_batch_id) then
    return query
      select i.* from public.pantry_item i
      where i.id in (select e.pantry_item_id from public.pantry_event e where e.batch_id = p_batch_id);
    return;
  end if;

  -- In one order, so two batches with the same items can't block each other.
  perform 1 from public.pantry_item i
  where i.id in (select nullif(c.value ->> 'item_id', '')::uuid from jsonb_array_elements(changes) c)
  order by i.id for update;

  perform set_config('merinde.pantry_batch', p_batch_id::text, true);

  for change_ in select value from jsonb_array_elements(changes) loop
    action := change_ ->> 'action';
    if action = 'add' then
      return query select * from public.add_pantry_items(p_household_id, jsonb_build_array(change_));
      continue;
    end if;
    if action is null or action not in ('used', 'cooked', 'thrown_away', 'set') then
      raise exception 'action must be add, used, cooked, thrown_away or set' using errcode = '22023';
    end if;
    if coalesce(jsonb_typeof(change_ -> 'quantity'), 'null') not in ('number', 'null') then
      raise exception 'quantity must be a number' using errcode = '22023';
    end if;

    select * into item from public.pantry_item i
    where i.id = nullif(change_ ->> 'item_id', '')::uuid and i.household_id = p_household_id;
    if not found then
      continue when action = 'cooked';
      raise exception 'pantry item not found' using errcode = 'P0002';
    end if;
    if item.id = any (seen) then
      raise exception 'an item can be changed once per batch' using errcode = '22023';
    end if;
    seen := seen || item.id;
    before_ := item;
    amount := (change_ ->> 'quantity')::numeric;
    if amount < 0 then
      raise exception 'quantity can''t be negative' using errcode = '22023';
    end if;
    if action = 'cooked' then
      if amount is null then
        raise exception 'cooking needs a quantity' using errcode = '22023';
      end if;
      continue when item.quantity is null;
    end if;

    if action = 'set' then
      if amount is not null then
        item.quantity := amount;
        item.unit := coalesce(nullif(change_ ->> 'unit', '')::public.measure_unit, item.unit);
        item.level := null;
        if item.unit is null then
          raise exception 'an amount needs a unit' using errcode = '22023';
        end if;
      else
        if coalesce(change_ ->> 'level', '') not in ('have', 'low', 'out') then
          raise exception 'an amount or a level is needed' using errcode = '22023';
        end if;
        item.quantity := null;
        item.unit := null;
        item.level := change_ ->> 'level';
      end if;
    elsif amount is null then
      if item.quantity is null then item.level := 'out'; else item.quantity := 0; end if;
    else
      amount := private.convert_amount(
        amount, coalesce(nullif(change_ ->> 'unit', '')::public.measure_unit, item.unit), item.unit
      );
      if amount is null then
        continue when action = 'cooked';
        raise exception 'this amount can''t be taken from this item' using errcode = '22023';
      end if;
      item.quantity := greatest(0, round(item.quantity - amount, 3));
    end if;

    if (item.quantity, item.unit, item.level) is distinct from (before_.quantity, before_.unit, before_.level) then
      is_back := private.is_out(before_.quantity, before_.level) and not private.is_out(item.quantity, item.level)
        and private.ran_out_long_ago(item.id);
      update public.pantry_item i
      set quantity = item.quantity, unit = item.unit, level = item.level,
          stocked_at = case when is_back then now() else i.stocked_at end,
          expires_on = case when is_back and i.expiry_estimated then null else i.expires_on end
      where i.id = item.id
      returning * into item;

      insert into public.pantry_event
        (household_id, pantry_item_id, product_id, change, unit, level, reason,
         quantity_before, unit_before, level_before)
      values (
        item.household_id, item.id, item.product_id,
        -- The difference while the unit is the same, otherwise the new amount itself.
        case when before_.unit = item.unit then item.quantity - before_.quantity else item.quantity end,
        item.unit, item.level, case action when 'set' then 'corrected' else action end,
        before_.quantity, before_.unit, before_.level
      );
    elsif action = 'cooked' then
      continue;
    end if;
    return next item;
  end loop;

  perform set_config('merinde.pantry_batch', '', true);
end;
$$;

comment on function public.change_pantry(uuid, uuid, jsonb) is
  'Adds, uses up, throws away or corrects pantry items, all or nothing, with an event per change. The same batch id twice changes nothing.';

revoke all on function public.change_pantry(uuid, uuid, jsonb) from public, anon;
grant execute on function public.change_pantry(uuid, uuid, jsonb) to authenticated, service_role;

-- Takes a batch back, with its events. What was taken from an amount is added back to what there is
-- now, so what someone else used in the meantime stays used; but an amount someone has corrected since is
-- what there is, and stays. A level or another unit goes back only while nobody has changed it again. Added items go. Returns how many items it put back or removed;
-- 0 the second time.
create function public.undo_pantry_changes(p_batch_id uuid) returns integer
language plpgsql
set search_path = ''
as $$
declare
  event public.pantry_event;
  item public.pantry_item;
  back numeric;
  undone integer := 0;
begin
  perform 1 from public.pantry_item i
  where i.id in (select e.pantry_item_id from public.pantry_event e where e.batch_id = p_batch_id)
  order by i.id for update;

  -- Deleting the events first means only one of two Undos at the same time finds them.
  for event in
    delete from public.pantry_event e
    where e.batch_id = p_batch_id and e.pantry_item_id is not null
    returning e.*
  loop
    if event.reason = 'bought' and event.quantity_before is null and event.level_before is null then
      delete from public.pantry_item i where i.id = event.pantry_item_id;
      undone := undone + 1;
      continue;
    end if;

    select * into item from public.pantry_item i where i.id = event.pantry_item_id;
    continue when not found;

    back := null;
    if event.unit_before = event.unit and item.quantity is not null then
      back := private.convert_amount(-event.change, event.unit, item.unit);
    end if;
    if back is not null then
      continue when exists (
        select 1 from public.pantry_event newer
        where newer.pantry_item_id = item.id and newer.reason = 'corrected' and newer.occurred_at > event.occurred_at
      );
      update public.pantry_item i set quantity = greatest(0, item.quantity + back) where i.id = item.id;
    elsif event.unit_before is distinct from event.unit or event.level is not null then
      continue when (item.quantity, item.unit, item.level) is distinct from (event.change, event.unit, event.level);
      update public.pantry_item i
      set quantity = event.quantity_before, unit = event.unit_before, level = event.level_before
      where i.id = item.id;
    else
      continue;
    end if;
    undone := undone + 1;
  end loop;
  return undone;
end;
$$;

comment on function public.undo_pantry_changes(uuid) is
  'Takes back one change_pantry() batch and its events; amounts are added back to what there is now.';

revoke all on function public.undo_pantry_changes(uuid) from public, anon;
grant execute on function public.undo_pantry_changes(uuid) to authenticated, service_role;
