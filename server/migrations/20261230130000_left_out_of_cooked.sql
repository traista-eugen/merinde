-- Whoever was left out of a dish that is cooked stays left out, as long as anyone it was cooked for is still there.
-- Before, "nobody is left, so it is for everyone" looked only at those who were there when the names were given: once
-- they had all gone, someone who had joined since and eaten the dish no longer counted, and the others were on it again.

drop function private.left_out(uuid, uuid[], timestamptz, uuid[]);
create function private.left_out(
  p_household_id uuid, named uuid[], planned_at timestamptz, own uuid[] default '{}', cooked_at timestamptz default null) returns uuid[]
language sql
stable
set search_path = ''
as $$
  select case when own = '{}' and bool_and(is_out or joined_at > planned_at)
      and not coalesce(bool_or(not is_out and joined_at <= left_out.cooked_at), false) then '{}'
    else coalesce(array_agg(user_id order by user_id) filter (where is_out), '{}') end
  from (
    select m.user_id, m.joined_at, coalesce(m.user_id = any (named), false) and m.joined_at <= planned_at as is_out
    from public.member m
    where m.household_id = p_household_id and m.user_id <> all (own)
  ) as members
$$;
revoke all on function private.left_out(uuid, uuid[], timestamptz, uuid[], timestamptz) from public, anon;
grant execute on function private.left_out(uuid, uuid[], timestamptz, uuid[], timestamptz) to authenticated, service_role;

-- As before, but with when it was cooked.
create or replace function private.dish_people(e public.meal_plan_entry)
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
    select case when e.dish = 0 then private.left_out(e.household_id, e.left_out, e.named_at, p.own, e.cooked_at) else '{}' end as out_
  ) as o
  cross join lateral (
    select case when e.dish = 0 then private.eaters(e.household_id, o.out_, e.cooked_at, p.own) else p.mine end as eaters
  ) as s
$$;
