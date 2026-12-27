-- Saves a new recipe in one step (#3): the recipe, its "Original" variant and version 1.
-- Runs with the caller's rights (security invoker), so Row Level Security decides whether
-- they may write to the household, and the triggers stamp created_by from the session.

create function public.create_recipe(
  p_household_id uuid,
  p_title text,
  p_cover_colour smallint,
  p_content jsonb,
  p_change_note text default null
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

  insert into public.recipe_version (household_id, recipe_variant_id, version, content, change_note)
  values (p_household_id, variant_id, 1, p_content, p_change_note)
  returning id into version_id;

  return next;
end;
$$;

revoke all on function public.create_recipe(uuid, text, smallint, jsonb, text) from public, anon;
grant execute on function public.create_recipe(uuid, text, smallint, jsonb, text)
  to authenticated;

comment on function public.create_recipe is 'Creates a recipe with its Original variant and version 1 in one transaction. Errors: 42501 not signed in or not a member of the household, 23514 empty title or cover outside 1-6, 22023 content not an object.';
