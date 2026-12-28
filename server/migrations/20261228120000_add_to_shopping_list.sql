-- Puts foods on the shopping list in one tap (issues #33 and #7), without listing anything twice.

alter table public.shopping_list_item add column is_food boolean;

comment on column public.shopping_list_item.is_food is
  'What pantry-parse said; null when nobody did, and then the words in the name decide. What isn''t food never goes to the pantry.';

-- `items` is a JSON array of at most 60 { name, product_id?, quantity?, unit?, is_food? }. A food that is on the
-- list already (same product or name, not ticked) stays one row; its amount only goes up, to what is
-- needed now. Runs as the caller, under row-level security.
-- Returns the rows it added or raised, with the amount each has now and had before, for Undo.
create function public.add_to_shopping_list(p_household_id uuid, items jsonb)
returns table (
  id uuid, added boolean, quantity numeric, previous_quantity numeric, previous_unit public.measure_unit
)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  item jsonb;
  item_name text;
  item_key text;
  item_product uuid;
  item_quantity numeric;
  item_unit public.measure_unit;
  item_is_food boolean;
  row_ public.shopping_list_item;
  raised public.shopping_list_item;
  needed numeric;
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

  -- Two people tapping at once don't add the same food twice.
  perform pg_advisory_xact_lock(hashtextextended('shopping_list ' || p_household_id::text, 0));

  for item in select value from jsonb_array_elements(items) loop
    item_name := btrim(item ->> 'name');
    if item_name is null or item_name = '' or char_length(item_name) > 80 then
      raise exception 'every item needs a name of 1 to 80 characters' using errcode = '22023';
    end if;
    item_key := private.normalise_name(item_name);
    item_product := nullif(item ->> 'product_id', '')::uuid;
    -- Row-level security hides another household's products, so they look unknown.
    if item_product is not null and not exists (select 1 from public.product p where p.id = item_product) then
      raise exception 'unknown product' using errcode = '23503';
    end if;
    item_quantity := nullif(item ->> 'quantity', '')::numeric;
    item_unit := nullif(item ->> 'unit', '')::public.measure_unit;
    if item_quantity <= 0 then item_quantity := null; end if;
    item_unit := case when item_quantity is not null then coalesce(item_unit, 'pc') end;

    item_is_food := (item ->> 'is_food')::boolean;

    select * into row_ from public.shopping_list_item l
    where l.household_id = p_household_id and not l.checked
      and (l.product_id = item_product or lower(l.name) = lower(item_name)
           or (item_key <> '' and private.normalise_name(l.name) = item_key))
    order by l.product_id is not distinct from item_product desc, l.created_at, l.id
    limit 1 for update; -- setting an amount and deleting don't take the lock above

    if not found then
      insert into public.shopping_list_item (household_id, product_id, name, quantity, unit, is_food)
      values (p_household_id, item_product, item_name, item_quantity, item_unit, item_is_food)
      returning * into row_;
      return query select row_.id, true, row_.quantity, null::numeric, null::public.measure_unit;
      continue;
    end if;

    if row_.is_food is null and item_is_food is not null then
      update public.shopping_list_item l set is_food = item_is_food where l.id = row_.id;
    end if;
    -- No amount on the list means "some", which is enough for any need.
    -- Rounded as the column does it, or the same need would raise it every time.
    needed := round(private.convert_amount(item_quantity, item_unit, row_.unit), 3);
    if needed > row_.quantity then
      update public.shopping_list_item l set quantity = needed where l.id = row_.id returning * into raised;
      return query select row_.id, false, raised.quantity, row_.quantity, row_.unit;
    end if;
  end loop;
end;
$$;

comment on function public.add_to_shopping_list(uuid, jsonb) is
  'Puts foods on the shopping list; one already there stays one row and only its amount goes up. Returns what changed, for Undo.';

revoke all on function public.add_to_shopping_list(uuid, jsonb) from public, anon;
grant execute on function public.add_to_shopping_list(uuid, jsonb) to authenticated, service_role;
