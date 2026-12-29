-- A planned meal keeps who was left out by name, not who eats (#128). Who eats is worked out when it is read, so
-- whoever joins the household later counts, and the plan warns about their allergies.

alter table public.meal_plan_entry
  add column left_out uuid[] not null default '{}';

comment on column public.meal_plan_entry.left_out is
  'User ids of the members who were left out by name when the meal was planned. Read it through private.left_out().';

-- Meals from before: only those who were members by then can have been left out.
update public.meal_plan_entry e
set left_out = array(
  select m.user_id from public.member m
  where m.household_id = e.household_id and m.joined_at <= e.created_at and m.user_id <> all (e.eaters)
  order by m.user_id)
where e.eaters is not null;

alter table public.meal_plan_entry drop column eaters;

-- Of the members named, those who are left out of a meal planned at `planned_at`, in the order of their ids. Not who
-- has left since, nor who came back after it was planned: nobody asked about them again. Nobody at all once
-- everyone it was for has left, also when someone joins after that. Whenever it isn't sure, someone counts: a warning
-- too many does no harm, a missing one can.
-- Runs as the caller, so only members of the household get anyone.
create function private.left_out(p_household_id uuid, named uuid[], planned_at timestamptz) returns uuid[]
language sql
stable
set search_path = ''
as $$
  select case when bool_and(is_out or joined_at > planned_at) then '{}'
    else coalesce(array_agg(user_id order by user_id) filter (where is_out), '{}') end
  from (
    select m.user_id, m.joined_at, coalesce(m.user_id = any (named), false) and m.joined_at <= planned_at as is_out
    from public.member m
    where m.household_id = p_household_id
  ) as members
$$;

-- Who eats a meal, given who is left out of it. Null for every member. A cooked meal stays with those who were there
-- to eat it.
create function private.eaters(p_household_id uuid, left_out uuid[], cooked_at timestamptz) returns uuid[]
language sql
stable
set search_path = ''
as $$
  select case when not bool_and(eats) then array_agg(user_id order by joined_at, user_id) filter (where eats) end
  from (
    select m.user_id, m.joined_at,
      m.user_id <> all (eaters.left_out) and (eaters.cooked_at is null or m.joined_at <= eaters.cooked_at) as eats
    from public.member m
    where m.household_id = p_household_id
  ) as members
$$;

revoke all on function private.left_out(uuid, uuid[], timestamptz), private.eaters(uuid, uuid[], timestamptz) from public, anon;
grant execute on function private.left_out(uuid, uuid[], timestamptz), private.eaters(uuid, uuid[], timestamptz)
  to authenticated, service_role;

-- As before, but for who is left out: `left_out?` in place of `eaters?`, which older apps still send. Then every other
-- member of now is left out. Ids in left_out that aren't members' are ignored.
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
    if current_.cooked_at is null and current_.id is distinct from (item ->> 'replaces')::uuid
       and current_.recipe_variant_id = (item ->> 'variant_id')::uuid
       and current_.servings is not distinct from (item ->> 'servings')::smallint
       -- As of when it was planned: whoever joined since is in neither.
       and private.left_out(p_household_id, current_.left_out, current_.created_at)
         = private.left_out(p_household_id, named, current_.created_at) then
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
    insert into public.meal_plan_entry (household_id, planned_on, meal, recipe_variant_id, servings, left_out)
    values (p_household_id, day, the_meal, the_variant, (item ->> 'servings')::smallint,
      private.left_out(p_household_id, named, now()))
    returning id into new_id;
    return query select day, the_meal, true, null::text, new_id, the_variant;
  end loop;
end;
$$;
