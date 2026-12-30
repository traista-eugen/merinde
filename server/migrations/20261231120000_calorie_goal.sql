-- Your own calorie goal, and how much of a shared dish is yours (#132, docs/portions.md section 5, decision 0013).

create table public.calorie_goal (
  user_id uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  kcal smallint not null check (kcal between 1200 and 4500),
  -- How much of the day each meal is, in percent.
  breakfast smallint not null default 25 check (breakfast between 0 and 100),
  lunch smallint not null default 35 check (lunch between 0 and 100),
  dinner smallint not null default 30 check (dinner between 0 and 100),
  snack smallint not null default 10 check (snack between 0 and 100),
  consent_version text not null check (char_length(consent_version) between 1 and 40),
  consented_at timestamptz not null default now(),
  constraint calorie_goal_whole_day check (breakfast + lunch + dinner + snack = 100)
);

comment on table public.calorie_goal is
  'Health data: only the person reads it, not the household, its owner or the backend. The household gets private.worked_out_parts(), the AI private.dish_size(). It belongs to the person, so it stays when they leave a household.';

-- user_id isn't among the columns that can be written: it is always the caller. Not even service_role reads it.
alter table public.calorie_goal enable row level security;
revoke all on public.calorie_goal from anon, authenticated, service_role;
grant select, delete, insert (kcal, breakfast, lunch, dinner, snack, consent_version),
  update (kcal, breakfast, lunch, dinner, snack, consent_version, consented_at) on public.calorie_goal to authenticated;
create policy "Everyone has their own goal" on public.calorie_goal
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- It names the meal and the recipe, not the dish's row: that gets a new id when its servings or people change, or with
-- Undo, and what someone takes of it must not get lost by that. Everyone eats at most one dish of a meal. For another
-- recipe, or while they don't eat it, the row counts for nothing.
create table public.meal_portion (
  household_id uuid not null references public.household (id) on delete cascade,
  user_id uuid not null default auth.uid(),
  planned_on date not null,
  meal text not null check (meal in ('breakfast', 'lunch', 'dinner', 'snack')),
  recipe_variant_id uuid, -- null like that of the dish, when the recipe is deleted
  part numeric(3, 2) not null constraint meal_portion_part check (part between 0.5 and 2 and part * 4 = trunc(part * 4)),
  primary key (household_id, user_id, planned_on, meal),
  foreign key (household_id, user_id) references public.member (household_id, user_id) on delete cascade,
  foreign key (recipe_variant_id, household_id)
    references public.recipe_variant (id, household_id) on delete set null (recipe_variant_id)
);
create index on public.meal_portion (recipe_variant_id);

comment on table public.meal_portion is
  'Servings someone takes of a planned dish, only when they changed them for that meal. Everyone writes their own.';

alter table public.meal_portion enable row level security;
revoke all on public.meal_portion from anon, authenticated, service_role;
grant select, delete, insert (household_id, planned_on, meal, recipe_variant_id, part), update (recipe_variant_id, part)
  on public.meal_portion to authenticated;
grant all on public.meal_portion to service_role;
create policy "Members see who takes how much" on public.meal_portion
  for select to authenticated
  using (household_id in (select private.user_household_ids()));
create policy "Everyone changes their own part, of a dish they eat" on public.meal_portion
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and exists (
    select 1 from public.meal_plan_entry e cross join lateral private.dish_people(e) p
    where e.household_id = meal_portion.household_id and e.planned_on = meal_portion.planned_on and e.meal = meal_portion.meal
      and e.recipe_variant_id is not distinct from meal_portion.recipe_variant_id
      and (p.eaters is null or meal_portion.user_id = any (p.eaters))));

-- What a cooked dish keeps, so that a goal, portion or recipe that changes later doesn't change what was cooked.
alter table public.meal_plan_entry
  add column to_cook smallint check (to_cook > 0),
  add column cooked_parts jsonb,
  add constraint meal_plan_entry_kept_once_cooked check (cooked_at is not null or num_nonnulls(to_cook, cooked_parts) = 0);

comment on column public.meal_plan_entry.servings is 'What to cook, when someone chose it. Null: everyone''s parts together, worked out when it is read.';
comment on column public.meal_plan_entry.to_cook is 'Only of a cooked dish: what there was to cook at that moment.';
comment on column public.meal_plan_entry.cooked_parts is
  'Only of a cooked dish: user id to the servings worked out for them at that moment, without what they changed themselves (meal_portion).';

-- Nobody had a goal so far, so what is cooked was for the portions set by hand. Without a number of servings it was cooked
-- as the recipe says.
update public.meal_plan_entry e set
  to_cook = coalesce(
    e.servings,
    (select case when jsonb_typeof(v.content -> 'servings') = 'number' and (v.content ->> 'servings')::numeric between 1 and 1000
        then (v.content ->> 'servings')::numeric end
      from public.recipe_version v where v.recipe_variant_id = e.recipe_variant_id and v.household_id = e.household_id
      order by v.version desc limit 1),
    least(greatest(ceil(k.together), 1), 20)),
  cooked_parts = k.parts
from (
  select c.id, sum(coalesce(m.portion, 1)) filter (where m.user_id is not null) as together,
    coalesce(jsonb_object_agg(m.user_id, coalesce(m.portion, 1)) filter (where m.user_id is not null), '{}') as parts
  from public.meal_plan_entry c
  cross join lateral private.dish_people(c) p
  left join public.member m on m.household_id = c.household_id and (p.eaters is null or m.user_id = any (p.eaters))
  where c.cooked_at is not null
  group by c.id
) k
where k.id = e.id;

-- What a goal has for a meal.
create function private.meal_kcal(g public.calorie_goal, the_meal text) returns numeric
language sql
immutable
set search_path = ''
as $$
  select g.kcal::numeric * case the_meal when 'breakfast' then g.breakfast when 'lunch' then g.lunch when 'dinner' then g.dinner when 'snack' then g.snack end / 100
$$;

-- How many servings each eater has of these dishes: from their goal, else as set by hand, else 1. `kcal` is what a serving
-- of each dish has, which the program works out; null when nobody knows. This and private.dish_size() are the only ways
-- from a goal to anyone else, so it says nothing but person and part: not where a part comes from, and no calories. Only
-- of dishes in the caller's household.
create function private.worked_out_parts(dishes uuid[], kcal float8[])
returns table (entry_id uuid, user_id uuid, part numeric)
language sql
stable
security definer
set search_path = ''
as $$
  select e.id, m.user_id,
    case when g.kcal is not null and d.kcal > 0
      then least(greatest(round(private.meal_kcal(g, e.meal) / d.kcal::numeric * 4) / 4, 0.5), 2)
      else coalesce(m.portion, 1) end
  from unnest(dishes, kcal) as d (id, kcal)
  join public.meal_plan_entry e on e.id = d.id
  cross join lateral private.dish_people(e) p
  join public.member m on m.household_id = e.household_id and (p.eaters is null or m.user_id = any (p.eaters))
  left join public.calorie_goal g on g.user_id = m.user_id
  where e.household_id in (select private.user_household_ids())
$$;

-- How filling a dish for these people should be, for the AI: one word, from the average of those with a goal. Null when
-- nobody has one, and when only one person eats it: the word would then be about them. A meal that is 0% of someone's day
-- says nothing about how filling it should be.
create function private.dish_size(people uuid[], the_meal text) returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when count(*) < 2 then null when avg(k.kcal) < 450 then 'light' when avg(k.kcal) <= 650 then 'medium' when avg(k.kcal) > 650 then 'hearty' end
  from (
    select nullif(private.meal_kcal(g, the_meal), 0) as kcal
    from public.member m
    left join public.calorie_goal g on g.user_id = m.user_id
    where m.user_id = any (people) and m.household_id in (select private.user_household_ids())
  ) k
$$;

-- What was worked out from someone's goal isn't kept without them, or without the goal: then it is as set by hand.
-- One change to a plan at a time, as in private.leave_dishes(), or two could wait for each other.
create function private.forget_parts(person uuid, home uuid, now jsonb) returns void
language plpgsql
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended('meal_plan ' || home::text, 0));
  update public.meal_plan_entry e set cooked_parts = e.cooked_parts - person::text || forget_parts.now
  where e.household_id = home and e.cooked_parts ? person::text;
end;
$$;

create function private.leave_parts() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.forget_parts(old.user_id, old.household_id, '{}');
  return null;
end;
$$;
create trigger leave_parts after delete on public.member
  for each row execute function private.leave_parts();

-- The others' plans have other parts now. The message only says "the plan", as after any change to it. Without a household
-- there is nobody to tell.
create function private.goal_changed() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  person uuid := coalesce(new.user_id, old.user_id);
  home uuid := (select m.household_id from public.member m where m.user_id = person);
begin
  if home is null then
    return null;
  end if;
  if tg_op = 'DELETE' then
    perform private.forget_parts(person, home,
      (select jsonb_build_object(m.user_id, coalesce(m.portion, 1)) from public.member m where m.user_id = person));
  end if;
  perform pg_catalog.pg_notify('merinde_live', 'meal_plan_entry ' || home);
  return null;
end;
$$;
create trigger goal_added after insert or delete on public.calorie_goal
  for each row execute function private.goal_changed();
create trigger goal_changed after update on public.calorie_goal
  for each row when ((old.kcal, old.breakfast, old.lunch, old.dinner, old.snack) is distinct from (new.kcal, new.breakfast, new.lunch, new.dinner, new.snack))
  execute function private.goal_changed();

-- As before, and a part someone changed is a change to the plan.
create or replace function private.tell_household() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform pg_catalog.pg_notify(
    'merinde_live',
    case when tg_table_name like 'recipe%' then 'recipe' when tg_table_name = 'meal_portion' then 'meal_plan_entry' else tg_table_name end
      || ' ' || c.household_id)
  from (select distinct household_id from changed) c;
  return null;
end;
$$;
create trigger tell_added after insert on public.meal_portion
  referencing new table as changed for each statement execute function private.tell_household();
create trigger tell_changed after update on public.meal_portion
  referencing new table as changed for each statement execute function private.tell_household();
create trigger tell_deleted after delete on public.meal_portion
  referencing old table as changed for each statement execute function private.tell_household();

revoke all on function
  private.meal_kcal(public.calorie_goal, text), private.worked_out_parts(uuid[], float8[]), private.dish_size(uuid[], text),
  private.forget_parts(uuid, uuid, jsonb), private.leave_parts(), private.goal_changed()
  from public, anon, authenticated, service_role;
grant execute on function private.worked_out_parts(uuid[], float8[]), private.dish_size(uuid[], text) to authenticated;
