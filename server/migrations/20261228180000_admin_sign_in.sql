-- Sign-in for the admin website (#95): password, then a code from an authenticator app, every time.
--   auth.admin_codes     the admin's authenticator: its secret, encrypted by the program
--   auth.admin_sessions  a signed-in browser. Separate from auth.sessions: a phone's session is worth nothing on
--                        the website, and the other way round
-- Only `merinde admin add` on the server, as the database's owner, makes someone an admin. Removing them from
-- app_admin takes both along.

create table auth.admin_codes (
  user_id uuid primary key references public.app_admin (user_id) on delete cascade,
  -- AES-256-GCM: nonce, secret and tag. Null until the first sign-in.
  secret_encrypted bytea check (octet_length(secret_encrypted) >= 16 + 28),
  -- Until then a sign-in may set the authenticator up. After that it takes `merinde admin reset-code`.
  setup_until timestamptz not null default now() + interval '1 hour',
  -- When the first code was right. From then on the secret isn't shown again.
  confirmed_at timestamptz,
  -- The 30-second step of the last code that was used. That code and older ones don't work again.
  last_step bigint,
  constraint admin_codes_confirmed_has_secret check (confirmed_at is null or secret_encrypted is not null)
);

create table auth.admin_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.app_admin (user_id) on delete cascade,
  -- SHA-256 of the token. The token itself is only in the browser's cookie.
  token_hash bytea not null unique check (octet_length(token_hash) = 32),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  -- Null: only the password so far, which is good for entering a code and nothing else.
  second_factor_at timestamptz,
  wrong_codes smallint not null default 0
);
create index on auth.admin_sessions (user_id);

-- As for accounts and sessions: only sign-in, not a signed-in user and not service_role.
grant select, insert, update, delete on auth.admin_sessions to merinde_backend;
grant select, update on auth.admin_codes to merinde_backend;

-- The website's own sessions have taken this over; nothing ever set it.
alter table auth.sessions drop column second_factor_at;
