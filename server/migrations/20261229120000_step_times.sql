-- A time for every step (#110, docs/cooking-times.md).
--   recipe_version.step_times  one entry per step of the content, in its order:
--     { name, minutes, hands_off, during, uses, cook_through }
--     during is the number of the step it is done alongside, or null; uses has numbers of ingredients. Both count
--     from 1. Null for recipes saved before there were times. The program checks the entries (internal/ai/tasks).

alter table public.recipe_version
  add column step_times jsonb,
  -- The content has its own steps, so the two must be of one length.
  add constraint recipe_version_a_time_per_step check (
    case
      when step_times is null then true
      when jsonb_typeof(step_times) = 'array' and jsonb_typeof(content -> 'steps') = 'array'
        then jsonb_array_length(step_times) = jsonb_array_length(content -> 'steps')
      else false
    end
  );

comment on table public.recipe_version is 'Append-only, except that step_times can be added once. The highest version is current; undo adds a new version with older content.';
comment on column public.recipe_version.step_times is 'How long each step of the content takes, one entry per step. Null: nobody has asked for them yet.';

-- "Add step times": members may fill the column in, once. Everything else of a version stays as it was saved.
-- Two people at once: the second update waits for the first, sees that the row has times, and changes nothing.
grant update (step_times) on public.recipe_version to authenticated;
create policy "Step times are added once" on public.recipe_version
  as restrictive for update to authenticated
  using (step_times is null)
  with check (step_times is not null);

-- The three ways to save a recipe take them too. A default, so whatever leaves them out still works.
drop function public.create_recipe(uuid, text, smallint, jsonb, text);
create function public.create_recipe(
  p_household_id uuid,
  p_title text,
  p_cover_colour smallint,
  p_content jsonb,
  p_change_note text default null,
  p_step_times jsonb default null
) returns table (recipe_id uuid, variant_id uuid, version_id uuid)
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if p_content is null or jsonb_typeof(p_content) <> 'object' then
    raise exception 'content must be a JSON object' using errcode = '22023';
  end if;

  insert into public.recipe (household_id, title, cover_colour)
  values (p_household_id, btrim(p_title), p_cover_colour)
  returning id into recipe_id;

  insert into public.recipe_variant (household_id, recipe_id, name)
  values (p_household_id, recipe_id, 'Original')
  returning id into variant_id;

  insert into public.recipe_version (household_id, recipe_variant_id, version, content, change_note, step_times)
  values (p_household_id, variant_id, 1, p_content, p_change_note, p_step_times)
  returning id into version_id;

  return next;
end;
$$;

revoke all on function public.create_recipe(uuid, text, smallint, jsonb, text, jsonb) from public, anon;
grant execute on function public.create_recipe(uuid, text, smallint, jsonb, text, jsonb)
  to authenticated;

comment on function public.create_recipe is 'Creates a recipe with its Original variant and version 1 in one transaction. Errors: 42501 not signed in or not a member of the household, 23514 empty title, cover outside 1-6 or step times that don''t fit the steps, 22023 content not an object.';

drop function public.create_recipe_variant(uuid, uuid, text, jsonb, text);
create function public.create_recipe_variant(
  p_household_id uuid,
  p_recipe_id uuid,
  p_name text,
  p_content jsonb,
  p_change_note text default null,
  p_step_times jsonb default null
) returns table (variant_id uuid, variant_name text, version_id uuid, saved_at timestamptz)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  base text := btrim(p_name);
  n integer := 1;
begin
  if auth.uid() is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if p_content is null or jsonb_typeof(p_content) <> 'object' then
    raise exception 'content must be a JSON object' using errcode = '22023';
  end if;
  -- One new variant at a time per recipe, so two can't take the same name.
  perform 1 from public.recipe r
    where r.id = p_recipe_id and r.household_id = p_household_id for update;
  if not found then
    raise exception 'no such recipe' using errcode = 'P0002';
  end if;

  -- Two chips with one name can't be told apart: the second "No eggs" is "No eggs 2".
  variant_name := base;
  while exists (
    select 1 from public.recipe_variant v
    where v.recipe_id = p_recipe_id and lower(v.name) = lower(variant_name)
  ) loop
    n := n + 1;
    variant_name := base || ' ' || n;
  end loop;

  insert into public.recipe_variant (household_id, recipe_id, name)
  values (p_household_id, p_recipe_id, variant_name)
  returning id into variant_id;

  insert into public.recipe_version (household_id, recipe_variant_id, version, content, change_note, step_times)
  values (p_household_id, variant_id, 1, p_content, p_change_note, p_step_times)
  returning id, created_at into version_id, saved_at;

  return next;
end;
$$;

revoke all on function public.create_recipe_variant(uuid, uuid, text, jsonb, text, jsonb) from public, anon;
grant execute on function public.create_recipe_variant(uuid, uuid, text, jsonb, text, jsonb)
  to authenticated;

comment on function public.create_recipe_variant is 'Creates a variant of a recipe with its version 1 in one transaction. A name the recipe already has gets a number. Errors: 42501 not signed in, P0002 no such recipe in that household, 23514 empty name or step times that don''t fit the steps, 22023 content not an object.';

-- As before, but a new recipe has "step_times" next to its "content".
create or replace function public.plan_meals(p_household_id uuid, meals jsonb)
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
        p_household_id, item ->> 'title', (item ->> 'cover_colour')::smallint, item -> 'content',
        p_step_times => item -> 'step_times') r;
    end if;

    delete from public.meal_plan_entry e where e.id = current_.id;
    insert into public.meal_plan_entry (household_id, planned_on, meal, recipe_variant_id, servings, eaters)
    values (p_household_id, day, the_meal, the_variant, (item ->> 'servings')::smallint, the_eaters)
    returning id into new_id;
    return query select day, the_meal, true, null::text, new_id, the_variant;
  end loop;
end;
$$;
