-- Saves a new variant and its version 1 in one step (#5), next to the variants a recipe has.
-- Runs with the caller's rights (security invoker), like create_recipe.

create function public.create_recipe_variant(
  p_household_id uuid,
  p_recipe_id uuid,
  p_name text,
  p_content jsonb,
  p_change_note text default null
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

  insert into public.recipe_version (household_id, recipe_variant_id, version, content, change_note)
  values (p_household_id, variant_id, 1, p_content, p_change_note)
  returning id, created_at into version_id, saved_at;

  return next;
end;
$$;

revoke all on function public.create_recipe_variant(uuid, uuid, text, jsonb, text) from public, anon;
grant execute on function public.create_recipe_variant(uuid, uuid, text, jsonb, text)
  to authenticated;

comment on function public.create_recipe_variant is 'Creates a variant of a recipe with its version 1 in one transaction. A name the recipe already has gets a number. Errors: 42501 not signed in, P0002 no such recipe in that household, 23514 empty name, 22023 content not an object.';
