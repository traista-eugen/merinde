-- Pantry quantities and expiry dates (issue #9).
--   category_shelf_life  typical days a product category keeps; the backend writes it, everyone reads it.
--   set_pantry_expiry()  trigger: a pantry item with no expiry gets an estimate from its product's
--                        category (marked expiry_estimated); a date changed by hand is no longer an estimate.
--   edit_pantry_item()   the Item screen's quantity and expiry edits, with a 'corrected' stock event.
-- The AI estimate from pantry-parse still wins when it is sent; this covers every other way an item
-- gets in (list ticks, receipts, barcodes) and the cases where the model gave no date.

create table public.category_shelf_life (
  category text primary key check (btrim(category) <> ''),
  days integer not null check (days > 0)
);

comment on table public.category_shelf_life is
  'Typical days a food keeps as people buy and store it (chilled foods unopened, in the fridge). Matches product.category; a category without a row gets no estimate. Written by the backend only.';

insert into public.category_shelf_life (category, days) values
  ('fish_fresh', 2),
  ('meat_fresh', 3),
  ('bread', 4),
  ('leftovers', 3),
  ('dairy_fresh', 7),
  ('cheese_soft', 7),
  ('vegetables_fresh', 7),
  ('fruit_fresh', 7),
  ('eggs', 28),
  ('cheese_hard', 28),
  ('vegetables_root', 42),
  ('frozen', 120),
  ('snacks', 180),
  ('dry_goods', 365),
  ('drinks', 365),
  ('oils_condiments', 365),
  ('coffee_tea', 365),
  ('canned', 540),
  ('spices', 730);

alter table public.category_shelf_life enable row level security;
create policy "Signed-in users read shelf lives" on public.category_shelf_life
  for select to authenticated using ((select auth.uid()) is not null);
grant select on public.category_shelf_life to authenticated;
grant all on public.category_shelf_life to service_role;

-- The estimated expiry for a product bought on `from_date`: null when its category is unknown.
create function private.estimate_expiry(p_product_id uuid, p_from date) returns date
language sql
stable
security definer
set search_path = ''
as $$
  select p_from + s.days
  from public.product p
  join public.category_shelf_life s on s.category = p.category
  where p.id = p_product_id
$$;

revoke all on function private.estimate_expiry(uuid, date) from public, anon;
grant execute on function private.estimate_expiry(uuid, date) to service_role;

-- Food that ran out and is there again was bought again; `created_at` stays the row's own.
alter table public.pantry_item add column stocked_at timestamptz not null default now();

comment on column public.pantry_item.stocked_at is
  'When this food was bought, as far as we know. The estimated expiry counts from it.';

create function private.is_out(p_quantity numeric, p_level text) returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_quantity = 0, p_level = 'out')
$$;

revoke all on function private.is_out(numeric, text) from public, anon;
grant execute on function private.is_out(numeric, text) to authenticated, service_role;

-- Keeps expires_on and expiry_estimated honest, whoever writes the row:
--   no date            -> estimate from the category and mark it; no category means no date, no mark
--   date changed       -> now a stated date, unless the writer flips the flag itself (false to true)
--   mark without date  -> cleared (an estimate needs a date)
-- The estimate counts from the day the food was bought (stocked_at, in UTC), not from today, so
-- clearing the date of an item bought days ago can't push a spoiled item's date into the future.
-- UTC can be a day behind a phone in Romania just after midnight, which errs on the early side.
create function private.set_pantry_expiry() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.expires_on is null then
    new.expires_on := private.estimate_expiry(new.product_id, (new.stocked_at at time zone 'UTC')::date);
    new.expiry_estimated := new.expires_on is not null;
  elsif tg_op = 'UPDATE'
        and new.expires_on is distinct from old.expires_on
        and new.expiry_estimated is not distinct from old.expiry_estimated then
    new.expiry_estimated := false;
  end if;
  return new;
end;
$$;

create trigger set_pantry_expiry before insert or update on public.pantry_item
  for each row execute function private.set_pantry_expiry();

-- What there was before a change: it tells a difference in `change` from a new amount after a change
-- of unit. Null when the item was just added.
alter table public.pantry_event
  add column quantity_before numeric(12, 3),
  add column unit_before public.measure_unit,
  add column level_before text check (level_before in ('have', 'low', 'out')),
  -- Only when a list tick refilled an item, so unticking can put the estimate back.
  add column stocked_at_before timestamptz;

-- Edits one pantry item by hand. `changes` is a JSON object; a key that is present is set:
--   quantity   number >= 0; the item is tracked by amount (with `unit`, else its current or the
--              product's default unit)
--   unit       g, kg, ml, l or pc
--   level      have, low or out: the item is tracked roughly, with no amount; not together with
--              quantity or unit
--   expires_on a date, which is then a stated date and not an estimate; null clears it, and the
--              category's estimate comes back if the product has one
-- Whether an item that is out ran out a while ago. When it is there again, it was bought; before that, someone more
-- likely puts a mistaken "Used up" right, and the food is as old as it was.
create function private.ran_out_long_ago(p_item_id uuid) returns boolean
language sql
stable
set search_path = ''
as $$
  select not exists (
    select 1 from public.pantry_event e
    where e.pantry_item_id = p_item_id and e.occurred_at > now() - interval '6 hours')
$$;

revoke all on function private.ran_out_long_ago(uuid) from public, anon;
grant execute on function private.ran_out_long_ago(uuid) to authenticated, service_role;

-- Food that ran out hours ago and is there again counts as bought today, so an estimated date starts again.
-- A change of amount or level adds a 'corrected' event. A change of expiry alone adds none (the
-- history is of stock). Runs as the caller, so row-level security keeps it to their household.
-- Returns the updated row.
create function public.edit_pantry_item(p_item_id uuid, changes jsonb)
returns public.pantry_item
language plpgsql
set search_path = ''
as $$
declare
  old_ public.pantry_item;
  new_ public.pantry_item;
  new_quantity numeric;
  new_unit public.measure_unit;
  new_level text;
  stock_changed boolean;
  is_back boolean;
begin
  if jsonb_typeof(changes) is distinct from 'object' then
    raise exception 'changes must be a JSON object' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_object_keys(changes) as k(key)
    where k.key not in ('quantity', 'unit', 'level', 'expires_on')
  ) then
    raise exception 'unknown change: only quantity, unit, level and expires_on can be edited'
      using errcode = '22023';
  end if;

  -- Before choosing what to change, so a bad value is never dropped next to a good one.
  if changes ? 'quantity' and jsonb_typeof(changes -> 'quantity') <> 'number' then
    raise exception 'quantity must be a number' using errcode = '22023';
  end if;
  if changes ? 'level' and (changes ? 'quantity' or changes ? 'unit') then
    raise exception 'an item has an amount or a level, not both' using errcode = '22023';
  end if;
  if changes ? 'level' and coalesce(changes ->> 'level', '') not in ('have', 'low', 'out') then
    raise exception 'level must be have, low or out' using errcode = '22023';
  end if;

  select * into old_ from public.pantry_item where id = p_item_id for update;
  if not found then
    raise exception 'pantry item not found' using errcode = 'P0002';
  end if;

  new_quantity := old_.quantity;
  new_unit := old_.unit;
  new_level := old_.level;

  if changes ? 'quantity' then
    new_quantity := (changes ->> 'quantity')::numeric;
    if new_quantity < 0 then
      raise exception 'quantity can''t be negative' using errcode = '22023';
    end if;
    new_unit := coalesce(
      nullif(changes ->> 'unit', '')::public.measure_unit,
      old_.unit,
      (select p.default_unit from public.product p where p.id = old_.product_id)
    );
    new_level := null;
  elsif changes ? 'unit' and old_.quantity is not null then
    new_unit := nullif(changes ->> 'unit', '')::public.measure_unit;
    if new_unit is null then
      raise exception 'an amount needs a unit' using errcode = '22023';
    end if;
  elsif changes ? 'level' then
    new_level := changes ->> 'level';
    new_quantity := null;
    new_unit := null;
  elsif changes ? 'unit' then
    raise exception 'a unit needs an existing amount' using errcode = '22023';
  end if;

  is_back := private.is_out(old_.quantity, old_.level) and not private.is_out(new_quantity, new_level)
    and private.ran_out_long_ago(p_item_id);
  update public.pantry_item
  set quantity = new_quantity,
      unit = new_unit,
      level = new_level,
      stocked_at = case when is_back then now() else old_.stocked_at end,
      expires_on = case when changes ? 'expires_on' then nullif(changes ->> 'expires_on', '')::date
                        when is_back and old_.expiry_estimated then null -- the trigger estimates again
                        else old_.expires_on end,
      expiry_estimated = case when changes ? 'expires_on' then false else old_.expiry_estimated end
  where id = p_item_id
  returning * into new_;

  stock_changed := (new_.quantity, new_.unit, new_.level)
    is distinct from (old_.quantity, old_.unit, old_.level);
  if stock_changed then
    insert into public.pantry_event
      (household_id, pantry_item_id, product_id, change, unit, level, reason,
       quantity_before, unit_before, level_before)
    values (
      new_.household_id, new_.id, new_.product_id,
      -- The difference when the amount stays in the same unit, otherwise the new amount itself.
      case when new_.quantity is null then null
           when old_.quantity is not null and old_.unit = new_.unit then new_.quantity - old_.quantity
           else new_.quantity end,
      new_.unit, new_.level, 'corrected',
      old_.quantity, old_.unit, old_.level
    );
  end if;

  return new_;
end;
$$;

comment on function public.edit_pantry_item(uuid, jsonb) is
  'Edits a pantry item''s quantity, unit, level or expiry by hand; a stated expiry is no longer an estimate; stock changes add a corrected event.';

revoke all on function public.edit_pantry_item(uuid, jsonb) from public, anon;
grant execute on function public.edit_pantry_item(uuid, jsonb) to authenticated, service_role;
