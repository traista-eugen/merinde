-- The roles requests run as: they own nothing, can't get around Row Level Security, can't read accounts or
-- sessions, and see nothing when no user is set. The checks over all tables and functions also cover the ones
-- later migrations add.
begin;
create extension if not exists pgtap with schema extensions;
select plan(29);

---------------------------------------------------------------------------------------------------
-- What the roles are.
select is_empty(
  $$select rolname::text from pg_roles
    where rolname in ('anon', 'authenticated', 'service_role', 'merinde_api', 'merinde_backend')
      and (rolsuper or rolcreaterole or rolcreatedb or rolreplication)$$,
  'None of our roles is an administrator');
select is(
  (select array_agg(rolname::text) from pg_roles
   where rolname in ('anon', 'authenticated', 'service_role', 'merinde_api', 'merinde_backend') and rolbypassrls),
  '{service_role}', 'Only service_role skips Row Level Security');
select is(
  (select array_agg(rolname::text order by rolname) from pg_roles
   where rolname in ('anon', 'authenticated', 'service_role', 'merinde_api', 'merinde_backend') and rolcanlogin),
  '{merinde_api,merinde_backend}', 'Only the two login roles can log in');
select results_eq(
  $$select m.member::regrole::text, m.roleid::regrole::text, m.inherit_option, m.admin_option
    from pg_auth_members m
    where m.member in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole, 'merinde_api'::regrole, 'merinde_backend'::regrole)
    order by 1$$,
  $$values ('merinde_api', 'authenticated', false, false), ('merinde_backend', 'service_role', false, false)$$,
  'Requests can only become authenticated, and nothing is inherited');
select is_empty(
  $$select o.kind, o.name from (
      select 'table', oid::regclass::text, relowner from pg_class
      union all select 'function', oid::regprocedure::text, proowner from pg_proc
      union all select 'schema', nspname::text, nspowner from pg_namespace
      union all select 'type', oid::regtype::text, typowner from pg_type
      union all select 'database', datname::text, datdba from pg_database
    ) o(kind, name, owner)
    where o.owner in ('anon'::regrole, 'authenticated'::regrole, 'service_role'::regrole, 'merinde_api'::regrole, 'merinde_backend'::regrole)$$,
  'They own nothing');
select is_empty(
  $$select r, n.nspname::text from pg_namespace n,
      unnest(array['anon', 'authenticated', 'service_role', 'merinde_api', 'merinde_backend']) r
    where has_schema_privilege(r, n.oid, 'create') and n.nspname !~ '^pg_(temp|toast)'$$,
  'They can''t create anything');

select is_empty(
  $$select r, p from unnest(array['anon', 'authenticated', 'service_role', 'merinde_api', 'merinde_backend']) r,
      unnest(array['create', 'temporary']) p
    where has_database_privilege(r, current_database(), p)$$,
  'Not even a schema or a temporary table');

-- What the tables and functions are.
select is_empty(
  $$select c.oid::regclass::text from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relrowsecurity$$,
  'Every public table has Row Level Security');
select is_empty(
  $$select c.oid::regclass::text from pg_class c
    where c.relnamespace in ('public'::regnamespace, 'private'::regnamespace, 'auth'::regnamespace) and c.relkind in ('v', 'm')$$,
  'No views: one would read as its owner, past Row Level Security');
select is_empty(
  $$select c.oid::regclass::text, p from pg_class c, unnest(array['truncate', 'references', 'trigger']) p
    where c.relnamespace in ('public'::regnamespace, 'private'::regnamespace) and c.relkind in ('r', 'p')
      and has_table_privilege('authenticated', c.oid, p)$$,
  'Members can''t empty a table, which Row Level Security wouldn''t stop');
select is_empty(
  $$select p.oid::regprocedure::text from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace, 'auth'::regnamespace)
      and p.prosecdef and not coalesce(p.proconfig @> array['search_path=""'], false)$$,
  'Every function that runs with its owner''s rights has an empty search path');
select is_empty(
  $$select p.oid::regprocedure::text from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace, 'auth'::regnamespace)
      and has_function_privilege('merinde_api', p.oid, 'execute')$$,
  'No function can be called before switching to a role');

---------------------------------------------------------------------------------------------------
-- Accounts and sessions: only sign-in's role, not even the backend's own work.
select is_empty(
  $$select r, c.oid::regclass::text, p
    from pg_class c, unnest(array['anon', 'authenticated', 'service_role', 'merinde_api']) r,
      unnest(array['select', 'insert', 'update', 'references']) p
    where c.relnamespace = 'auth'::regnamespace and c.relkind in ('r', 'p')
      and (has_table_privilege(r, c.oid, p) or has_any_column_privilege(r, c.oid, p))$$,
  'No request role has any right on the auth tables');

insert into auth.users (id, email, password_hash) values
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test', '$argon2id$made-up');
insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner');
insert into public.invite (household_id, code) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'AAAAAAAA');
insert into public.product (id, canonical_name) values ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'garlic');
insert into public.product (canonical_name, household_id) values ('our garlic', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
insert into public.shop (id, chain) values ('dddddddd-dddd-dddd-dddd-dddddddddddd', 'Lidl');
insert into public.product_alias (chain, raw_text, product_id) values ('Lidl', 'GARL', 'cccccccc-cccc-cccc-cccc-cccccccccccc');
insert into public.price_observation (product_id, shop_id, price_paid, unit_price, price_unit, currency, observed_on) values
  ('cccccccc-cccc-cccc-cccc-cccccccccccc', 'dddddddd-dddd-dddd-dddd-dddddddddddd', 4.99, 19.96, 'kg', 'RON', '2026-10-20');
insert into public.pantry_item (household_id, product_id, level) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'cccccccc-cccc-cccc-cccc-cccccccccccc', 'have');
insert into public.shopping_list_item (household_id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'milk');
insert into public.recipe (household_id, title) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Soup');

create schema tests;
grant usage on schema tests to authenticated;
-- The tables the current role gets at least one row from.
create function tests.tables_with_rows() returns text[]
language plpgsql as $$
declare
  t record;
  found_one boolean;
  result text[] := '{}';
begin
  for t in
    select c.relname, (select string_agg(quote_ident(a.attname), ',') from pg_attribute a
      where a.attrelid = c.oid and a.attnum > 0 and has_column_privilege(c.oid, a.attnum, 'select')) as columns
    from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
    order by c.relname
  loop
    continue when t.columns is null;
    execute format('select exists (select %s from public.%I)', t.columns, t.relname) into found_one;
    if found_one then result := result || t.relname::text; end if;
  end loop;
  return result;
end;
$$;

set local role authenticated;
set local merinde.user_id to '11111111-1111-1111-1111-111111111111';
select throws_ok('select 1 from auth.users', '42501', null, 'A signed-in user can''t read accounts');
select throws_ok('select 1 from auth.sessions', '42501', null, 'Nor sessions');
select throws_ok($$update auth.users set password_hash = null$$, '42501', null, 'Nor change an account');
select throws_ok('select 1 from private.food_keyword', '42501', null, 'Nor read a table in private');

---------------------------------------------------------------------------------------------------
-- Row Level Security can't be switched off.
set local row_security to off;
select throws_ok('select name from public.household', '42501', null, 'Switching it off gives an error, not the rows');
set local row_security to on;
select throws_ok('alter table public.household disable row level security', '42501', null, 'It can''t be turned off for a table');
select throws_ok('create policy "all" on public.household for select using (true)', '42501', null, 'Nor widened');

---------------------------------------------------------------------------------------------------
-- The user is what decides.
select is(tests.tables_with_rows(),
  '{category_shelf_life,household,invite,member,pantry_item,price_observation,product,product_alias,recipe,shop,shopping_list_item}'::text[],
  'With Ana set, her household and the catalogue are there');
set local merinde.user_id to '99999999-9999-9999-9999-999999999999';
select is(tests.tables_with_rows(), '{category_shelf_life,price_observation,product,product_alias,shop}'::text[],
  'A user without a household sees only the catalogue');
select is((select array_agg(canonical_name) from public.product), '{garlic}'::text[], 'And not another household''s products');
set local merinde.user_id to '';
select is(auth.uid(), null, 'No user is set');
select is(tests.tables_with_rows(), '{}'::text[], 'Without a user nothing is there, not even the catalogue');
select throws_ok($$select public.create_household('Nobody''s')$$, '42501', null, 'And no household can be made');
select throws_ok(
  $$insert into public.shopping_list_item (household_id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'eggs')$$,
  '42501', null, 'Nor a row added');
reset merinde.user_id;
select is(auth.uid(), null, 'A connection on which nobody was ever set has no user either');
set local merinde.user_id to 'not-a-uuid';
select throws_ok('select 1 from public.household', '22P02', null, 'A broken user id is an error, not "nobody"');

reset role;
select * from finish();
rollback;
