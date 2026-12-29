-- The web admin's settings (#69–#72): only the backend reaches them, only for an admin, always one primary,
-- and a key, though encrypted, is never readable outside ai_routes() and ai_provider_key().
-- The keys here are made-up bytes: the program encrypts and decrypts, the database only stores.
begin;
create extension if not exists pgtap with schema extensions;
select plan(59);

-- Eva runs Merinde. Ana owns a household, Bogdan is a member of it.
insert into auth.users (id, email) values
  ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'eva@example.test'),
  ('11111111-1111-1111-1111-111111111111', 'ana@example.test'),
  ('22222222-2222-2222-2222-222222222222', 'bogdan@example.test');
insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'A');
insert into public.member (household_id, user_id, role) values
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '11111111-1111-1111-1111-111111111111', 'owner'),
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '22222222-2222-2222-2222-222222222222', 'member');
-- As the owner of the database does it.
insert into public.app_admin (user_id) values ('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee');

---------------------------------------------------------------------------------------------------
-- No API role reads or writes the tables. service_role is the backend's key: a bug there must not make an admin.
select is(
  (select count(*)::int
   from unnest(array['anon', 'authenticated', 'service_role']) r,
     unnest(array['app_admin', 'ai_provider', 'ai_task_provider', 'ai_setting_history']) t,
     unnest(array['select', 'insert', 'update', 'delete']) p
   where has_table_privilege(r, 'public.' || t, p)),
  0, 'No API role has any right on the admin tables');
select is(
  (select count(*)::int
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace, unnest(array['anon', 'authenticated']) r
   where n.nspname in ('public', 'private')
     and (p.proname like 'ai\_%' or p.proname in ('is_app_admin', 'start_ai_change', 'log_ai_change'))
     and has_function_privilege(r, p.oid, 'execute')),
  0, 'Members and signed-out users can''t call the admin functions');

-- Nothing refuses these at run time, so look at the code.
select is_empty(
  $$select p.proname, m[1]
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace,
      regexp_matches(regexp_replace(p.prosrc, '--[^\n]*', '', 'g'),
        '(?:^|[;\s])((?:update\s+(?:public|private|auth)\.|delete\s+from)[^;]*)', 'gi') m
    where n.nspname in ('public', 'private') and m[1] !~* '\mwhere\M'$$,
  'No function updates or deletes without a where clause');

set local role authenticated;
set local merinde.user_id to 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee';
select throws_ok($$select public.ai_routes()$$, '42501', null, 'Even an admin can''t read the keys with a user token');
select throws_ok($$select public.ai_admin_state('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee')$$, '42501', null,
  'Nor call the database past the admin API');

-- Bogdan's household made a call; which provider answered isn't his business.
set local merinde.user_id to '22222222-2222-2222-2222-222222222222';
select is(
  (select array_agg(column_name::text order by ordinal_position) from information_schema.columns
   where table_schema = 'public' and table_name = 'ai_usage'
     and has_column_privilege('authenticated', 'public.ai_usage', column_name, 'select')),
  '{id,household_id,function,prompt_tokens,completion_tokens,created_at}', 'Members read only these columns of AI usage');
select throws_ok('select provider from public.ai_usage', '42501', null, 'And not which provider answered');

set local role service_role;
select throws_ok(
  $$insert into public.app_admin (user_id) values ('11111111-1111-1111-1111-111111111111')$$,
  '42501', null, 'The backend can''t make someone an admin');

---------------------------------------------------------------------------------------------------
-- Ana owns a household; that isn't enough for anything here.
select is(public.is_app_admin('11111111-1111-1111-1111-111111111111'), false, 'A household owner isn''t an admin');
select is(public.is_app_admin('22222222-2222-2222-2222-222222222222'), false, 'A member isn''t an admin');
select is(public.is_app_admin(null), false, 'Nobody isn''t an admin');
select is(public.is_app_admin('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'), true, 'Eva is');
select throws_ok(format('select %s', call), '42501', 'not an admin', 'Refused for an owner: ' || call)
from unnest(array[
  $$public.ai_admin_state('11111111-1111-1111-1111-111111111111')$$,
  $$public.ai_provider_key('11111111-1111-1111-1111-111111111111', 'openai')$$,
  $$public.ai_set_order('11111111-1111-1111-1111-111111111111', '{}', '{openai}')$$,
  $$public.ai_set_model('11111111-1111-1111-1111-111111111111', 'openai', 'gpt-6-luna')$$,
  $$public.ai_set_task_provider('11111111-1111-1111-1111-111111111111', 'recipes', null)$$,
  $$public.ai_save_key('11111111-1111-1111-1111-111111111111', 'openai', decode(repeat('e5', 44), 'hex'), '0000', '{}', false)$$,
  $$public.ai_remove_key('11111111-1111-1111-1111-111111111111', 'openai')$$,
  $$public.ai_save_test('11111111-1111-1111-1111-111111111111', 'openai', '{}', null)$$
]) call;

---------------------------------------------------------------------------------------------------
-- Keys.
select is(public.ai_routes(), '{"providers": [], "tasks": {}}'::jsonb, 'Nothing is set at first');
select lives_ok($$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'anthropic', decode(repeat('a1', 54), 'hex'), 'AAAA', '{"ok": true}', false)$$,
  'Save a key for Anthropic');
select lives_ok($$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'openai', decode(repeat('b2', 51), 'hex'), 'BBBB', '{"ok": true}', false)$$,
  'And one for OpenAI');
select throws_ok($$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'meta', decode(repeat('d4', 33), 'hex'), 'hort', '{}', false)$$,
  '22023', null, 'A key too short to hide behind its last 4 characters is refused');
select is(public.ai_routes() -> 'providers', '[]'::jsonb, 'A saved key alone doesn''t turn a provider on');
select is(public.ai_provider_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'openai'), decode(repeat('b2', 51), 'hex'),
  'The backend reads a saved key back, to test it');

---------------------------------------------------------------------------------------------------
-- Order: always exactly one primary.
select lives_ok($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{}', '{anthropic,openai}')$$,
  'Turn both on');
select is(public.ai_routes() -> 'providers', format('[
  {"provider": "anthropic", "model": null, "key_encrypted": "%s"},
  {"provider": "openai", "model": null, "key_encrypted": "%s"}
]', repeat('a1', 54), repeat('b2', 51))::jsonb, 'The gateway gets them in order, with their encrypted keys');
select lives_ok($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{anthropic,openai}', '{openai,anthropic}')$$,
  'Make OpenAI the primary');
select is(jsonb_path_query_array(public.ai_routes(), '$.providers[*].provider'), '["openai", "anthropic"]'::jsonb,
  'The old primary is the first backup');
select throws_ok($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{anthropic,openai}', '{anthropic}')$$,
  'PT409', null, 'A page that shows an old order can''t overwrite the new one');
select throws_ok($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{openai,anthropic}', '{anthropic}')$$,
  '22023', 'the primary can''t be turned off', 'The primary can''t be turned off');
select throws_ok(format($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{openai,anthropic}', %L)$$, bad),
  '22023', null, 'Refused as an order: ' || bad)
from unnest(array['{}', '{openai,openai}', '{openai,mistral}', '{openai,NULL}']) bad;

---------------------------------------------------------------------------------------------------
-- Models and tasks.
select lives_ok($$select public.ai_set_model('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'openai', 'gpt-6.1-terra')$$, 'Change a model');
select throws_ok($$select public.ai_set_model('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'meta', 'muse-spark-1.3-Contributor')$$,
  '23514', null, 'The contributor tier is refused by the database too');
select throws_ok($$select public.ai_set_task_provider('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'receipts', 'meta')$$,
  '22023', null, 'A task can''t go to a provider that isn''t in use');
select throws_ok($$select public.ai_set_task_provider('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'poems', 'openai')$$,
  '23514', null, 'Nor can an unknown task');
select lives_ok($$select public.ai_set_task_provider('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'receipts', 'anthropic')$$,
  'Receipts go to Anthropic');
select is(public.ai_routes() -> 'tasks', '{"receipts": "anthropic"}'::jsonb, 'The gateway sees it');

---------------------------------------------------------------------------------------------------
-- Turning off and removing.
select throws_ok($$select public.ai_remove_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'anthropic')$$,
  '22023', 'turn the provider off first', 'A key in use can''t be removed');
select lives_ok($$select public.ai_set_order('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', '{openai,anthropic}', '{openai}')$$,
  'Turn Anthropic off');
select is(public.ai_routes() -> 'tasks', '{}'::jsonb, 'Its tasks go back to the primary');
select lives_ok($$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'openai', decode(repeat('c3', 51), 'hex'), 'CCCC', '{"ok": true}', false)$$,
  'Replace a key in use');
select is(public.ai_routes() #>> '{providers,0,key_encrypted}', repeat('c3', 51), 'The gateway gets the new one');
select lives_ok($$select public.ai_remove_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'anthropic')$$, 'Remove Anthropic''s key');
select is(public.ai_provider_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'anthropic'), null, 'It''s gone');

select lives_ok($$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'meta', decode(repeat('d4', 49), 'hex'), 'DDDD', '{"ok": true}', true)$$,
  'Save a key and turn its provider on in one go');
select is(jsonb_path_query_array(public.ai_routes(), '$.providers[*].provider'), '["openai", "meta"]'::jsonb,
  'It goes last');

---------------------------------------------------------------------------------------------------
-- What the page gets.
insert into public.ai_usage (function, provider, model, ok, duration_ms, prompt_tokens, completion_tokens, created_at) values
  ('recipe-generate', 'openai', 'gpt-6-luna', true, 3000, 1000, 500, now()),
  ('recipe-generate', 'openai', 'gpt-6-luna', false, 1000, null, null, now()),
  ('recipe-generate', 'openai', 'gpt-6-luna', true, 9000, 1000, 500, now() - interval '40 days');
select is(public.ai_admin_state('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee') -> 'usage', '[
  {"provider": "openai", "model": "gpt-6-luna", "calls": 2, "failed": 1, "total_ms": 4000, "timed_calls": 2,
   "prompt_tokens": 1000, "completion_tokens": 500}
]'::jsonb, 'Usage counts this month''s calls only');
select is(public.ai_admin_state('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee') #>> '{providers,openai,key_last4}', 'CCCC',
  'The page gets the last 4 characters');
select is(
  public.ai_admin_state('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee')::text ~ 'encrypted|a1a1|b2b2|c3c3|d4d4', false,
  'And never an encrypted key, in the settings or the history');

reset role;
select is((select key_encrypted from public.ai_provider where provider = 'anthropic'), null, 'Nothing left of the removed key');
select is((select count(*)::int from public.ai_provider where key_encrypted is not null), 2, 'Only the keys still saved are kept');
select throws_ok(
  $$select public.ai_save_key('eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee', 'openai',
    convert_to('test-openai-secret-that-nobody-encrypted-EEEE', 'UTF8'), 'EEEE', '{}', false)$$,
  '23514', null, 'A key that nobody encrypted is refused');
select results_eq(
  $$select action, subject, from_value, to_value from public.ai_setting_history order by id$$,
  $$values
    ('key_added', 'anthropic', null, 'AAAA'),
    ('key_added', 'openai', null, 'BBBB'),
    ('primary', 'anthropic', null, 'anthropic'),
    ('turned_on', 'openai', null, 'openai'),
    ('primary', 'openai', 'anthropic', 'openai'),
    ('model', 'openai', null, 'gpt-6.1-terra'),
    ('task', 'receipts', null, 'anthropic'),
    ('task', 'receipts', 'anthropic', null),
    ('turned_off', 'anthropic', 'anthropic', null),
    ('key_replaced', 'openai', 'BBBB', 'CCCC'),
    ('key_removed', 'anthropic', 'AAAA', null),
    ('key_added', 'meta', null, 'DDDD'),
    ('turned_on', 'meta', null, 'meta')$$,
  'Every change is kept, with what it was and what it became');
select is((select count(*)::int from public.ai_setting_history where admin_id is distinct from 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'),
  0, 'And who made it');

select * from finish();
rollback;
