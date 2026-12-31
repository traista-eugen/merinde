-- Photos on recipes and their steps (#117, #118): who may, where a photo goes when the recipe changes, and that none is
-- lost on the way.
begin;
create extension if not exists pgtap with schema extensions;
select plan(82);

insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'B');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '22222222-2222-2222-2222-222222222222', 'owner');

create schema tests;
grant usage on schema tests to authenticated;

-- A recipe r has the variant r.1 and so on; photos have numbers.
create function tests.id(kind text, n integer) returns uuid language sql immutable as
  $$ select (case kind when 'recipe' then '10' when 'variant' then '20' when 'photo' then '30' end || '000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function tests.home() returns uuid language sql stable as
  $$ select household_id from public.member where user_id = auth.uid() $$;
create function tests.version(variant integer, n integer) returns uuid language sql stable as
  $$ select id from public.recipe_version where recipe_variant_id = tests.id('variant', variant) and version = n $$;
create function tests.newest(variant integer) returns integer language sql stable as
  $$ select max(version) from public.recipe_version where recipe_variant_id = tests.id('variant', variant) $$;

create function tests.recipe(recipe integer, variant integer) returns void language sql as $$
  insert into public.recipe (id, household_id, title) values (tests.id('recipe', recipe), tests.home(), 'Pie') on conflict do nothing;
  insert into public.recipe_variant (id, household_id, recipe_id) values (tests.id('variant', variant), tests.home(), tests.id('recipe', recipe));
$$;
-- Saves the next version, with what the model says about its steps, or as one that restores another.
create function tests.save(variant integer, steps text[], said smallint[] default null, restores integer default null) returns void language sql as $$
  insert into public.recipe_version (household_id, recipe_variant_id, version, content, from_steps, restored_from)
  values (tests.home(), tests.id('variant', variant), coalesce(tests.newest(variant), 0) + 1, jsonb_build_object('steps', steps), said, restores)
$$;
create function tests.send(first integer, last integer default null) returns void language sql as $$
  insert into public.photo (id, household_id, kind, bytes, width, height)
  select tests.id('photo', n), tests.home(), 'recipe', 9, 60, 40 from generate_series(first, coalesce(last, first)) n
$$;
create function tests.add(variant integer, n integer, photo integer, step integer, caption text default null) returns void language sql as
  $$ select public.add_step_photo(tests.id('variant', variant), tests.version(variant, n), tests.id('photo', photo), step, caption) $$;
create function tests.move(variant integer, n integer, photo integer, step integer) returns void language sql as
  $$ select public.move_step_photo(tests.id('variant', variant), tests.version(variant, n), tests.id('photo', photo), step) $$;
create function tests.covers(recipe integer, variant integer) returns text language sql stable as $$
  select concat_ws(' ', coalesce(right(r.cover_photo_id::text, 3), '-'), coalesce(right(v.cover_photo_id::text, 3), '-'))
  from public.recipe r, public.recipe_variant v where r.id = tests.id('recipe', recipe) and v.id = tests.id('variant', variant)
$$;
create function tests.off(variant integer, photo integer) returns void language sql as
  $$ select public.take_off_photo(tests.id('variant', variant), tests.id('photo', photo)) $$;
-- "1: 1 2, 3: 7, other: 4"
create function tests.places(variant integer, n integer) returns text language sql stable as $$
  select coalesce(string_agg(coalesce(step::text, 'other') || ': ' || photos, ', ' order by step nulls last), '')
  from (
    select step, string_agg(right(photo_id::text, 12)::integer::text, ' ' order by position) as photos
    from public.recipe_photo_place where recipe_version_id = tests.version(variant, n) group by step
  ) by_step
$$;
create function tests.used(photo integer) returns boolean language sql stable security definer as
  $$ select private.photo_is_used(p) from public.photo p where id = tests.id('photo', photo) $$;

---------------------------------------------------------------------------------------------------
-- Which step is which.
create function tests.steps(old_steps text[], new_steps text[], said smallint[]) returns smallint[] language sql as
  $$ select private.steps_from(jsonb_build_object('steps', old_steps), jsonb_build_object('steps', new_steps), said) $$;
select is(tests.steps('{Mix,Bake}', '{Peel," mix ",Bake}', null), '{null,1,2}', 'The same text, whatever its case and spaces');
select is(tests.steps('{Mix,Bake}', '{Bake,Mix}', '{1,2}'), '{2,1}', 'The text wins over what the model says');
select is(tests.steps('{Mix,Bake}', '{Stir,"Bake well"}', '{1,2}'), '{1,2}', 'With another text the model decides');
select is(tests.steps('{Mix,Bake,Mix}', '{Mix,Bake}', '{3,null}'), '{3,2}', 'Also with a text that is there twice');
select is(tests.steps('{Mix,Bake,Mix}', '{Mix,Bake}', null), '{null,2}', 'Which alone says nothing');
select is(tests.steps('{Mix,Bake}', '{Mix,Mix}', null), '{null,null}', 'So does one that is there twice now');
select is(tests.steps('{Mix,Bake}', '{Stir,Fold}', '{1,1}'), '{1,null}', 'Two that were the same one: the first');
select is(tests.steps('{Mix,Bake}', '{Stir,Mix}', '{1,null}'), '{null,1}', 'None for one whose text is elsewhere');
select is(tests.steps('{Mix,Bake}', '{a,b,c}', '{0,3,-1}'), '{null,null,null}', 'Numbers that don''t exist count as none');
select is(tests.steps('{Mix}', '{a,b}', '{}'), '{null,null}', 'So do missing ones');
select is(tests.steps('{Mix}', '{a}', '{null,1}'), '{null}', 'And ones too many');
select is(private.steps_from('{"servings": 4}', '{"steps": "none"}', '{1}'), '{}', 'Content without steps has none');

---------------------------------------------------------------------------------------------------
-- Adding, in Ana's household.
set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select tests.recipe(1, 1), tests.save(1, '{Mix,Bake,Serve}'), tests.send(1, 9);
select tests.add(1, 1, 1, 2, 'This brown'), tests.add(1, 1, 2, 2), tests.add(1, 1, 3, 1), tests.add(1, 1, 4, null), tests.add(1, 1, 5, 4);
select is(tests.places(1, 1), '1: 3, 2: 1 2, other: 4 5', 'Photos on their steps, and one whose step doesn''t exist among the others');
select tests.add(1, 1, 1, 3, 'Another');
select results_eq($$select tests.places(1, 1), caption from public.recipe_photo where photo_id = tests.id('photo', 1)$$,
  $$values ('1: 3, 2: 1 2, other: 4 5', 'This brown')$$, 'One that is sent again stays as it is');
select throws_ok($$select tests.add(1, 1, 99, 1)$$, 'P0002', null, 'A photo that isn''t there (any more) can''t be added: send it again');
select throws_ok($$select tests.add(1, 9, 6, 1)$$, 'P0002', null, 'Nor to a version that isn''t there');
select tests.recipe(2, 21), tests.save(21, '{Boil}');
select throws_ok($$select public.add_step_photo(tests.id('variant', 1), tests.version(21, 1), tests.id('photo', 6), 1)$$, 'P0002', null, 'Nor to a version of another variant');
select throws_ok($$select tests.add(21, 1, 1, 1)$$, '22023', null, 'Nor to two recipes');
select throws_ok($$select tests.add(1, 1, 6, 1, repeat('x', 121))$$, '23514', null, 'A caption has at most 120 characters');

-- 5 on a step.
select tests.add(1, 1, 6, 2), tests.add(1, 1, 7, 2), tests.add(1, 1, 8, 2), tests.add(1, 1, 9, 2);
select is(tests.places(1, 1), '1: 3, 2: 1 2 6 7 8, other: 4 5 9', 'A sixth goes to the others');

---------------------------------------------------------------------------------------------------
-- Moving.
select tests.move(1, 1, 1, 1);
select is(tests.places(1, 1), '1: 3 1, 2: 2 6 7 8, other: 4 5 9', 'A moved photo is the last one there');
select tests.move(1, 1, 1, 1);
select tests.move(1, 1, 4, 2), tests.move(1, 1, 3, null);
select is(tests.places(1, 1), '1: 1, 2: 2 6 7 8 4, other: 5 9 3', 'From and to the others');
select throws_ok($$select tests.move(1, 1, 5, 2)$$, 'PT409', null, 'Not to a full step');
select throws_ok($$select tests.move(1, 1, 5, 4)$$, '22023', null, 'Nor to one that isn''t there');
select throws_ok($$select tests.move(1, 1, 99, 1)$$, 'P0002', null, 'Nor a photo that isn''t');
select tests.move(1, 1, 2, 2);
select is(tests.places(1, 1), '1: 1, 2: 2 6 7 8 4, other: 5 9 3', 'To where it is changes nothing');

---------------------------------------------------------------------------------------------------
-- The recipe changes: a step in front, one reworded, one gone.
select tests.save(1, '{Peel,"Mix well",Serve}', '{null,1,null}');
select is(tests.places(1, 2), '2: 1, other: 2 6 7 8 4 5 9 3', 'A reworded step keeps its photo, and those of one that is gone are among the others');
select is(tests.places(1, 1), '1: 1, 2: 2 6 7 8 4, other: 5 9 3', 'The old version has them where they were');
select throws_ok($$select tests.move(1, 1, 5, 1)$$, 'PT409', null, 'Where nothing is moved any more');
select tests.move(1, 2, 1, 3);

-- Back to version 1, with a photo added since on a step it has, and one on a step it doesn't have.
select tests.send(10, 11), tests.add(1, 2, 10, 3), tests.add(1, 2, 11, 1);
select tests.save(1, '{Mix,Bake,Serve}', null, 1);
select is(tests.places(1, 3), '1: 1, 2: 2 6 7 8 4, 3: 10, other: 5 9 3 11', 'Restoring brings back the places, and keeps newer photos');
select is((select from_steps from public.recipe_version where id = tests.version(1, 3)), '{null,null,3}', 'It knows its steps, for photos sent late');

-- A step that is full already when the newer ones come back to it.
select tests.recipe(3, 31), tests.save(31, '{Mix,Bake}'), tests.send(31, 36);
select tests.add(31, 1, n, 1) from generate_series(31, 33) n;
select tests.save(31, '{Mix,Fry}', null);
select tests.move(31, 2, 31, 2);
select tests.add(31, 2, n, 1) from generate_series(34, 36) n;
select is(tests.places(31, 2), '1: 32 33 34 35 36, 2: 31', 'Full again after one was moved');
select tests.save(31, '{Mix,Bake}', null, 1);
select is(tests.places(31, 3), '1: 31 32 33 34 35, other: 36', 'Restored places come first; what has no room goes to the others');

-- Restored among the others, in their old order, wherever they were since.
select tests.recipe(8, 81), tests.save(81, '{Mix}'), tests.send(701, 703);
select tests.add(81, 1, n, null) from generate_series(701, 703) n;
select tests.save(81, '{Mix}');
select tests.move(81, 2, 703, 1), tests.move(81, 2, 702, 1);
select tests.save(81, '{Mix}', null, 1);
select is(tests.places(81, 3), 'other: 701 702 703', 'The other photos are in their old order too');

---------------------------------------------------------------------------------------------------
-- A photo that is sent late lands where it would be if it had been there in time.
select tests.recipe(4, 41), tests.save(41, '{Mix,Bake,Serve}'), tests.send(41, 49);
select tests.add(41, 1, 41, 1), tests.add(41, 1, 42, 2);
select tests.save(41, '{Bake,Mix}', '{null,null}');           -- 2: moved, and one is gone
select tests.save(41, '{Bake,"Mix by hand",Rest}', '{1,2,null}'); -- 3: reworded
select tests.save(41, '{Fry,"Mix by hand"}', '{null,2}');     -- 4: the baking is gone
select tests.save(41, '{Bake,"Mix by hand",Rest}', null, 3);  -- 5: and back
select tests.add(41, 1, 43, 1), tests.add(41, 1, 44, 2);
select is(tests.places(41, 1), '1: 41 43, 2: 42 44', 'In the version it was taken for');
select is(tests.places(41, 2), '1: 42 44, 2: 41 43', 'After a step was moved');
select is(tests.places(41, 3), '1: 42 44, 2: 41 43', 'After it was reworded');
select is(tests.places(41, 4), '2: 41 43, other: 42 44', 'After it was removed');
select is(tests.places(41, 5), '1: 42 44, 2: 41 43', 'After it was brought back');
select tests.add(41, 4, 45, 1), tests.add(41, 4, 46, 2);
select is(tests.places(41, 5), '1: 42 44, 2: 41 43 46, other: 45', 'Taken for a version after the one that was restored: by its step');
select is(tests.places(41, 3), '1: 42 44, 2: 41 43', 'It isn''t in versions from before it');
-- The step is full in the version it was taken for, but not any more in the newest.
select tests.add(41, 5, n, 1) from generate_series(47, 49) n;
select tests.save(41, '{Bake,Rest}', null);
select tests.move(41, 6, 42, 2);
select tests.send(50), tests.add(41, 5, 50, 1);
select is(tests.places(41, 5), '1: 42 44 47 48 49, 2: 41 43 46, other: 45 50', 'Full then');
select is(tests.places(41, 6), '1: 44 47 48 49 50, 2: 42, other: 41 43 46 45', 'But not now');
select tests.send(51, 52), tests.add(41, 1, 51, 3);
select is(tests.places(41, 6), '1: 44 47 48 49 50, 2: 42, other: 41 43 46 45 51', 'A step that is gone since');

-- 60 in a recipe.
select tests.recipe(5, 51), tests.save(51, array(select 'Step ' || n from generate_series(1, 14) n)), tests.send(501, 562);
select tests.add(51, 1, 500 + n, (n + 4) / 5) from generate_series(1, 60) n;
select is((select count(step)::int from public.recipe_photo_place where recipe_version_id = tests.version(51, 1)), 60, '60 on steps');
select tests.add(51, 1, 561, 13);
select is(tests.places(51, 1) ~ '12: 556 557 558 559 560, other: 561$', true, 'One more is kept, among the others');
select tests.move(51, 1, 561, 13);
select tests.save(51, array(select 'Step ' || n from generate_series(1, 14) n));
select is(tests.places(51, 2), tests.places(51, 1), 'Whatever there is, the next version has all of it');

---------------------------------------------------------------------------------------------------
-- A new variant has the photos of the steps that are the same.
select set_config('tests.made', version_id::text, true)
  from public.create_recipe_variant(tests.home(), tests.id('recipe', 1), 'In a pan', '{"steps": ["Mix", "Fry", "Serve"]}', p_from_version => tests.version(1, 3));
select results_eq(
  $$select step::int, right(photo_id::text, 2) from public.recipe_photo_place where recipe_version_id::text = current_setting('tests.made') order by step$$,
  $$values (1, '01'), (3, '10')$$, 'A new variant has the photos of unchanged steps, and no others');
select tests.add(21, 1, 52, 1);
select set_config('tests.made', version_id::text, true)
  from public.create_recipe_variant(tests.home(), tests.id('recipe', 1), 'Other', '{"steps": ["Boil"]}', p_from_version => tests.version(21, 1));
select is_empty($$select 1 from public.recipe_photo_place where recipe_version_id::text = current_setting('tests.made')$$, 'And none of another recipe');

-- Taking a photo off one variant.
select throws_ok($$select public.take_off_photo(tests.id('variant', 1), tests.id('photo', 2))$$, 'PT409', null, 'Not when nothing else shows it');
select public.take_off_photo(tests.id('variant', 1), tests.id('photo', 1));
select is(tests.places(1, 1) || ' | ' || tests.places(1, 3), '2: 2 6 7 8 4, other: 5 9 3 | 2: 2 6 7 8 4, 3: 10, other: 5 9 3 11',
  'It is off every version of this variant');
select is((select count(*)::int from public.recipe_photo_place where photo_id = tests.id('photo', 1)), 1, 'And still in the other');
select lives_ok($$select public.take_off_photo(tests.id('variant', 1), tests.id('photo', 1))$$, 'Twice is fine');

-- A cover shows it too, but the variant's own one goes with it.
select tests.recipe(9, 91), tests.recipe(9, 92), tests.save(91, '{Mix}'), tests.save(92, '{Mix}'), tests.send(711, 713);
select tests.add(91, 1, n, 1) from generate_series(711, 712) n;
update public.recipe_variant set cover_photo_id = tests.id('photo', 711) where id = tests.id('variant', 91);
select throws_ok('select tests.off(91, 711)', 'PT409', null, 'Its own cover alone doesn''t keep a photo');
select is(tests.places(91, 1) || ', cover: ' || tests.covers(9, 91), '1: 711 712, cover: - 711', 'And nothing happened');
update public.recipe set cover_photo_id = tests.id('photo', 711) where id = tests.id('recipe', 9);
select tests.off(91, 711);
select is(tests.places(91, 1) || ', cover: ' || tests.covers(9, 91), '1: 712, cover: 711 -', 'The recipe''s cover does, and its own is gone');
update public.recipe_variant set cover_photo_id = tests.id('photo', 712) where id = tests.id('variant', 92);
select tests.off(91, 712);
select is(tests.places(91, 1) || ', cover: ' || tests.covers(9, 92), ', cover: 711 712', 'So does another variant''s');
select throws_ok('select tests.off(92, 712)', 'PT409', null, 'Which is the last one now');
select is(tests.covers(9, 92), '711 712', 'And stays');
update public.recipe_variant set cover_photo_id = tests.id('photo', 711) where id = tests.id('variant', 91);
select tests.off(91, 711);
select is(tests.covers(9, 91), '711 -', 'A cover that is on no step is taken off too');
update public.recipe_variant set cover_photo_id = tests.id('photo', 713) where id = tests.id('variant', 91);
select tests.add(91, 1, 711, 1), tests.off(91, 711);
select is(tests.covers(9, 91), '711 713', 'Another cover stays');

---------------------------------------------------------------------------------------------------
-- Covers, and what counts as used.
update public.recipe set cover_photo_id = tests.id('photo', 562) where id = tests.id('recipe', 1);
select tests.send(601, 603);
update public.recipe_variant set cover_photo_id = tests.id('photo', 601) where id = tests.id('variant', 1);
select ok(tests.used(562), 'A recipe''s cover is used');
select ok(tests.used(601), 'So is a variant''s');
select ok(tests.used(10), 'And a photo on a step');
select tests.save(1, '{Serve}', null);
select ok(tests.used(6), 'And one among the others');
select tests.recipe(6, 61), tests.save(61, '{Mix}');
select tests.add(61, 1, 603, 1);
delete from public.recipe_photo_place where recipe_version_id = tests.version(1, 4);
select ok(tests.used(6), 'And one that only an old version has');
select ok(not tests.used(602), 'One that nothing shows isn''t');
reset role;
update public.photo set created_at = now() - interval '1 year';
set local role service_role;
select is(public.delete_unused_photos(), 1, 'The clean-up deletes that one');
reset role;
select is((select count(*)::int from public.photo where id = tests.id('photo', 602)), 0, 'And no other');

set local role authenticated;
delete from public.recipe_variant where id = tests.id('variant', 61);
select ok(not tests.used(603), 'A photo of a deleted variant isn''t used any more');
delete from public.photo where id in (tests.id('photo', 562), tests.id('photo', 601));
select results_eq($$select r.cover_photo_id, v.cover_photo_id from public.recipe r join public.recipe_variant v on v.recipe_id = r.id where v.id = tests.id('variant', 1)$$,
  $$values (null::uuid, null::uuid)$$, 'Without its photo a recipe has no cover');
delete from public.photo where id = tests.id('photo', 10);
select is(tests.places(1, 2) || tests.places(1, 3) ~ '\m10\M', false, 'A deleted photo is in no version');

---------------------------------------------------------------------------------------------------
-- Bogdan, in household B, who knows the ids. He has a photo under one of them himself.
set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select tests.recipe(7, 71), tests.save(71, '{Mix}'), tests.send(2);
select is_empty('select 1 from public.recipe_photo union all select 1 from public.recipe_photo_place', 'He sees none of A''s');
select throws_ok($$select tests.add(71, 1, 6, 1)$$, 'P0002', null, 'He can''t add A''s photo');
select throws_ok($$select tests.add(1, 3, 2, 1)$$, 'P0002', null, 'Nor his to A''s recipe');
select throws_ok($$select tests.move(1, 3, 2, 1)$$, 'P0002', null, 'Nor move one');
select throws_ok($$select public.take_off_photo(tests.id('variant', 1), tests.id('photo', 2))$$, 'P0002', null, 'Nor take one off');
select throws_ok($$update public.recipe set cover_photo_id = tests.id('photo', 6) where id = tests.id('recipe', 7)$$, '23503', null, 'Nor have it as his cover');
select throws_ok(
  $$insert into public.recipe_photo (photo_id, household_id, recipe_id) values (tests.id('photo', 6), 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', tests.id('recipe', 1))$$,
  '42501', null, 'Nor write in A''s household');
update public.recipe_photo set caption = 'Hacked';
delete from public.recipe_photo_place;
delete from public.recipe_photo;
delete from public.photo;

set local role service_role;
select throws_ok('select 1 from public.recipe_photo', '42501', null, 'The backend has no use for them');
set local role anon;
set local merinde.user_id to '';
select throws_ok('select 1 from public.recipe_photo_place', '42501', null, 'Anon can''t read any');
reset role;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select results_eq($$select tests.places(1, 3), (select count(*)::int from public.recipe_photo where caption = 'Hacked')$$,
  $$values ('2: 2 6 7 8 4, other: 5 9 3 11', 0)$$, 'A''s photos are all still there');

select * from finish();
rollback;
