-- Separate food at the same meal (issue #133).
begin;
create extension if not exists pgtap with schema extensions;
select plan(107);

insert into auth.users (id, email) select (repeat(n::text, 8) || '-0000-0000-0000-000000000000')::uuid, n || '@example.test' from generate_series(1, 5) n;
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.recipe (id, household_id, title, cover_colour) values
  ('00000000-0000-0000-0000-0000000000a0', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Food', 1);

-- Ana, Ioana and Mihai are the household. Eva joins later, and Bogdan has his own.
create table pg_temp.persons (id uuid, name text);
insert into pg_temp.persons select (repeat(n::text, 8) || '-0000-0000-0000-000000000000')::uuid, name
from unnest(array['Ana', 'Ioana', 'Mihai', 'Eva', 'Bogdan']) with ordinality as p (name, n);
create table pg_temp.recipes (id uuid, name text);
insert into pg_temp.recipes select ('00000000-0000-0000-0000-0000000000a' || n)::uuid, name
from unnest(array['soup', 'pasta', 'rice', 'cake']) with ordinality as f (name, n);
insert into public.recipe_variant (id, household_id, recipe_id, name)
select id, 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000a0', name from pg_temp.recipes;
grant select on pg_temp.persons, pg_temp.recipes to authenticated;
insert into public.member (household_id, user_id) select 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', id from pg_temp.persons where name = 'Bogdan';

create function pg_temp.who(names text) returns uuid[] language sql as $$
  select coalesce(array_agg(p.id order by p.id), '{}') from regexp_split_to_table(names, ' ') n join pg_temp.persons p on p.name = n
$$;
-- Starts again with an empty plan and these members. They were there before anything else, unless they come later.
create function pg_temp.start(names text default 'Ana Ioana Mihai') returns void language sql as $$
  delete from public.meal_plan_entry;
  delete from public.member where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
  insert into public.member (household_id, user_id, joined_at)
  select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, now() - interval '1 day' from unnest(pg_temp.who(names)) id
$$;
create function pg_temp.join_later(names text) returns void language sql as $$
  insert into public.member (household_id, user_id, joined_at)
  select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, now() + interval '1 hour' from unnest(pg_temp.who(names)) id
$$;
create function pg_temp.leave(names text) returns void language sql as $$
  delete from public.member where user_id = any (pg_temp.who(names))
$$;
create function pg_temp.dish(food text) returns uuid language sql as $$
  select e.id from public.meal_plan_entry e join pg_temp.recipes f on f.id = e.recipe_variant_id where f.name = food and e.meal = 'dinner'
$$;
create function pg_temp.cook(food text) returns void language sql as $$
  update public.meal_plan_entry set cooked_at = now() where id = pg_temp.dish(food)
$$;
-- 'soup' is a recipe, and '=soup' the dish that is there already.
create function pg_temp.spec(food text) returns jsonb language sql as $$
  select case when food like '=%' then jsonb_build_object('id', pg_temp.dish(substr(food, 2)))
    else jsonb_build_object('variant_id', (select id from pg_temp.recipes where name = food), 'servings', 1) end
$$;
-- Plans dinner as Ana: a shared dish, who is left out of it, and own dishes such as {"pasta": "Ioana"}, in place of what
-- is there.
create function pg_temp.plan(shared text, away text default '', own jsonb default '{}', rest jsonb default '{}') returns text language sql as $$
  select string_agg(distinct case when planned then 'planned' else kept end, ' ')
  from public.plan_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', jsonb_build_array(jsonb_build_object(
    'planned_on', '2026-10-30', 'meal', 'dinner', 'left_out', to_jsonb(pg_temp.who(away)),
    'replaces', (select coalesce(jsonb_agg(id), '[]') from public.meal_plan_entry where meal = 'dinner'),
    'own_dishes', (select coalesce(jsonb_agg(pg_temp.spec(key) || jsonb_build_object('for_people', to_jsonb(pg_temp.who(value))) order by key), '[]')
      from jsonb_each_text(own))) || pg_temp.spec(shared) || rest))
$$;
create function pg_temp.remove(foods text) returns void language sql as $$
  select public.remove_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', array(select pg_temp.dish(f) from regexp_split_to_table(foods, ' ') f))
$$;
create function pg_temp.names(ids uuid[]) returns text language sql as $$
  select case when ids is not null then coalesce(string_agg(name, ' ' order by id), 'nobody') end from pg_temp.persons where id = any (ids)
$$;
-- Every dish with who eats it, and then who is left out.
create function pg_temp.shown() returns text language sql as $$
  select coalesce(string_agg(
    concat(coalesce(f.name, 'deleted'), case when e.cooked_at is not null then '*' end, ': ',
      coalesce(pg_temp.names(p.eaters), 'everyone')), ', ' order by e.dish)
    || coalesce('; out: ' || pg_temp.names(max(p.left_out) filter (where p.left_out <> '{}')), ''), 'nothing')
  from public.meal_plan_entry e cross join lateral private.dish_people(e) p left join pg_temp.recipes f on f.id = e.recipe_variant_id
  where e.meal = 'dinner'
$$;
create function pg_temp.is_shared(food text) returns boolean language sql as $$
  select dish = 0 and for_people is null from public.meal_plan_entry where id = pg_temp.dish(food)
$$;
create temp table was (name text, id uuid);
set local merinde.user_id to '11111111-0000-0000-0000-000000000000';

-- Planning
select pg_temp.start();
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana"}'), 'planned', 'a shared dish and an own one');
select is(pg_temp.shown(), 'soup: Ana Mihai, pasta: Ioana', 'everyone has one of them');
select is((select left_out from public.meal_plan_entry where dish = 0), '{}', 'who has an own dish isn''t stored as left out');
insert into was select 'soup', pg_temp.dish('soup') union all select 'pasta', pg_temp.dish('pasta');
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Mihai"}'), 'planned', 'a third dish');
select is(pg_temp.shown(), 'soup: Ana, pasta: Ioana, rice: Mihai', 'leaves one person each');
select is((select count(*)::int from was where id = pg_temp.dish(name)), 2, 'the dishes that didn''t change keep their entry');
select is(pg_temp.plan('=soup', '', '{"cake": "Ioana", "=rice": "Mihai"}'), 'planned', 'only one of them changes');
select is(pg_temp.shown(), 'soup: Ana, cake: Ioana, rice: Mihai', 'and the others stay in their place');
select is(pg_temp.plan('=soup', '', '{"cake": "Ioana Mihai"}'), 'planned', 'someone joins another''s dish');
select is(pg_temp.shown(), 'soup: Ana, cake: Ioana Mihai', 'and has only that');
select is(pg_temp.plan('=soup', 'Mihai', '{"cake": "Ioana"}'), 'planned', 'or doesn''t eat');
select is(pg_temp.shown(), 'soup: Ana, cake: Ioana; out: Mihai', 'which is something else than an own dish');
select is(pg_temp.plan('=soup', '', '{"cake": "Mihai"}'), 'planned', 'from left out to an own dish');
select is(pg_temp.shown(), 'soup: Ana Ioana, cake: Mihai', 'and from an own dish to the shared one');
select throws_ok($$select pg_temp.plan('=soup', '', '{"cake": "Mihai Ioana", "rice": "Mihai"}')$$, '22023', null, 'nobody has two own dishes');
select throws_ok($$select pg_temp.plan('=soup', 'Mihai', '{"cake": "Mihai"}')$$, '22023', null, 'nor an own one without eating');
select throws_ok($$select pg_temp.plan('=soup', '', '{"cake": "Mihai", "rice": "Ioana", "pasta": "Ana"}')$$, '22023', null, 'at most two own dishes');
select throws_ok($$select pg_temp.plan('=soup', '', '{"cake": ""}')$$, '22023', null, 'an own dish is for someone');
select throws_ok($$select pg_temp.plan('soup', '', '{}', '{"own_dishes": [{"variant_id": "00000000-0000-0000-0000-0000000000a2"}]}')$$, '22023', null, 'by name');
select is(pg_temp.plan('=soup', '', '{"cake": "Bogdan"}'), 'planned', 'someone who isn''t in the household');
select is(pg_temp.shown(), 'soup: everyone', 'gets no dish');

-- Nobody left on the shared one
select pg_temp.start('Ana Ioana');
select is(pg_temp.plan('soup', 'Ana', '{"pasta": "Ioana"}'), 'planned', 'nobody would eat the shared dish');
select is(pg_temp.shown(), 'pasta: Ioana; out: Ana', 'so the own one takes its place');
select ok(pg_temp.is_shared('pasta'), 'it is the shared one');
select pg_temp.join_later('Eva');
select is(pg_temp.shown(), 'pasta: Ioana Eva; out: Ana', 'and whoever joins later is on it');
select pg_temp.start();
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Ana Mihai"}'), 'planned', 'everyone has an own dish');
select is(pg_temp.shown(), 'pasta: Ioana, rice: Ana Mihai', 'then the first becomes the shared one, and nobody is on two');
select is((select left_out from public.meal_plan_entry where dish = 0), '{}', 'nor stored as left out');

-- Joining and leaving
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Mihai"}');
select pg_temp.join_later('Eva');
select is(pg_temp.shown(), 'soup: Ana Eva, pasta: Ioana, rice: Mihai', 'whoever joins is on the shared dish');
select pg_temp.leave('Ioana');
select is(pg_temp.shown(), 'soup: Ana Eva, rice: Mihai', 'the dish of someone who leaves goes');
select pg_temp.join_later('Ioana');
select is(pg_temp.shown(), 'soup: Ana Ioana Eva, rice: Mihai', 'and who comes back is on the shared one');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana Mihai"}');
select pg_temp.leave('Mihai');
select pg_temp.join_later('Mihai');
select is(pg_temp.shown(), 'soup: Ana Mihai, pasta: Ioana', 'also when the dish is still there for someone else');
select pg_temp.start();
select pg_temp.plan('soup', 'Mihai', '{"pasta": "Ioana"}');
select pg_temp.leave('Ana');
select is(pg_temp.shown(), 'pasta: Ioana; out: Mihai', 'the last one on the shared dish leaves: the own one takes its place, and left out by name stays');
select pg_temp.join_later('Eva Ana');
select is(pg_temp.shown(), 'pasta: Ana Ioana Eva; out: Mihai', 'and who joins then is on it');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Mihai"}');
select pg_temp.leave('Ana Ioana');
select is(pg_temp.shown(), 'rice: everyone', 'two leave at once');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select pg_temp.cook('pasta');
select pg_temp.leave('Ioana');
select is(pg_temp.shown(), 'soup: everyone, pasta*: nobody', 'a cooked own dish stays when its people leave, for nobody');
select pg_temp.join_later('Ioana');
select is(pg_temp.shown(), 'soup: everyone, pasta*: nobody', 'also when they come back: they are on the shared one');
select pg_temp.leave('Ioana');
select is(pg_temp.plan('rice', '', '{"=pasta": ""}'), 'planned', 'and the rest of the meal can still change');
select is(pg_temp.shown(), 'rice: everyone, pasta*: nobody', 'around it');

select pg_temp.start();
select pg_temp.plan('soup', 'Ana');
update public.meal_plan_entry set cooked_at = now() - interval '1 hour';
select pg_temp.leave('Ioana Mihai');
select is(pg_temp.shown(), 'soup*: everyone', 'nobody is left but who was left out: they count');
insert into public.member (household_id, user_id) select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id from pg_temp.persons where name = 'Eva';
select is(pg_temp.plan('=soup', '', '{"pasta": "Eva"}'), 'planned', 'and then someone gets an own dish');
select is(pg_temp.shown(), 'soup*: Ana, pasta: Eva', 'they still count, as nobody asked again');

-- Cooked dishes
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select pg_temp.cook('soup');
select is(pg_temp.plan('=soup'), 'planned', 'an own dish next to a cooked shared one can go');
select is(pg_temp.shown(), 'soup*: Ana Mihai; out: Ioana', 'but nobody moves to what is cooked');
select is(pg_temp.plan('=soup', '', '{"cake": "Ioana"}'), 'planned', 'they can have another own dish');
select is(pg_temp.shown(), 'soup*: Ana Mihai, cake: Ioana', 'and are on that then');
select is(pg_temp.plan('=soup', '', '{"cake": "Ioana Mihai"}'), 'cooked', 'nobody moves off a cooked dish');
select is(pg_temp.plan('=soup', 'Ana', '{"=cake": "Ioana"}'), 'cooked', 'nor is left out of it');
select is(pg_temp.plan('soup', '', '{"=cake": "Ioana"}'), 'cooked', 'and it is never cooked anew');
select is(pg_temp.plan('rice'), 'cooked', 'nor replaced');
select is(pg_temp.shown(), 'soup*: Ana Mihai, cake: Ioana', 'all that changed nothing');
select pg_temp.remove('cake');
select is(pg_temp.shown(), 'soup*: Ana Mihai; out: Ioana', 'removing an own dish is the same');
select pg_temp.join_later('Eva');
select is(pg_temp.shown(), 'soup*: Ana Mihai; out: Ioana', 'who joins later isn''t on what is cooked');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select pg_temp.cook('soup');
select pg_temp.leave('Ana Mihai');
select is(pg_temp.shown(), 'soup*: nobody, pasta: Ioana', 'everyone who ate the shared dish leaves: who has an own one isn''t brought back');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select pg_temp.cook('pasta');
select is(pg_temp.plan('rice'), 'cooked', 'a cooked own dish has to stay');
select is(pg_temp.plan('rice', '', '{"=pasta": "Ioana Mihai"}'), 'cooked', 'with its people');
select is(pg_temp.plan('rice', '', '{"=pasta": "Ioana"}'), 'planned', 'only the others can change');
select is(pg_temp.shown(), 'rice: Ana Mihai, pasta*: Ioana', 'around it');

select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ana"}');
select pg_temp.cook('soup');
select pg_temp.leave('Ioana Mihai');
select is(pg_temp.plan('rice', '', '{"=soup": "", "=pasta": "Ana"}'), 'cooked', 'a cooked shared dish for nobody can''t be an own one');
select is(pg_temp.shown(), 'soup*: nobody, pasta: Ana', 'and stays');

-- Removing
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Mihai"}');
select pg_temp.remove('pasta');
select is(pg_temp.shown(), 'soup: Ana Ioana, rice: Mihai', 'without their own dish someone is back on the shared one');
select pg_temp.remove('soup');
select is(pg_temp.shown(), 'rice: Mihai; out: Ana Ioana', 'only the shared dish: its people are left out, and an own one takes its place');
select is(pg_temp.plan('soup', '', '{"rice": "Mihai"}'), 'planned', 'Undo');
select is(pg_temp.shown(), 'soup: Ana Ioana, rice: Mihai', 'puts everyone back');
select pg_temp.cook('rice');
select pg_temp.remove('soup');
select is(pg_temp.shown(), 'rice*: Mihai; out: Ana Ioana', 'the same when the own one is cooked');
select is(pg_temp.plan('soup', '', '{"=rice": "Mihai"}'), 'planned', 'and Undo');
select is(pg_temp.shown(), 'soup: Ana Ioana, rice*: Mihai', 'puts that right too');
select pg_temp.remove('soup rice');
select is(pg_temp.shown(), 'nothing', 'or the whole meal');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Mihai"}');
select pg_temp.cook('pasta');
select pg_temp.remove('soup');
select is(pg_temp.shown(), 'rice: Mihai, pasta*: Ioana; out: Ana', 'rather a dish that isn''t cooked takes the place');

-- Whoever changed it meanwhile
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select is(pg_temp.plan('rice', '', '{}', jsonb_build_object('replaces', pg_temp.dish('soup'))), 'changed', 'one id is a meal with one dish');
select is(pg_temp.plan('rice', '', '{}', jsonb_build_object('replaces', jsonb_build_array(pg_temp.dish('soup')))), 'changed', 'and a list has all of them');
select is(pg_temp.plan('rice', '', '{}', '{"replaces": null}'), 'changed', 'it isn''t empty either');
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana"}', '{"replaces": null}'), 'planned', 'sent again after a lost answer');
select is(pg_temp.plan('soup', '', '{"pasta": "Mihai"}', '{"replaces": null}'), 'changed', 'but not for other people');
select is(pg_temp.plan('soup', 'Mihai', '{"pasta": "Ioana"}', '{"replaces": null}'), 'changed', 'or without someone');
select is(pg_temp.shown(), 'soup: Ana Mihai, pasta: Ioana', 'and nothing changed');

-- Sent again when an own dish took the shared place
select pg_temp.start('Ana Ioana');
select pg_temp.plan('soup', 'Ana', '{"pasta": "Ioana"}');
insert into was select 'settled', pg_temp.dish('pasta');
select is(pg_temp.plan('soup', 'Ana', '{"pasta": "Ioana"}', '{"replaces": null}'), 'planned', 'sent again after an own dish took the shared place');
select is(pg_temp.dish('pasta'), (select id from was where name = 'settled'), 'which stays the same entry');
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana"}', '{"replaces": null}'), 'changed', 'but not when Ana would eat the soup');
select is(pg_temp.plan('soup', 'Ana', '{"rice": "Ioana"}', '{"replaces": null}'), 'changed', 'nor for another own dish');
select is(pg_temp.plan('soup', 'Ioana', '{"pasta": "Ana"}', '{"replaces": null}'), 'changed', 'nor for someone else');
update public.meal_plan_entry set named_at = now() - interval '1 hour';
insert into public.member (household_id, user_id) select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id from pg_temp.persons where name = 'Eva';
select is(pg_temp.plan('soup', 'Ana', '{"pasta": "Ioana"}', '{"replaces": null}'), 'changed', 'nor once someone joined, who may be meant to eat the soup');
select is(pg_temp.plan('soup', 'Ana Eva', '{"pasta": "Ioana"}', '{"replaces": null}'), 'changed', 'nor when it leaves them out, as they count in the plan');
select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Ana Mihai"}');
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Ana Mihai"}', '{"replaces": null}'), 'planned', 'the same with a third dish');
select is(pg_temp.plan('pasta', 'Ana', '{"rice": "Mihai"}', '{"replaces": null}'), 'changed', 'which isn''t for others');
select pg_temp.start('Ana Ioana');
select pg_temp.plan('soup', '', '{"rice": "Ioana"}');
select pg_temp.plan('soup', '', '{"pasta": "Ana", "rice": "Ioana"}');
select is(pg_temp.shown(), 'pasta: Ana, rice: Ioana', 'the first own dish is the first of the request, also when another was there before');
select is(pg_temp.plan('soup', '', '{"pasta": "Ana", "rice": "Ioana"}', '{"replaces": null}'), 'planned', 'so sent again it is the same');
select pg_temp.start();
select pg_temp.plan('rice', '', '{"pasta": "Ioana"}');
select is(pg_temp.plan('soup', '', '{"pasta": "Ioana", "rice": "Ana Mihai"}', '{"replaces": null}'), 'changed', 'nor the other one as the shared dish');
select is(pg_temp.shown(), 'rice: Ana Mihai, pasta: Ioana', 'and nothing changed');

select pg_temp.start();
select pg_temp.plan('soup', '', '{"pasta": "Ioana"}');
select throws_ok($$select pg_temp.plan('soup', '', '{}', '{"id": "ffffffff-ffff-ffff-ffff-ffffffffffff", "variant_id": null}')$$, '22023', null, 'a dish that stays has to be there');
delete from public.recipe_variant where name = 'pasta';
select is(pg_temp.plan('soup', '', '{}', '{"title": "Pilaf", "cover_colour": 1, "content": {}, "variant_id": null}'), 'planned', 'a new recipe');
select is((select count(*)::int from public.recipe where title = 'Pilaf'), 1, 'is saved');
delete from public.recipe where title = 'Pilaf';
select is(pg_temp.plan('soup', '', '{}', '{"title": "Pilaf", "cover_colour": 1, "content": {}, "variant_id": null}'), 'planned', 'also in place of one that was deleted');
select is((select count(*)::int from public.recipe where title = 'Pilaf'), 1, 'which isn''t taken for the same');

-- One time for the whole meal, and a cook for each dish
select pg_temp.start();
select pg_temp.plan('soup', '', '{}', '{"ready_at": "18:30", "cook_id": "33333333-0000-0000-0000-000000000000"}');
select pg_temp.plan('=soup', '', '{"cake": "Ioana"}');
create function pg_temp.times() returns text language sql as $$
  select string_agg(concat_ws(' ', case when no_ready_time then 'never' else coalesce(to_char(ready_at, 'HH24:MI'), 'usual') end, coalesce(pg_temp.names(array[cook_id]), '-')), ', ' order by dish)
  from public.meal_plan_entry
$$;
select is(pg_temp.times(), '18:30 Mihai, 18:30 Ana', 'a new own dish has the meal''s time, and whoever planned it as its cook');
select pg_temp.plan('rice', '', '{"cake": "Ioana Mihai"}', '{"no_ready_time": true}');
select is(pg_temp.times(), 'never Mihai, never Ana', 'they change together, and keep their cooks');

-- A dish keeps its cook where it goes.
select pg_temp.start();
select pg_temp.plan('soup', '', '{"rice": "Mihai"}');
update public.meal_plan_entry set cook_id = '33333333-0000-0000-0000-000000000000' where id = pg_temp.dish('rice');
select pg_temp.remove('soup');
select pg_temp.plan('soup', '', '{"=rice": "Mihai"}');
select is(pg_temp.shown(), 'soup: Ana Ioana, rice: Mihai', 'a dish that was the shared one is Mihai''s own again');
select is(pg_temp.times(), 'usual Ana, usual Mihai', 'and he still cooks it, and only that');
select pg_temp.plan('=soup', '', '{"cake": "Ioana", "=rice": "Mihai"}');
update public.meal_plan_entry set cook_id = '22222222-0000-0000-0000-000000000000' where id = pg_temp.dish('cake');
select pg_temp.plan('=soup', '', '{"=rice": "Ioana Mihai"}');
select is(pg_temp.shown(), 'soup: Ana, rice: Ioana Mihai', 'someone joins his dish');
select is(pg_temp.times(), 'usual Ana, usual Mihai', 'which he still cooks, not whoever cooked theirs');

-- Others
set local role authenticated;
set local merinde.user_id to '55555555-0000-0000-0000-000000000000';
select throws_ok($$select public.remove_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '{}')$$, '42501', null, 'another household''s plan can''t be changed');
select lives_ok(
  $$select public.remove_meals('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', array(select id from public.meal_plan_entry))$$, 'nor by its ids');
reset role;
select is((select count(*)::int from public.meal_plan_entry), 2, 'all of it is still there');
set local role anon;
select throws_ok($$select public.remove_meals('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '{}')$$, '42501', null, 'nor without signing in');

reset role;
select throws_ok(
  $$insert into public.meal_plan_entry (household_id, planned_on, meal, dish) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-10-31', 'dinner', 1)$$,
  '23514', null, 'an own dish without people');
select throws_ok(
  $$update public.meal_plan_entry set left_out = for_people where dish = 1$$, '23514', null, 'or with people left out');
select lives_ok($$delete from public.household where id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'$$, 'a household goes with its plan');

select * from finish();
rollback;
