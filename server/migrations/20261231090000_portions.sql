-- How much each person eats, and how much a cooked dish weighs (#60).

alter table public.member
  -- 0.5 to 2 in quarters. Null: nobody said, which counts as 1.
  add column portion numeric(3, 2) constraint member_portion check (portion between 0.5 and 2 and portion * 4 = trunc(portion * 4));

comment on column public.member.portion is
  'Servings this person eats of a dish, 0.5 to 2 in steps of 0.25. Set by hand, by anyone in the household. Null counts as 1.';

-- For every member of the same household: whoever cooks knows how much the others eat. Diets and allergies stay each
-- person's own, so this isn't a policy, which would open the whole row. Says whether there is such a member.
create function public.set_portion(person uuid, size numeric) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.member m set portion = size
  where m.user_id = person and m.household_id in (select private.user_household_ids());
  return found;
end;
$$;

revoke all on function public.set_portion(uuid, numeric) from public, anon;
grant execute on function public.set_portion(uuid, numeric) to authenticated;

alter table public.meal_plan_entry
  add column cooked_amount integer constraint meal_plan_entry_cooked_amount check (cooked_amount between 1 and 50000),
  add column cooked_unit text constraint meal_plan_entry_cooked_unit check (cooked_unit in ('g', 'ml')),
  add column cooked_servings smallint constraint meal_plan_entry_cooked_servings check (cooked_servings between 1 and 100),
  add constraint meal_plan_entry_cooked_both check ((cooked_amount is null) = (cooked_unit is null));

comment on column public.meal_plan_entry.cooked_amount is
  'What the whole cooked dish came to, without the pot, in cooked_unit. Typed by whoever cooks, to share it out. Null: not said.';
comment on column public.meal_plan_entry.cooked_servings is
  'How many servings were really cooked, when not as many as planned. What was planned stays in servings.';
