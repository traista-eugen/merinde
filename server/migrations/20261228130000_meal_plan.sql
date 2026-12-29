-- The meal plan (#11): one recipe per meal, and changing some meals without touching the others.

-- Nothing wrote plans before this, but a duplicate would stop the constraint: the newest one stays.
delete from public.meal_plan_entry e
using public.meal_plan_entry newer
where newer.household_id = e.household_id and newer.planned_on = e.planned_on and newer.meal = e.meal
  and (newer.created_at, newer.id) > (e.created_at, e.id);

alter table public.meal_plan_entry
  add constraint meal_plan_entry_one_per_meal unique (household_id, planned_on, meal),
  -- Who eats this meal: null for everyone. The allergy check counts only them.
  add column eaters uuid[] check (cardinality(eaters) > 0),
  -- Set by "Cooked it". Its food has left the pantry, so it isn't needed again.
  add column cooked_at timestamptz;

comment on column public.meal_plan_entry.eaters is
  'User ids of the members eating this meal; null means everyone, also those who join later.';

-- Plans the given meals and leaves every other meal alone. `meals` is a JSON array of 1 to 28:
--   { planned_on, meal, servings?, eaters?, replaces, variant_id }                       a saved recipe
--   { planned_on, meal, servings?, eaters?, replaces, title, cover_colour, content }     a new one, saved too
-- `replaces` is the id of the entry the member saw there, null for none. When another member changed that
-- meal in the meantime, theirs stays and the row comes back with planned = false and kept = 'changed'. A
-- cooked meal always stays (kept = 'cooked'): its food has left the pantry. A planned meal always
-- gets a new id, so sending the same request twice changes nothing the second time. If what is there by now is the
-- very same saved recipe, servings and eaters, as after a lost answer, it counts as planned.
-- Runs as the caller, under row-level security.
create function public.plan_meals(p_household_id uuid, meals jsonb)
returns table (planned_on date, meal text, planned boolean, kept text, entry_id uuid, variant_id uuid)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  item jsonb;
  day date;
  the_meal text;
  the_eaters uuid[];
  the_variant uuid;
  current_ public.meal_plan_entry;
  new_id uuid;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if jsonb_typeof(meals) is distinct from 'array' or jsonb_array_length(meals) not between 1 and 28 then
    raise exception 'meals must be a JSON array of 1 to 28' using errcode = '22023';
  end if;

  -- One change at a time per household, so two members can't both find a meal empty.
  perform pg_advisory_xact_lock(hashtextextended('meal_plan ' || p_household_id::text, 0));

  for item in select value from jsonb_array_elements(meals) loop
    day := (item ->> 'planned_on')::date;
    the_meal := item ->> 'meal';
    if day is null or the_meal is null then
      raise exception 'every meal needs planned_on and meal' using errcode = '22023';
    end if;
    if not item ? 'replaces' then
      raise exception 'say which entry it replaces, or null' using errcode = '22023';
    end if;
    the_eaters := null;
    if jsonb_typeof(item -> 'eaters') = 'array' then
      the_eaters := array(select value::uuid from jsonb_array_elements_text(item -> 'eaters'));
      if exists (
        select 1 from unnest(the_eaters) as e(id)
        where not exists (
          select 1 from public.member m where m.household_id = p_household_id and m.user_id = e.id
        )
      ) then
        raise exception 'eaters must be members of the household' using errcode = '22023';
      end if;
    end if;

    select * into current_ from public.meal_plan_entry e
    where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal
    for update;
    if current_.cooked_at is null and current_.id is distinct from (item ->> 'replaces')::uuid
       and current_.recipe_variant_id = (item ->> 'variant_id')::uuid
       and (current_.servings, current_.eaters) is not distinct from ((item ->> 'servings')::smallint, the_eaters) then
      return query select day, the_meal, true, null::text, current_.id, current_.recipe_variant_id;
      continue;
    end if;
    if current_.cooked_at is not null or current_.id is distinct from (item ->> 'replaces')::uuid then
      return query select day, the_meal, false, case when current_.cooked_at is null then 'changed' else 'cooked' end,
        null::uuid, null::uuid;
      continue;
    end if;

    if item ->> 'variant_id' is not null then
      the_variant := (item ->> 'variant_id')::uuid;
    else
      select r.variant_id into the_variant
      from public.create_recipe(
        p_household_id, item ->> 'title', (item ->> 'cover_colour')::smallint, item -> 'content') r;
    end if;

    delete from public.meal_plan_entry e where e.id = current_.id;
    insert into public.meal_plan_entry (household_id, planned_on, meal, recipe_variant_id, servings, eaters)
    values (p_household_id, day, the_meal, the_variant, (item ->> 'servings')::smallint, the_eaters)
    returning id into new_id;
    return query select day, the_meal, true, null::text, new_id, the_variant;
  end loop;
end;
$$;

comment on function public.plan_meals(uuid, jsonb) is
  'Plans meals with saved or new recipes, replacing only the entries the caller saw. A meal someone else changed meanwhile, or that is cooked, is left alone and returned with planned = false. Errors: 42501 not a member, 22023 unusable input, 23503 unknown variant.';

revoke all on function public.plan_meals(uuid, jsonb) from public, anon;
grant execute on function public.plan_meals(uuid, jsonb) to authenticated, service_role;
