-- What everything else stands on: extensions, roles, accounts and sessions.
--
-- Roles (they belong to the whole Postgres server, so another database may have made them already):
--   authenticated     what a signed-in user's request runs as; Row Level Security decides what it sees
--   service_role      the backend's own work (AI, prices); skips Row Level Security
--   anon              nobody is signed in; may do nothing, and nothing connects as it
--   merinde_api       logs in for requests; has no rights of its own and can only become `authenticated`
--   merinde_backend   logs in for sign-in, sessions and the backend's own work; can become `service_role`
-- The owner of the database runs these migrations and owns everything; it isn't used for requests.
-- `merinde migrate` sets the passwords of the two login roles and the rights on the database itself
-- (internal/db/roles.go).

do $$
declare
  wanted record;
begin
  for wanted in
    select * from (values
      ('anon', 'nologin'),
      ('authenticated', 'nologin'),
      ('service_role', 'nologin bypassrls'),
      ('merinde_api', 'login noinherit'),
      ('merinde_backend', 'login noinherit')
    ) as r(name, options)
  loop
    if not exists (select 1 from pg_catalog.pg_roles where rolname = wanted.name) then
      execute format('create role %I %s', wanted.name, wanted.options);
    end if;
  end loop;
end;
$$;

-- Not inherited: a query that forgets to switch role gets nothing instead of too much.
grant authenticated to merinde_api with inherit false, set true;
grant service_role to merinde_backend with inherit false, set true;

revoke all on schema public from public;
grant usage on schema public to anon, authenticated, service_role;

-- A new function can be called by nobody until a migration says who may.
alter default privileges revoke execute on functions from public;

create schema extensions;
grant usage on schema extensions to anon, authenticated, service_role;

---------------------------------------------------------------------------------------------------
create schema auth;
grant usage on schema auth to anon, authenticated, service_role, merinde_backend;

-- The signed-in user of this transaction, or null. The program sets it (internal/db, AsUser).
create function auth.uid() returns uuid
language sql
stable
as $$
  select nullif(pg_catalog.current_setting('merinde.user_id', true), '')::pg_catalog.uuid
$$;

grant execute on function auth.uid() to anon, authenticated, service_role;

create table auth.users (
  id uuid primary key default gen_random_uuid(),
  -- Null: Apple gave none.
  email text unique
    check (email = lower(email) and char_length(email) between 3 and 254 and position('@' in email) > 1),
  -- Null: nobody has shown that the address is theirs. Such an account can't sign in with its password
  -- and is never linked to an Apple account.
  email_confirmed_at timestamptz,
  -- Argon2id, with its parameters and salt in the text. Null: signs in with Apple only.
  password_hash text check (password_hash like '$argon2id$%'),
  -- Apple's id for this person.
  apple_user_id text unique check (apple_user_id <> ''),
  -- The first display name in a household; members can change that one later.
  full_name text,
  created_at timestamptz not null default now()
);

create table auth.sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  -- SHA-256 of the token. The token itself is only on the phone.
  token_hash bytea not null unique check (octet_length(token_hash) = 32),
  created_at timestamptz not null default now(),
  last_used_at timestamptz not null default now(),
  -- The network it was used from then (for IPv6 the /64), written about once a day. There the owner can still sign
  -- in while strangers use up the account's attempts. It goes with the session.
  last_used_from text,
  expires_at timestamptz not null,
  -- When this session passed the authenticator step of the admin website; null for everyone else.
  second_factor_at timestamptz
);

create index on auth.sessions (user_id);
create index on auth.sessions (expires_at);

-- Only sign-in reads these: not a signed-in user, and not service_role either.
grant select, insert, update, delete on auth.users, auth.sessions to merinde_backend;
