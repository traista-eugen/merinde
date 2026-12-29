-- When a planned meal should be ready, and who cooks it (#111, docs/cooking-times.md).

alter table public.meal_plan_entry
  add column ready_at time(0),
  add column no_ready_time boolean not null default false,
  add column cook_id uuid,
  add constraint meal_plan_entry_one_ready_time check (ready_at is null or not no_ready_time),
  add constraint meal_plan_entry_cook foreign key (household_id, cook_id)
    references public.member (household_id, user_id) on delete set null (cook_id);

comment on column public.meal_plan_entry.ready_at is 'By the clock at home, like planned_on. Null: the household''s usual time.';
comment on column public.meal_plan_entry.no_ready_time is 'No time for this meal, even with a usual one.';
comment on column public.meal_plan_entry.cook_id is 'Whose phone says when to start. Null, also after they leave: every member''s.';

alter table public.household
  add column meal_times jsonb not null default '{}',
  add constraint household_meal_times check (
    jsonb_typeof(meal_times) = 'object'
    and meal_times - array['breakfast', 'lunch', 'dinner', 'snack'] = '{}'
    and coalesce(meal_times ->> 'breakfast', '00:00') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    and coalesce(meal_times ->> 'lunch', '00:00') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    and coalesce(meal_times ->> 'dinner', '00:00') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
    and coalesce(meal_times ->> 'snack', '00:00') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
  );

comment on column public.household.meal_times is
  'When each meal is usually ready: {"lunch": "13:00", "dinner": "19:00"}. A meal without a time isn''t in it.';

-- Changes the usual times of the meals in `times`; null takes one away, and the others stay. For every member, while
-- only the owner may change the household itself.
create function public.set_meal_times(times jsonb) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if jsonb_typeof(times) is distinct from 'object' then
    raise exception 'times must be a JSON object' using errcode = '22023';
  end if;
  update public.household h set meal_times = jsonb_strip_nulls(h.meal_times || times)
  where h.id in (select private.user_household_ids());
end;
$$;

revoke all on function public.set_meal_times(jsonb) from public, anon;
grant execute on function public.set_meal_times(jsonb) to authenticated;

-- The phones show other start times then. A new name for the household still tells nobody.
create function private.tell_meal_times() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform pg_catalog.pg_notify('merinde_live', 'household ' || new.id);
  return null;
end;
$$;

create trigger tell_meal_times after update on public.household
  for each row when (old.meal_times is distinct from new.meal_times) execute function private.tell_meal_times();

-- As before, and a meal that replaces another keeps its time and its cook. A meal may also say them itself, as Undo
-- does: ready_at?, no_ready_time?, cook_id?. In an empty place the cook is whoever plans it. A cook who isn't a member
-- any more is nobody, so what they were to cook can still be put back.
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
  named uuid[];
  the_variant uuid;
  current_ public.meal_plan_entry;
  new_id uuid;
  the_time time;
  without_time boolean;
  the_cook uuid;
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
    named := '{}';
    if jsonb_typeof(item -> 'left_out') = 'array' then
      named := array(select value::uuid from jsonb_array_elements_text(item -> 'left_out'));
    elsif jsonb_typeof(item -> 'eaters') = 'array' then
      the_eaters := array(select value::uuid from jsonb_array_elements_text(item -> 'eaters'));
      if cardinality(the_eaters) = 0 or exists (
        select 1 from unnest(the_eaters) as e(id)
        where not exists (
          select 1 from public.member m where m.household_id = p_household_id and m.user_id = e.id
        )
      ) then
        raise exception 'eaters must be members of the household' using errcode = '22023';
      end if;
      named := array(
        select m.user_id from public.member m where m.household_id = p_household_id and m.user_id <> all (the_eaters));
    end if;

    select * into current_ from public.meal_plan_entry e
    where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal
    for update;
    the_time := current_.ready_at;
    without_time := coalesce(current_.no_ready_time, false);
    if item ? 'ready_at' or item ? 'no_ready_time' then
      without_time := coalesce((item ->> 'no_ready_time')::boolean, false);
      -- Like PATCH: only saying that it may have a time keeps the one it has.
      if item ? 'ready_at' or without_time then
        the_time := (item ->> 'ready_at')::time;
      end if;
    end if;
    -- A meal that is there keeps its cook, also nobody in particular.
    the_cook := case when current_.id is null then (select auth.uid()) else current_.cook_id end;
    if item ? 'cook_id' then
      the_cook := (item ->> 'cook_id')::uuid;
    end if;
    if not exists (select 1 from public.member m where m.household_id = p_household_id and m.user_id = the_cook) then
      the_cook := null;
    end if;

    if current_.cooked_at is null and current_.id is distinct from (item ->> 'replaces')::uuid
       and current_.recipe_variant_id = (item ->> 'variant_id')::uuid
       and current_.servings is not distinct from (item ->> 'servings')::smallint
       -- As of when it was planned: whoever joined since is in neither.
       and private.left_out(p_household_id, current_.left_out, current_.created_at)
         = private.left_out(p_household_id, named, current_.created_at) then
      -- There already, but maybe not for that time.
      update public.meal_plan_entry e set ready_at = the_time, no_ready_time = without_time, cook_id = the_cook
      where e.id = current_.id and (item ? 'ready_at' or item ? 'no_ready_time' or item ? 'cook_id')
        and (e.ready_at, e.no_ready_time, e.cook_id) is distinct from (the_time, without_time, the_cook);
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
    insert into public.meal_plan_entry (
      household_id, planned_on, meal, recipe_variant_id, servings, left_out, ready_at, no_ready_time, cook_id)
    values (p_household_id, day, the_meal, the_variant, (item ->> 'servings')::smallint,
      private.left_out(p_household_id, named, now()), the_time, without_time, the_cook)
    returning id into new_id;
    return query select day, the_meal, true, null::text, new_id, the_variant;
  end loop;
end;
$$;
