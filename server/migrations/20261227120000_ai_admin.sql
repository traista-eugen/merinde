-- Web admin for the AI providers (#69–#72, decisions 0008 and 0009). Settings here apply to every user.
--   app_admin           who runs Merinde; rows are added only on the server, by the database's owner
--   ai_provider         per provider: place in the order (1 = primary, null = off), model, key, last tests
--   ai_task_provider    an optional other provider for one task
--   ai_setting_history  every change; never a key
-- The program encrypts a key before it comes here (AES-256-GCM: nonce, encrypted key and tag, so 28 bytes
-- longer than the key) and decrypts it after reading it back. The database never sees a key, and neither
-- does a backup. No API role, not even service_role, can touch these tables: the gateway calls ai_routes()
-- and the admin API calls the rest, and those check that the actor is an admin. The second sign-in step is
-- checked by the admin API, which sees the user's session (auth.sessions.second_factor_at).

create table public.app_admin (
  user_id uuid primary key references auth.users (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.ai_provider (
  provider text primary key check (provider in ('anthropic', 'openai', 'gemini', 'meta')),
  position smallint check (position > 0),
  -- Null: the first model in the gateway's list. The gateway refuses any model that isn't in its list.
  model text check (model !~* 'contributor'),
  -- Null: no key saved here; the gateway then uses the one in the server's settings, if there is one.
  -- Encrypted bytes always hold some outside ASCII, which text such as a plain key never does.
  key_encrypted bytea constraint ai_provider_key_is_encrypted
    check (octet_length(key_encrypted) >= 16 + 28 and encode(key_encrypted, 'escape') ~ '\\[0-7]{3}'),
  key_last4 text check (char_length(key_last4) <= 4),
  key_saved_at timestamptz,
  key_saved_by uuid references auth.users (id) on delete set null,
  -- {"ok", "at", "ms", "model", "error"}: one minimal call.
  key_test jsonb,
  -- {"at", "model", "results": [{"name", "ok", "ms", "note"}]}: the gateway's own tasks on sample data.
  sample_test jsonb,
  constraint ai_provider_position_unique unique (position) deferrable initially deferred
);
insert into public.ai_provider (provider) values ('anthropic'), ('openai'), ('gemini'), ('meta');

create table public.ai_task_provider (
  task text primary key check (task in ('recipes', 'meal-plans', 'pantry-text', 'receipts', 'labels')),
  provider text not null references public.ai_provider (provider)
);

create table public.ai_setting_history (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  admin_id uuid references auth.users (id) on delete set null,
  action text not null check (action in (
    'primary', 'order', 'turned_on', 'turned_off', 'model', 'task', 'key_added', 'key_replaced', 'key_removed'
  )),
  -- The provider, or the task for 'task'.
  subject text not null,
  -- Providers, models or the last 4 characters of a key. Null: nothing before, or nothing after.
  from_value text,
  to_value text
);
create index on public.ai_setting_history (created_at desc);
create index on public.ai_setting_history (admin_id);
create index on public.ai_provider (key_saved_by);
create index on public.ai_task_provider (provider);

alter table public.app_admin enable row level security;
alter table public.ai_provider enable row level security;
alter table public.ai_task_provider enable row level security;
alter table public.ai_setting_history enable row level security;
revoke all on public.app_admin, public.ai_provider, public.ai_task_provider, public.ai_setting_history
  from anon, authenticated, service_role;

-- Per call: which provider answered, whether the answer was usable, and how long it took.
alter table public.ai_usage
  add column provider text check (provider in ('anthropic', 'openai', 'gemini', 'meta')),
  add column ok boolean not null default true,
  add column duration_ms integer check (duration_ms >= 0);
-- Meta was the only provider until now.
update public.ai_usage set provider = 'meta';
create index on public.ai_usage (created_at);
-- Households don't see which provider answers, and the model or the speed gives it away.
revoke select on public.ai_usage from authenticated;
grant select (id, household_id, function, prompt_tokens, completion_tokens, created_at)
  on public.ai_usage to authenticated;

---------------------------------------------------------------------------------------------------
create function public.is_app_admin(actor uuid) returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.app_admin where user_id = actor) $$;

-- Every function below that takes an actor starts with this. The lock makes changes wait for each other,
-- so two open pages can't leave two primaries.
create function private.start_ai_change(actor uuid) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_app_admin(actor) then
    raise exception 'not an admin' using errcode = '42501';
  end if;
  lock table public.ai_provider in share row exclusive mode;
end
$$;

create function private.log_ai_change(actor uuid, action text, subject text, from_value text, to_value text)
returns void
language sql security definer set search_path = ''
as $$
  insert into public.ai_setting_history (admin_id, action, subject, from_value, to_value)
  values (actor, action, subject, from_value, to_value)
$$;

create function private.ai_order() returns text[]
language sql stable security definer set search_path = ''
as $$
  select coalesce(array_agg(provider order by position), '{}')
  from public.ai_provider where position is not null
$$;

-- For the gateway: the providers in use with their encrypted keys (hexadecimal), the primary first. The only
-- way to read one besides ai_provider_key().
create function public.ai_routes() returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'providers', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'provider', p.provider, 'model', p.model, 'key_encrypted', encode(p.key_encrypted, 'hex')
      ) order by p.position), '[]')
      from public.ai_provider p
      where p.position is not null
    ),
    'tasks', (select coalesce(jsonb_object_agg(task, provider), '{}') from public.ai_task_provider)
  )
$$;

-- For the admin API, to test a saved key.
create function public.ai_provider_key(actor uuid, provider_name text) returns bytea
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_app_admin(actor) then
    raise exception 'not an admin' using errcode = '42501';
  end if;
  return (select p.key_encrypted from public.ai_provider p where p.provider = provider_name);
end
$$;

-- What the admin page shows. No key, not even encrypted.
create function public.ai_admin_state(actor uuid) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  month_start timestamptz := date_trunc('month', now(), 'Europe/Bucharest');
begin
  if not public.is_app_admin(actor) then
    raise exception 'not an admin' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'order', to_jsonb(private.ai_order()),
    'providers', (
      select jsonb_object_agg(p.provider, jsonb_build_object(
        'model', p.model,
        'key_last4', p.key_last4,
        'key_saved_at', p.key_saved_at,
        'key_saved_by', u.email,
        'key_test', p.key_test,
        'sample_test', p.sample_test
      ))
      from public.ai_provider p left join auth.users u on u.id = p.key_saved_by
    ),
    'tasks', (select coalesce(jsonb_object_agg(task, provider), '{}') from public.ai_task_provider),
    'month_start', month_start,
    'usage', (
      select coalesce(jsonb_agg(to_jsonb(x)), '[]') from (
        select provider, model, count(*) as calls, count(*) filter (where not ok) as failed,
          coalesce(sum(duration_ms), 0) as total_ms, count(duration_ms) as timed_calls,
          coalesce(sum(prompt_tokens), 0) as prompt_tokens,
          coalesce(sum(completion_tokens), 0) as completion_tokens
        from public.ai_usage
        where created_at >= month_start and provider is not null
        group by provider, model
        order by provider, model
      ) x
    ),
    'history', (
      select coalesce(jsonb_agg(to_jsonb(x) order by x.id desc), '[]') from (
        select h.id, h.created_at as at, u.email as admin, h.action, h.subject, h.from_value, h.to_value
        from public.ai_setting_history h left join auth.users u on u.id = h.admin_id
        order by h.id desc limit 100
      ) x
    )
  );
end
$$;

-- Sets which providers are in use and in what order; the first is the primary. Turning on, turning off,
-- changing the primary and undoing are all this one change. `expected` is the order the page was showing.
create function public.ai_set_order(actor uuid, expected text[], new_order text[]) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  old_order text[];
  name text;
begin
  perform private.start_ai_change(actor);
  old_order := private.ai_order();
  if old_order is distinct from expected then
    raise exception 'the providers changed meanwhile' using errcode = 'PT409';
  end if;
  if coalesce(cardinality(new_order), 0) = 0
    or cardinality(new_order) <> (select count(distinct n) from unnest(new_order) n)
    or exists (select 1 from unnest(new_order) n where n is null
      or not exists (select 1 from public.ai_provider p where p.provider = n))
  then
    raise exception 'not a list of different providers' using errcode = '22023';
  end if;
  if cardinality(old_order) > 0 and not old_order[1] = any (new_order) then
    raise exception 'the primary can''t be turned off' using errcode = '22023';
  end if;
  if new_order = old_order then
    return;
  end if;

  update public.ai_provider set position = array_position(new_order, provider)
    where position is distinct from array_position(new_order, provider);

  if old_order[1] is distinct from new_order[1] then
    perform private.log_ai_change(actor, 'primary', new_order[1], old_order[1], new_order[1]);
  end if;
  foreach name in array new_order loop
    if not name = any (old_order) and name <> new_order[1] then
      perform private.log_ai_change(actor, 'turned_on', name, null, name);
    end if;
  end loop;
  foreach name in array old_order loop
    if not name = any (new_order) then
      -- Its tasks go back to the primary.
      perform private.log_ai_change(actor, 'task', t.task, name, null)
        from public.ai_task_provider t where t.provider = name order by t.task;
      delete from public.ai_task_provider where provider = name;
      perform private.log_ai_change(actor, 'turned_off', name, name, null);
    end if;
  end loop;
  if old_order[1] = new_order[1] and cardinality(old_order) = cardinality(new_order) and old_order <@ new_order then
    perform private.log_ai_change(
      actor, 'order', new_order[1], array_to_string(old_order, ','), array_to_string(new_order, ',')
    );
  end if;
end
$$;

create function public.ai_set_model(actor uuid, provider_name text, new_model text) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  old_model text;
begin
  perform private.start_ai_change(actor);
  select model into old_model from public.ai_provider where provider = provider_name;
  if not found or new_model is null then
    raise exception 'unknown provider or model' using errcode = '22023';
  end if;
  if old_model is distinct from new_model then
    -- The tests were on the old model.
    update public.ai_provider set model = new_model, sample_test = null where provider = provider_name;
    perform private.log_ai_change(actor, 'model', provider_name, old_model, new_model);
  end if;
end
$$;

-- A null provider: the task follows the primary.
create function public.ai_set_task_provider(actor uuid, task_name text, provider_name text) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  old_provider text;
begin
  perform private.start_ai_change(actor);
  select provider into old_provider from public.ai_task_provider where task = task_name;
  if old_provider is not distinct from provider_name then
    return;
  end if;
  if provider_name is null then
    delete from public.ai_task_provider where task = task_name;
  elsif not provider_name = any (private.ai_order()) then
    raise exception 'the provider isn''t in use' using errcode = '22023';
  else
    insert into public.ai_task_provider (task, provider) values (task_name, provider_name)
      on conflict (task) do update set provider = excluded.provider;
  end if;
  perform private.log_ai_change(actor, 'task', task_name, old_provider, provider_name);
end
$$;

-- Saves a key that already passed its test, encrypted, with its last 4 characters to tell it by. The old one
-- works until this commits. With turn_on, a provider that isn't in use yet goes last in the order: the first
-- one becomes the primary.
create function public.ai_save_key(
  actor uuid, provider_name text, new_key_encrypted bytea, new_key_last4 text, test jsonb, turn_on boolean
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  current_row public.ai_provider;
begin
  perform private.start_ai_change(actor);
  select * into current_row from public.ai_provider where provider = provider_name;
  if not found or coalesce(octet_length(new_key_encrypted), 0) < 16 + 28 or new_key_last4 is null then
    raise exception 'unknown provider or key too short' using errcode = '22023';
  end if;
  update public.ai_provider
    set key_encrypted = new_key_encrypted, key_last4 = new_key_last4, key_saved_at = now(), key_saved_by = actor, key_test = test
    where provider = provider_name;
  perform private.log_ai_change(
    actor, case when current_row.key_encrypted is null then 'key_added' else 'key_replaced' end,
    provider_name, current_row.key_last4, new_key_last4
  );
  if turn_on and current_row.position is null then
    perform public.ai_set_order(actor, private.ai_order(), private.ai_order() || provider_name);
  end if;
end
$$;

create function public.ai_remove_key(actor uuid, provider_name text) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  current_row public.ai_provider;
begin
  perform private.start_ai_change(actor);
  select * into current_row from public.ai_provider where provider = provider_name;
  if current_row.key_encrypted is null then
    raise exception 'no key saved' using errcode = '22023';
  end if;
  if current_row.position is not null then
    raise exception 'turn the provider off first' using errcode = '22023';
  end if;
  update public.ai_provider
    set key_encrypted = null, key_last4 = null, key_saved_at = null, key_saved_by = null, key_test = null, sample_test = null
    where provider = provider_name;
  perform private.log_ai_change(actor, 'key_removed', provider_name, current_row.key_last4, null);
end
$$;

-- Null leaves that result as it was.
create function public.ai_save_test(actor uuid, provider_name text, new_key_test jsonb, new_sample_test jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform private.start_ai_change(actor);
  update public.ai_provider
    set key_test = coalesce(new_key_test, key_test), sample_test = coalesce(new_sample_test, sample_test)
    where provider = provider_name;
end
$$;

-- Only the backend calls these; members and signed-out users can't, admins included.
revoke all on function
  public.is_app_admin(uuid), private.start_ai_change(uuid),
  private.log_ai_change(uuid, text, text, text, text), private.ai_order(),
  public.ai_routes(), public.ai_provider_key(uuid, text), public.ai_admin_state(uuid),
  public.ai_set_order(uuid, text[], text[]), public.ai_set_model(uuid, text, text),
  public.ai_set_task_provider(uuid, text, text), public.ai_save_key(uuid, text, bytea, text, jsonb, boolean),
  public.ai_remove_key(uuid, text), public.ai_save_test(uuid, text, jsonb, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function
  public.is_app_admin(uuid), public.ai_routes(), public.ai_provider_key(uuid, text), public.ai_admin_state(uuid),
  public.ai_set_order(uuid, text[], text[]), public.ai_set_model(uuid, text, text),
  public.ai_set_task_provider(uuid, text, text), public.ai_save_key(uuid, text, bytea, text, jsonb, boolean),
  public.ai_remove_key(uuid, text), public.ai_save_test(uuid, text, jsonb, jsonb)
  to service_role;
