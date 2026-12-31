-- Your own photos on a recipe (#117) and on its steps (#118): docs/recipe-photos.md.
--   recipe.cover_photo_id, recipe_variant.cover_photo_id  null: none of its own
--   recipe_photo        a photo of a recipe's steps, with its caption
--   recipe_photo_place  on which step it is, in every version that has it
-- Whoever saves a version doesn't have to think of photos: triggers carry them over, so none can be forgotten.

alter table public.recipe
  add column cover_photo_id uuid,
  add foreign key (cover_photo_id, household_id) references public.photo (id, household_id) on delete set null (cover_photo_id);
alter table public.recipe_variant
  add column cover_photo_id uuid,
  add foreign key (cover_photo_id, household_id) references public.photo (id, household_id) on delete set null (cover_photo_id);
create index on public.recipe (cover_photo_id);
create index on public.recipe_variant (cover_photo_id);
comment on column public.recipe_variant.cover_photo_id is 'Null: it shows the recipe''s.';

alter table public.recipe_version
  add unique (id, household_id),
  add column from_steps smallint[],
  add column restored_from integer;
comment on column public.recipe_version.from_steps is 'For each step, which one of the version before it was, from 1, or null. An old step is there once at most. Null in version 1. A trigger brings what is saved here in order.';
comment on column public.recipe_version.restored_from is 'The number of the version this one brings back, with its photos.';

create table public.recipe_photo (
  photo_id uuid not null,
  household_id uuid not null references public.household (id) on delete cascade,
  recipe_id uuid not null,
  caption text check (caption = btrim(caption) and char_length(caption) between 1 and 120),
  primary key (household_id, photo_id),
  foreign key (photo_id, household_id) references public.photo (id, household_id) on delete cascade,
  foreign key (recipe_id, household_id) references public.recipe (id, household_id) on delete cascade
);
create index on public.recipe_photo (recipe_id);

create table public.recipe_photo_place (
  photo_id uuid not null,
  household_id uuid not null references public.household (id) on delete cascade,
  recipe_version_id uuid not null,
  step smallint check (step > 0),
  position integer not null,
  primary key (recipe_version_id, photo_id),
  foreign key (photo_id, household_id) references public.recipe_photo (photo_id, household_id) on delete cascade,
  foreign key (recipe_version_id, household_id) references public.recipe_version (id, household_id) on delete cascade
);
create index on public.recipe_photo_place (household_id, photo_id);
comment on column public.recipe_photo_place.step is 'From 1. Null: it belongs to no step of this version, and shows under Other photos.';

do $$
declare
  t text;
begin
  foreach t in array array['recipe_photo', 'recipe_photo_place'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated, service_role', t);
    execute format('grant select, insert, delete on public.%I to authenticated', t);
    execute format('create policy "Members manage their household''s rows" on public.%I
      for all to authenticated
      using (household_id in (select private.user_household_ids()))
      with check (household_id in (select private.user_household_ids()))', t);
    execute format('create trigger tell_added after insert on public.%I
      referencing new table as changed for each statement execute function private.tell_household()', t);
    execute format('create trigger tell_changed after update on public.%I
      referencing new table as changed for each statement execute function private.tell_household()', t);
    execute format('create trigger tell_deleted after delete on public.%I
      referencing old table as changed for each statement execute function private.tell_household()', t);
  end loop;
end;
$$;
grant update (caption) on public.recipe_photo to authenticated;
grant update (step, position) on public.recipe_photo_place to authenticated;

-- What the hourly clean-up may not delete (20261231150000_photos.sql). Whatever else shows a photo of a recipe one day
-- has to be added here, or its photos are deleted after a day.
create or replace function private.photo_is_used(one public.photo) returns boolean
language sql
stable
set search_path = ''
as $$
  select case one.kind when 'recipe' then
    exists (select 1 from public.recipe r where r.cover_photo_id = one.id and r.household_id = one.household_id)
    or exists (select 1 from public.recipe_variant v where v.cover_photo_id = one.id and v.household_id = one.household_id)
    or exists (select 1 from public.recipe_photo_place p where p.photo_id = one.id and p.household_id = one.household_id)
  end
$$;

---------------------------------------------------------------------------------------------------
-- Which step is which.

create function private.step_texts(content jsonb) returns text[]
language sql
immutable
set search_path = ''
as $$
  select coalesce(array_agg(lower(btrim(regexp_replace(coalesce(s.step, ''), '\s+', ' ', 'g'))) order by s.n), '{}')
  from jsonb_array_elements_text(case jsonb_typeof(content -> 'steps') when 'array' then content -> 'steps' else '[]' end)
    with ordinality s(step, n)
$$;

-- For each step of the new content, which old one it is. The same text decides, if both have it once; otherwise what is
-- said, if there is such a step and no other new one has it.
create function private.steps_from(old_content jsonb, new_content jsonb, said smallint[]) returns smallint[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  old_steps text[] := private.step_texts(old_content);
  new_steps text[] := private.step_texts(new_content);
  result smallint[] := array_fill(null::smallint, array[cardinality(new_steps)]);
begin
  for n in 1 .. cardinality(new_steps) loop
    if cardinality(array_positions(new_steps, new_steps[n])) = 1 and cardinality(array_positions(old_steps, new_steps[n])) = 1 then
      result[n] := array_position(old_steps, new_steps[n]);
    end if;
  end loop;
  for n in 1 .. cardinality(new_steps) loop
    if result[n] is null and said[n] between 1 and cardinality(old_steps) and array_position(result, said[n]) is null then
      result[n] := said[n];
    end if;
  end loop;
  return result;
end;
$$;

-- Where an old step is now. Null for none; array_position alone would look for a null in the list.
create function private.step_now(from_steps smallint[], old_step integer) returns integer
language sql
immutable
set search_path = ''
as $$ select case when old_step is not null then array_position(from_steps, old_step::smallint) end $$;

create function private.newest_version(p_variant_id uuid, below integer default null) returns public.recipe_version
language sql
stable
set search_path = ''
as $$
  select n from public.recipe_version n
  where n.recipe_variant_id = p_variant_id and (below is null or n.version < below)
  order by n.version desc limit 1
$$;

---------------------------------------------------------------------------------------------------
-- Putting photos in their places.

-- Puts a photo last on a step, or among the other photos when the step has 5. The lock waits for someone who deletes the
-- photo: then there is nothing to place, and a paid answer of the AI isn't lost for it.
create function private.place_photo(home uuid, p_version_id uuid, p_photo_id uuid, p_step integer) returns void
language plpgsql
set search_path = ''
as $$
declare
  its_step integer := p_step;
begin
  perform 1 from public.photo p where p.id = p_photo_id and p.household_id = home for key share;
  if not found then
    return;
  end if;
  if (select count(*) >= 5 from public.recipe_photo_place p where p.recipe_version_id = p_version_id and p.step = its_step) then
    its_step := null;
  end if;
  insert into public.recipe_photo_place (photo_id, household_id, recipe_version_id, step, position)
  select p_photo_id, home, p_version_id, its_step, coalesce(max(p.position), 0) + 1
  from public.recipe_photo_place p
  where p.recipe_version_id = p_version_id and p.step is not distinct from its_step;
end;
$$;

create function private.know_steps() returns trigger
language plpgsql
set search_path = ''
as $$
declare
  before public.recipe_version := private.newest_version(new.recipe_variant_id, new.version);
begin
  new.from_steps := case when before.id is not null then private.steps_from(before.content, new.content, new.from_steps) end;
  return new;
end;
$$;

-- Every photo of the version before gets a place in the new one. One that brings back an older version has that one's
-- places; photos added since go to their step as in any other version.
create function private.carry_photos() returns trigger
language plpgsql
set search_path = ''
as $$
declare
  before uuid := (private.newest_version(new.recipe_variant_id, new.version)).id;
  one record;
begin
  for one in
    select p.photo_id, back.photo_id is not null as is_back,
      case when back.photo_id is not null then back.step else private.step_now(new.from_steps, p.step) end as step
    from public.recipe_photo_place p
    left join public.recipe_version restored
      on restored.recipe_variant_id = new.recipe_variant_id and restored.version = new.restored_from
    left join public.recipe_photo_place back on back.recipe_version_id = restored.id and back.photo_id = p.photo_id
    where p.recipe_version_id = before
    order by is_back desc, case when back.photo_id is not null then back.step else p.step end nulls last, coalesce(back.position, p.position)
  loop
    perform private.place_photo(new.household_id, new.id, one.photo_id, one.step);
  end loop;
  return null;
end;
$$;

update public.recipe_version v
set from_steps = private.steps_from((private.newest_version(v.recipe_variant_id, v.version)).content, v.content, null)
where v.version > (select min(n.version) from public.recipe_version n where n.recipe_variant_id = v.recipe_variant_id);

create trigger know_steps before insert on public.recipe_version
  for each row execute function private.know_steps();
create trigger carry_photos after insert on public.recipe_version
  for each row execute function private.carry_photos();

-- Locks a variant, as whoever saves a version of it does, so that nobody misses the other's work. The recipe comes
-- first, as in create_recipe_variant(), and a photo last.
create function private.lock_variant(p_variant_id uuid) returns public.recipe_variant
language plpgsql
set search_path = ''
as $$
declare
  one public.recipe_variant;
begin
  perform 1 from public.recipe r
  where r.id = (select v.recipe_id from public.recipe_variant v where v.id = p_variant_id) for key share;
  select * into one from public.recipe_variant v where v.id = p_variant_id for update;
  if not found then
    raise exception 'no such variant' using errcode = 'P0002';
  end if;
  return one;
end;
$$;

-- Adds a photo to the step of the version it was taken for, and follows it from there to the newest one. It is never
-- refused for its place: without a step, or where there is no room, it goes to the other photos. Sent again, it stays
-- where it is by now.
create function public.add_step_photo(p_variant_id uuid, p_version_id uuid, p_photo_id uuid, p_step integer, p_caption text default null)
returns void
language plpgsql
set search_path = ''
as $$
declare
  its public.recipe_variant := private.lock_variant(p_variant_id);
  taken integer;
  one record;
  its_step integer;
  steps integer[] := '{}'; -- by the number of the version
begin
  select n.version into taken from public.recipe_version n where n.id = p_version_id and n.recipe_variant_id = its.id;
  if not found then
    raise exception 'no such version' using errcode = 'P0002';
  end if;
  perform 1 from public.photo p
  where p.id = p_photo_id and p.household_id = its.household_id and p.kind = 'recipe' for key share;
  if not found then
    raise exception 'no such photo' using errcode = 'P0002';
  end if;

  insert into public.recipe_photo (photo_id, household_id, recipe_id, caption)
  values (p_photo_id, its.household_id, its.recipe_id, p_caption)
  on conflict (household_id, photo_id) do nothing;
  if not exists (
    select 1 from public.recipe_photo p
    where p.photo_id = p_photo_id and p.household_id = its.household_id and p.recipe_id = its.recipe_id
  ) then
    raise exception 'The photo belongs to another recipe' using errcode = '22023';
  end if;
  if exists (
    select 1 from public.recipe_photo_place p join public.recipe_version n on n.id = p.recipe_version_id
    where p.photo_id = p_photo_id and n.recipe_variant_id = its.id
  ) then
    return;
  end if;

  for one in
    select n.id, n.version, n.from_steps, n.restored_from, cardinality(private.step_texts(n.content)) as steps,
      (select count(*) from public.recipe_photo_place p where p.recipe_version_id = n.id) as photos
    from public.recipe_version n
    where n.recipe_variant_id = its.id and n.version >= taken
    order by n.version
  loop
    its_step := case
      when one.version = taken then case when p_step between 1 and one.steps then p_step end
      when one.restored_from >= taken then steps[one.restored_from]
      else private.step_now(one.from_steps, its_step)
    end;
    steps[one.version] := its_step;
    perform private.place_photo(its.household_id, one.id, p_photo_id, case when one.photos < 60 then its_step end);
  end loop;
end;
$$;

-- Moves a photo to another step of the newest version, or to the other photos (null).
create function public.move_step_photo(p_variant_id uuid, p_version_id uuid, p_photo_id uuid, p_step integer) returns void
language plpgsql
set search_path = ''
as $$
declare
  its public.recipe_variant := private.lock_variant(p_variant_id);
  newest public.recipe_version := private.newest_version(its.id);
  now_on integer;
begin
  if newest.id is distinct from p_version_id then
    raise exception 'there is a newer version' using errcode = 'PT409';
  end if;
  if p_step not between 1 and cardinality(private.step_texts(newest.content)) then
    raise exception 'The version has no such step' using errcode = '22023';
  end if;
  select p.step into now_on from public.recipe_photo_place p where p.recipe_version_id = newest.id and p.photo_id = p_photo_id;
  if not found then
    raise exception 'no such photo' using errcode = 'P0002';
  end if;
  if now_on is not distinct from p_step then
    return;
  end if;
  if (select count(*) >= 5 from public.recipe_photo_place p where p.recipe_version_id = newest.id and p.step = p_step) then
    raise exception 'the step is full' using errcode = 'PT409';
  end if;
  update public.recipe_photo_place p
  set step = p_step, position = 1 + (
    select coalesce(max(o.position), 0) from public.recipe_photo_place o
    where o.recipe_version_id = newest.id and o.step is not distinct from p_step
  )
  where p.recipe_version_id = newest.id and p.photo_id = p_photo_id;
end;
$$;

-- "Only from this variant": takes a photo off all versions of one variant, and off its own cover. Something else must
-- show it, another variant's steps or any other cover, or it would be deleted within a day though nobody asked for that.
-- The photo is locked, so two variants can't each count on the other.
create function public.take_off_photo(p_variant_id uuid, p_photo_id uuid) returns void
language plpgsql
set search_path = ''
as $$
declare
  its public.recipe_variant := private.lock_variant(p_variant_id);
begin
  perform 1 from public.photo p where p.id = p_photo_id and p.household_id = its.household_id for no key update;
  if its.cover_photo_id is distinct from p_photo_id and not exists (
    select 1 from public.recipe_photo_place p join public.recipe_version n on n.id = p.recipe_version_id
    where p.photo_id = p_photo_id and n.recipe_variant_id = its.id
  ) then
    return;
  end if;
  if not exists (
    select 1 from public.recipe_photo_place p join public.recipe_version n on n.id = p.recipe_version_id
    where p.photo_id = p_photo_id and p.household_id = its.household_id and n.recipe_variant_id <> its.id
  )
  and not exists (select 1 from public.recipe r where r.cover_photo_id = p_photo_id and r.household_id = its.household_id)
  and not exists (
    select 1 from public.recipe_variant v
    where v.cover_photo_id = p_photo_id and v.household_id = its.household_id and v.id <> its.id
  ) then
    raise exception 'nothing else shows the photo' using errcode = 'PT409';
  end if;
  delete from public.recipe_photo_place p using public.recipe_version n
  where n.id = p.recipe_version_id and n.recipe_variant_id = its.id and p.photo_id = p_photo_id;
  update public.recipe_variant v set cover_photo_id = null where v.id = its.id and v.cover_photo_id = p_photo_id;
end;
$$;

-- As in 20261229120000_step_times.sql, and the new variant gets the photos of the steps whose text is unchanged. The
-- others may show another dish.
drop function public.create_recipe_variant(uuid, uuid, text, jsonb, text, jsonb);
create function public.create_recipe_variant(
  p_household_id uuid,
  p_recipe_id uuid,
  p_name text,
  p_content jsonb,
  p_change_note text default null,
  p_step_times jsonb default null,
  p_from_version uuid default null
) returns table (variant_id uuid, variant_name text, version_id uuid, saved_at timestamptz)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  base text := btrim(p_name);
  n integer := 1;
  one record;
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

  for one in
    select p.photo_id, private.step_now(private.steps_from(source.content, p_content, null), p.step) as step
    from public.recipe_version source
    join public.recipe_variant v on v.id = source.recipe_variant_id and v.recipe_id = p_recipe_id
    join public.recipe_photo_place p on p.recipe_version_id = source.id
    where source.id = p_from_version
    order by p.step, p.position
  loop
    if one.step is not null then
      perform private.place_photo(p_household_id, version_id, one.photo_id, one.step);
    end if;
  end loop;

  return next;
end;
$$;
comment on function public.create_recipe_variant is 'Creates a variant of a recipe with its version 1 in one transaction, and with the photos of the steps it has in common with p_from_version. A name the recipe already has gets a number. Errors: 42501 not signed in, P0002 no such recipe in that household, 23514 empty name or step times that don''t fit the steps, 22023 content not an object.';

revoke all on function
  private.step_texts(jsonb), private.steps_from(jsonb, jsonb, smallint[]), private.step_now(smallint[], integer),
  private.newest_version(uuid, integer), private.place_photo(uuid, uuid, uuid, integer), private.know_steps(),
  private.carry_photos(), private.lock_variant(uuid), public.add_step_photo(uuid, uuid, uuid, integer, text),
  public.move_step_photo(uuid, uuid, uuid, integer), public.take_off_photo(uuid, uuid),
  public.create_recipe_variant(uuid, uuid, text, jsonb, text, jsonb, uuid)
  from public, anon, authenticated, service_role;
grant execute on function
  private.step_texts(jsonb), private.steps_from(jsonb, jsonb, smallint[]), private.step_now(smallint[], integer),
  private.newest_version(uuid, integer), private.place_photo(uuid, uuid, uuid, integer), private.lock_variant(uuid),
  public.add_step_photo(uuid, uuid, uuid, integer, text), public.move_step_photo(uuid, uuid, uuid, integer),
  public.take_off_photo(uuid, uuid), public.create_recipe_variant(uuid, uuid, text, jsonb, text, jsonb, uuid)
  to authenticated;
