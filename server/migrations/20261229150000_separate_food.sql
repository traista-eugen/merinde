-- Separate food at the same meal (#133, docs/portions.md section 6): a shared dish, and up to two for people by name.

alter table public.meal_plan_entry
  add column dish smallint not null default 0 check (dish between 0 and 2),
  add column for_people uuid[],
  add column named_at timestamptz not null default now(),
  drop constraint meal_plan_entry_one_per_meal,
  add constraint meal_plan_entry_one_per_dish unique (household_id, planned_on, meal, dish),
  -- The shared dish says who doesn't eat it, and an own dish who does.
  add constraint meal_plan_entry_people check (
    case when dish = 0 then for_people is null else coalesce(cardinality(for_people), 0) > 0 and left_out = '{}' end);

update public.meal_plan_entry set named_at = created_at;

comment on column public.meal_plan_entry.dish is '0 is the shared dish, which every meal has. 1 and 2 are someone''s own.';
comment on column public.meal_plan_entry.for_people is
  'User ids of the members an own dish is for. Null for the shared one, which is for everyone else. Read it through private.dish_people().';
comment on column public.meal_plan_entry.left_out is
  'User ids of the members who were left out of the shared dish by name. Whoever has an own dish isn''t in it. Read it through private.dish_people().';
comment on column public.meal_plan_entry.named_at is
  'When the people in left_out or for_people were named. Whoever joined since, or came back, is on the shared dish.';

-- Who is on an own dish of a meal, as far as they are still in the household. Runs as the caller, as all of these do.
create function private.own_people(p_household_id uuid, day date, the_meal text)
returns table (entry_id uuid, user_id uuid, joined_at timestamptz)
language sql
stable
set search_path = ''
as $$
  select e.id, m.user_id, m.joined_at
  from public.meal_plan_entry e
  join public.member m on m.household_id = e.household_id and m.user_id = any (e.for_people) and m.joined_at <= e.named_at
  where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal
$$;

-- As before, but `own` are the people with an own dish, who are never left out. As long as there are any, the meal is
-- still for someone, so whoever was left out by name stays that.
drop function private.left_out(uuid, uuid[], timestamptz);
create function private.left_out(p_household_id uuid, named uuid[], planned_at timestamptz, own uuid[] default '{}') returns uuid[]
language sql
stable
set search_path = ''
as $$
  select case when own = '{}' and bool_and(is_out or joined_at > planned_at) then '{}'
    else coalesce(array_agg(user_id order by user_id) filter (where is_out), '{}') end
  from (
    select m.user_id, m.joined_at, coalesce(m.user_id = any (named), false) and m.joined_at <= planned_at as is_out
    from public.member m
    where m.household_id = p_household_id and m.user_id <> all (own)
  ) as members
$$;

-- As before. Nobody, an empty list, is only possible next to an own dish.
drop function private.eaters(uuid, uuid[], timestamptz);
create function private.eaters(p_household_id uuid, left_out uuid[], cooked_at timestamptz, own uuid[] default '{}') returns uuid[]
language sql
stable
set search_path = ''
as $$
  select case when not bool_and(eats) and (bool_or(eats) or cardinality(own) > 0)
    then coalesce(array_agg(user_id order by joined_at, user_id) filter (where eats), '{}') end
  from (
    select m.user_id, m.joined_at,
      m.user_id <> all (eaters.left_out) and m.user_id <> all (own)
        and (eaters.cooked_at is null or m.joined_at <= eaters.cooked_at) as eats
    from public.member m
    where m.household_id = p_household_id
  ) as members
$$;

-- The one place that says who eats a dish. Eaters are null for every member, and then nobody is left out.
create function private.dish_people(e public.meal_plan_entry)
returns table (left_out uuid[], for_people uuid[], eaters uuid[])
language sql
stable
set search_path = ''
as $$
  select case when s.eaters is null then '{}' else o.out_ end,
    case when e.dish > 0 then p.mine end,
    s.eaters
  from (
    select coalesce(array_agg(user_id), '{}') as own,
      coalesce(array_agg(user_id order by joined_at, user_id) filter (where entry_id = e.id), '{}') as mine
    from private.own_people(e.household_id, e.planned_on, e.meal)
  ) as p
  cross join lateral (
    select case when e.dish = 0 then private.left_out(e.household_id, e.left_out, e.named_at, p.own) else '{}' end as out_
  ) as o
  cross join lateral (
    select case when e.dish = 0 then private.eaters(e.household_id, o.out_, e.cooked_at, p.own) else p.mine end as eaters
  ) as s
$$;

-- One change to a household's plan at a time. The members are locked first, as deleting one does: so nobody leaves
-- while a dish is planned for them, and the two never wait for each other.
create function private.lock_plan(p_household_id uuid) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform 1 from public.member m where m.household_id = p_household_id order by m.user_id for key share;
  perform pg_advisory_xact_lock(hashtextextended('meal_plan ' || p_household_id::text, 0));
end;
$$;

-- After a change to the people or dishes of a meal, or when one isn't cooked after all:
-- - An own dish for nobody goes, unless it is cooked.
-- - Whoever lost an own dish isn't moved to a shared one that is cooked.
-- - Someone always eats the shared dish. When nobody would, or it is gone, an own dish takes its place, and those who
--   weren't on it are left out by name. Rather one that isn't cooked: whoever joins later can eat it.
-- - Once a meal is for everyone because nobody was left, it stays so. Else someone who counts would be left out again
--   by a later change, without anyone asking.
-- `in_order` are the own dishes as a request lists them, for which one is first; else it goes by their number.
create function private.settle_meal(
  p_household_id uuid, day date, the_meal text, lost uuid[] default '{}', in_order uuid[] default '{}') returns void
language plpgsql
set search_path = ''
as $$
declare
  shared public.meal_plan_entry;
  own uuid[] := array(select o.user_id from private.own_people(p_household_id, day, the_meal) o);
  next_id uuid;
begin
  delete from public.meal_plan_entry e
  where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal and e.dish > 0 and e.cooked_at is null
    and not exists (select 1 from private.own_people(p_household_id, day, the_meal) o where o.entry_id = e.id);
  select * into shared from public.meal_plan_entry e
  where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal and e.dish = 0;
  if shared.cooked_at is not null then
    lost := array(select u from unnest(lost) u where u <> all (own));
    if lost <> '{}' then
      update public.meal_plan_entry e
      set left_out = private.left_out(p_household_id, e.left_out, e.named_at, own || lost) || lost, named_at = now()
      where e.id = shared.id;
    end if;
  elsif not exists (
    select 1 from public.member m
    where m.household_id = p_household_id and m.user_id <> all (own)
      and not (m.user_id = any (shared.left_out) and m.joined_at <= shared.named_at)
  ) then
    select e.id into next_id
    from public.meal_plan_entry e
    cross join lateral (
      select exists (select 1 from private.own_people(p_household_id, day, the_meal) o where o.entry_id = e.id) as is_eaten
    ) as p
    where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal and e.dish > 0
      and (p.is_eaten or shared.id is null)
    order by p.is_eaten desc, e.cooked_at is null desc, array_position(in_order, e.id), e.dish
    limit 1;
    if next_id is not null then
      delete from public.meal_plan_entry e where e.id = shared.id;
      update public.meal_plan_entry e
      set dish = 0, for_people = null, named_at = now(), left_out = array(
        select m.user_id from public.member m where m.household_id = p_household_id and m.user_id <> all (own) order by m.user_id)
      where e.id = next_id;
    end if;
  end if;
  update public.meal_plan_entry e set left_out = '{}'
  where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal and e.dish = 0
    and exists (
      select 1 from public.member m
      where m.household_id = p_household_id and m.user_id = any (e.left_out) and m.joined_at <= e.named_at)
    and (select p.left_out from private.dish_people(e) p) = '{}';
end;
$$;

-- The variant a dish is planned with: a saved one, or the first of a new recipe.
create function private.dish_variant(p_household_id uuid, spec jsonb) returns uuid
language plpgsql
set search_path = ''
as $$
begin
  if spec ->> 'variant_id' is not null then
    return (spec ->> 'variant_id')::uuid;
  end if;
  return (
    select r.variant_id from public.create_recipe(
      p_household_id, spec ->> 'title', (spec ->> 'cover_colour')::smallint, spec -> 'content',
      p_step_times => spec -> 'step_times') r);
end;
$$;

-- A dish of a meal that is there, with those who eat it.
create type private.dish_now as (entry public.meal_plan_entry, eaters uuid[]);
-- A dish of a request. People are those left out of the shared one, and those an own one is for. Keeps is the entry
-- that is that dish already.
create type private.dish_wanted as (spec jsonb, id uuid, variant_id uuid, servings smallint, people uuid[], keeps uuid);

-- As before, with all dishes of a meal together. A meal of the request is its shared dish, and own_dishes? are up to
-- two more, each with for_people. `replaces` lists the ids of all dishes that the phone shows there; an id alone is a
-- meal with one dish, and null none. A dish can be `id` in place of a recipe: that one, as it is. It is the only way to
-- keep a cooked one, which keeps its people too. Answers with every dish of a planned meal, the shared one first.
drop function public.plan_meals(uuid, jsonb);
create function public.plan_meals(p_household_id uuid, meals jsonb)
returns table (planned_on date, meal text, dish smallint, planned boolean, kept text, entry_id uuid, variant_id uuid)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  item jsonb;
  spec jsonb;
  day date;
  the_meal text;
  the_eaters uuid[];
  named uuid[];
  seen uuid[];
  is_seen boolean;
  there private.dish_now[];
  had_own uuid[];
  wanted private.dish_wanted[];
  one private.dish_wanted;
  people uuid[];
  taken uuid[];
  own uuid[];
  current_ public.meal_plan_entry;
  slot smallint;
  the_time time;
  without_time boolean;
  the_cook uuid;
  i int;
  is_there boolean;
  first_own int;
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  if jsonb_typeof(meals) is distinct from 'array' or jsonb_array_length(meals) not between 1 and 28 then
    raise exception 'meals must be a JSON array of 1 to 28' using errcode = '22023';
  end if;
  perform private.lock_plan(p_household_id);

  for item in select value from jsonb_array_elements(meals) loop
    day := (item ->> 'planned_on')::date;
    the_meal := item ->> 'meal';
    if day is null or the_meal is null then
      raise exception 'every meal needs planned_on and meal' using errcode = '22023';
    end if;
    if not item ? 'replaces' then
      raise exception 'say which entries it replaces, or null' using errcode = '22023';
    end if;
    seen := case jsonb_typeof(item -> 'replaces')
      when 'array' then array(select value::uuid from jsonb_array_elements_text(item -> 'replaces'))
      when 'null' then '{}'
      else array[(item ->> 'replaces')::uuid] end;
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

    there := array(
      select row(e, coalesce(p.eaters, array(select m.user_id from public.member m where m.household_id = p_household_id)))::private.dish_now
      from public.meal_plan_entry e cross join lateral private.dish_people(e) p
      where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal
      order by e.dish);
    is_seen := seen @> array(select (t.entry).id from unnest(there) t) and seen <@ array(select (t.entry).id from unnest(there) t);
    had_own := array(select o.user_id from private.own_people(p_household_id, day, the_meal) o);

    -- What the request wants, and nobody on two dishes
    wanted := '{}';
    taken := '{}';
    own := '{}';
    if jsonb_typeof(item -> 'own_dishes') = 'array' and jsonb_array_length(item -> 'own_dishes') > 2 then
      raise exception 'a meal has at most two own dishes' using errcode = '22023';
    end if;
    foreach spec in array array[item] || array(select value from jsonb_array_elements(
      case when jsonb_typeof(item -> 'own_dishes') = 'array' then item -> 'own_dishes' else '[]' end)) loop
      one := row(spec, (spec ->> 'id')::uuid, (spec ->> 'variant_id')::uuid, (spec ->> 'servings')::smallint, named, null);
      if one.id is not null then
        if exists (select 1 from unnest(wanted) w where w.id = one.id) then
          raise exception 'every dish is listed once' using errcode = '22023';
        end if;
        select (t.entry).recipe_variant_id, case when spec ? 'servings' then one.servings else (t.entry).servings end
        into one.variant_id, one.servings
        from unnest(there) t where (t.entry).id = one.id;
        if not found and is_seen then
          raise exception 'a dish that stays must be one of those it replaces' using errcode = '22023';
        end if;
      end if;
      if wanted <> '{}' then
        if jsonb_typeof(spec -> 'for_people') = 'array' then
          people := array(select distinct value::uuid from jsonb_array_elements_text(spec -> 'for_people'));
        elsif one.id is not null then
          people := coalesce((select t.eaters from unnest(there) t where (t.entry).id = one.id), '{}');
        else
          people := '{}';
        end if;
        if people = '{}' and one.id is null then
          raise exception 'an own dish needs for_people' using errcode = '22023';
        end if;
        if people && taken or people && named then
          raise exception 'everyone has one dish, or is left out' using errcode = '22023';
        end if;
        taken := taken || people;
        one.people := array(
          select m.user_id from public.member m
          where m.household_id = p_household_id and m.user_id = any (people) order by m.joined_at, m.user_id);
        -- Everyone it is for has left, so there is nobody to cook it for.
        continue when one.people = '{}'
          and not exists (select 1 from unnest(there) t where (t.entry).id = one.id and (t.entry).cooked_at is not null);
        own := own || one.people;
      end if;
      wanted := wanted || one;
    end loop;

    -- Which of them are there already. A cooked dish is never replaced, and nobody moves to it or off it.
    for attempt in 1 .. 2 loop
      if attempt = 2 then
        -- As private.settle_meal() would leave it: an own dish is the shared one, and the others are left out.
        select w.n into first_own
        from unnest(wanted) with ordinality as w (spec, id, variant_id, servings, people, keeps, n)
        where w.n > 1 and w.people <> '{}'
        order by exists (select 1 from unnest(there) t where (t.entry).id = w.id and (t.entry).cooked_at is not null), w.n
        limit 1;
        named := array(select m.user_id from public.member m where m.household_id = p_household_id and m.user_id <> all (own));
        one := wanted[first_own];
        own := array(select u from unnest(own) u where u <> all (one.people));
        one.people := named;
        wanted := array[one] || wanted[2:first_own - 1] || wanted[first_own + 1:];
      end if;
      for i in 1 .. cardinality(wanted) loop
        one := wanted[i];
        select (t.entry).id into one.keeps
        from unnest(there) t
        -- Without a variant, a new recipe isn't a dish whose recipe was deleted.
        where case when one.id is null then (t.entry).recipe_variant_id = one.variant_id and (t.entry).cooked_at is null
            else (t.entry).id = one.id end
          and (t.entry).servings is not distinct from one.servings
          and case
            when i > 1 then
              ((t.entry).dish > 0 or (t.entry).cooked_at is not null and one.people <> '{}')
                and t.eaters @> one.people and t.eaters <@ one.people
            when (t.entry).dish > 0 then false
            when (t.entry).cooked_at is not null then not t.eaters && (named || own)
            -- Sent again after a lost answer: as of when it was planned, so whoever joined since is in neither.
            else private.left_out(p_household_id, (t.entry).left_out, (t.entry).named_at, own)
              = private.left_out(p_household_id, named, case when is_seen or attempt = 2 then now() else (t.entry).named_at end, own) end;
        wanted[i] := one;
      end loop;
      is_there := cardinality(wanted) = cardinality(there) and not exists (select 1 from unnest(wanted) w where w.keeps is null);
      -- Sent again, and nobody would eat its shared dish: then what it asked for is there in another form. Only while
      -- that is still so: when someone joined since, the shared dish may be meant for them.
      exit when is_seen or is_there or own = '{}'
        or exists (select 1 from public.member m where m.household_id = p_household_id and m.user_id <> all (own || named))
        or exists (select 1 from unnest(there) t where (t.entry).id = (wanted[1]).id and (t.entry).cooked_at is not null);
    end loop;
    if not is_seen and not is_there then
      return query select day, the_meal, 0::smallint, false,
        case when exists (
          select 1 from unnest(there) t
          where (t.entry).dish = 0 and (t.entry).cooked_at is not null and (t.entry).id is distinct from (wanted[1]).keeps
        ) then 'cooked' else 'changed' end, null::uuid, null::uuid;
      continue;
    end if;
    if exists (
      select 1 from unnest(there) t
      where (t.entry).cooked_at is not null and not exists (select 1 from unnest(wanted) w where w.keeps = (t.entry).id)
    ) then
      return query select day, the_meal, 0::smallint, false, 'cooked', null::uuid, null::uuid;
      continue;
    end if;

    -- One time for the whole meal, which stays when its dishes change
    current_ := (there[1]).entry;
    the_time := current_.ready_at;
    without_time := coalesce(current_.no_ready_time, false);
    if item ? 'ready_at' or item ? 'no_ready_time' then
      without_time := coalesce((item ->> 'no_ready_time')::boolean, false);
      -- Like PATCH: only saying that it may have a time keeps the one it has.
      if item ? 'ready_at' or without_time then
        the_time := (item ->> 'ready_at')::time;
      end if;
    end if;

    delete from public.meal_plan_entry e
    where e.id = any (array(select (t.entry).id from unnest(there) t))
      and e.id <> all (array(select w.keeps from unnest(wanted) w where w.keeps is not null));

    -- The shared dish last: a cooked one may have to make place for it.
    for n in 1 .. cardinality(wanted) loop
      i := n % cardinality(wanted) + 1;
      one := wanted[i];
      -- The dish it is, or was, else the one that is there for these people and isn't another of the request
      current_ := null;
      select (t.entry).* into current_
      from unnest(there) t
      where case
        when coalesce(one.keeps, one.id) is not null then (t.entry).id = coalesce(one.keeps, one.id)
        when exists (select 1 from unnest(wanted) w where (t.entry).id in (w.keeps, w.id)) then false
        when i = 1 then (t.entry).dish = 0
        else (t.entry).dish > 0 and t.eaters && one.people end
      order by (t.entry).dish
      limit 1;
      -- It keeps its cook, also nobody in particular. Without one, the cook is whoever plans it.
      the_cook := case when current_.id is null then (select auth.uid()) else current_.cook_id end;
      if one.spec ? 'cook_id' then
        the_cook := (one.spec ->> 'cook_id')::uuid;
      end if;
      if not exists (select 1 from public.member m where m.household_id = p_household_id and m.user_id = the_cook) then
        the_cook := null;
      end if;
      if i = 1 then
        slot := 0;
      elsif one.keeps is not null and current_.dish > 0 then
        slot := current_.dish;
      else
        select min(free) into slot
        from unnest(array[1, 2]::smallint[]) free
        where not exists (
          select 1 from public.meal_plan_entry e
          where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal and e.dish = free);
      end if;

      if one.keeps is not null then
        update public.meal_plan_entry e set
          dish = slot,
          for_people = case when i > 1 then coalesce(e.for_people, one.people) end,
          left_out = case when i > 1 then '{}' else array(select u from unnest(e.left_out) u where u <> all (own)) end,
          named_at = case when e.dish = slot then e.named_at else now() end,
          ready_at = the_time, no_ready_time = without_time, cook_id = the_cook
        where e.id = one.keeps
          and (e.dish <> slot or e.left_out && own or (e.ready_at, e.no_ready_time, e.cook_id) is distinct from (the_time, without_time, the_cook));
      else
        insert into public.meal_plan_entry (
          household_id, planned_on, meal, dish, recipe_variant_id, servings, left_out, for_people, ready_at, no_ready_time, cook_id)
        values (p_household_id, day, the_meal, slot,
          case when one.id is null then private.dish_variant(p_household_id, one.spec) else one.variant_id end, one.servings,
          case when i > 1 then '{}' else private.left_out(p_household_id, named, now(), own) end,
          case when i > 1 then one.people end, the_time, without_time, the_cook)
        returning id into one.keeps;
        wanted[i] := one;
      end if;
    end loop;

    perform private.settle_meal(p_household_id, day, the_meal, had_own, array(select w.keeps from unnest(wanted) w));
    return query
      select e.planned_on, e.meal, e.dish, true, null::text, e.id, e.recipe_variant_id from public.meal_plan_entry e
      where e.household_id = p_household_id and e.planned_on = day and e.meal = the_meal order by e.dish;
  end loop;
end;
$$;

comment on function public.plan_meals(uuid, jsonb) is
  'Puts recipes in a household''s plan, all dishes of a meal together. A meal is only replaced while it is still the one the caller saw.';

-- Takes dishes out of the plan. Without its shared dish, an own dish takes that place, and whoever had the shared one is
-- left out by name. Whoever loses an own dish is back on the shared one, unless that is cooked.
create function public.remove_meals(p_household_id uuid, ids uuid[]) returns void
language plpgsql
set search_path = ''
as $$
declare
  place record;
  had_own uuid[];
begin
  if p_household_id is null
     or p_household_id not in (select private.user_household_ids()) then
    raise exception 'not a member of this household' using errcode = '42501';
  end if;
  perform private.lock_plan(p_household_id);
  for place in
    select distinct e.planned_on, e.meal from public.meal_plan_entry e
    where e.household_id = p_household_id and e.id = any (ids)
  loop
    had_own := array(select o.user_id from private.own_people(p_household_id, place.planned_on, place.meal) o);
    delete from public.meal_plan_entry e
    where e.household_id = p_household_id and e.planned_on = place.planned_on and e.meal = place.meal and e.id = any (ids);
    perform private.settle_meal(p_household_id, place.planned_on, place.meal, had_own);
  end loop;
end;
$$;

-- Someone leaves: nobody cooks an own dish for them any more. What is cooked stays as it was.
-- It can't use private.lock_plan(), as the member who leaves is locked already. So when two of a household delete their
-- accounts at the same moment, each can wait for the other. Postgres then stops one of them, and trying again works.
create function private.leave_dishes() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  place record;
begin
  perform pg_advisory_xact_lock(hashtextextended('meal_plan ' || old.household_id::text, 0));
  for place in
    select distinct e.planned_on, e.meal from public.meal_plan_entry e
    where e.household_id = old.household_id and (e.dish > 0 or e.left_out <> '{}')
  loop
    perform private.settle_meal(old.household_id, place.planned_on, place.meal);
  end loop;
  -- The dishes that are left are for someone else too.
  update public.meal_plan_entry e set for_people = array_remove(e.for_people, old.user_id)
  where e.household_id = old.household_id and e.cooked_at is null and old.user_id = any (e.for_people);
  return null;
end;
$$;

-- Those from before that are for everyone because nobody was left, stay so too.
select private.settle_meal(e.household_id, e.planned_on, e.meal) from public.meal_plan_entry e where e.left_out <> '{}';

create trigger leave_dishes after delete on public.member
  for each row execute function private.leave_dishes();

revoke all on function
  private.own_people(uuid, date, text),
  private.left_out(uuid, uuid[], timestamptz, uuid[]), private.eaters(uuid, uuid[], timestamptz, uuid[]),
  private.dish_people(public.meal_plan_entry), private.lock_plan(uuid), private.settle_meal(uuid, date, text, uuid[], uuid[]),
  private.dish_variant(uuid, jsonb), private.leave_dishes(), public.plan_meals(uuid, jsonb), public.remove_meals(uuid, uuid[])
  from public, anon;
grant execute on function
  private.own_people(uuid, date, text),
  private.left_out(uuid, uuid[], timestamptz, uuid[]), private.eaters(uuid, uuid[], timestamptz, uuid[]),
  private.dish_people(public.meal_plan_entry), private.lock_plan(uuid), private.settle_meal(uuid, date, text, uuid[], uuid[]),
  private.dish_variant(uuid, jsonb), public.plan_meals(uuid, jsonb), public.remove_meals(uuid, uuid[])
  to authenticated, service_role;
