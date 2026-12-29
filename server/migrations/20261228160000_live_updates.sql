-- Live updates (#94): tells the program, on commit, what the phones should read again. The program listens on
-- the channel merinde_live and passes it on (internal/live). A message is a word and an id:
--   pantry_item, shopping_list_item, meal_plan_entry, member or recipe, and the household whose rows changed.
--     recipe stands for its variants and versions too
--   session, and one that ended
--   left, and the user who left their household
-- Never what changed. However many rows one change touches, Postgres sends the same message once.

create function private.tell_household() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform pg_catalog.pg_notify(
    'merinde_live', case when tg_table_name like 'recipe%' then 'recipe' else tg_table_name end || ' ' || c.household_id)
  from (select distinct household_id from changed) c;
  return null;
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array['pantry_item', 'shopping_list_item', 'meal_plan_entry', 'member',
                          'recipe', 'recipe_variant', 'recipe_version'] loop
    execute format('create trigger tell_added after insert on public.%I
      referencing new table as changed for each statement execute function private.tell_household()', t);
    execute format('create trigger tell_changed after update on public.%I
      referencing new table as changed for each statement execute function private.tell_household()', t);
    execute format('create trigger tell_deleted after delete on public.%I
      referencing old table as changed for each statement execute function private.tell_household()', t);
  end loop;
end;
$$;

-- An open stream has to end with the session it belongs to, and when its user leaves the household.
create function private.tell_ended() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_table_name = 'member' then
    perform pg_catalog.pg_notify('merinde_live', 'left ' || old.user_id);
  else
    perform pg_catalog.pg_notify('merinde_live', 'session ' || old.id);
  end if;
  return null;
end;
$$;

create trigger tell_ended after delete on public.member
  for each row execute function private.tell_ended();
create trigger tell_ended after delete on auth.sessions
  for each row execute function private.tell_ended();
