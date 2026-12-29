-- AI requests that can be sent again without paying twice (#95).
--   ai_request  one per id the phone made: who asked for what, and the answer once there is one.
-- The program inserts the row before it asks a provider, and writes the answer in the same transaction as what
-- the answer made (a recipe, a plan), so there is never one without the other. An attempt that failed deletes its
-- row, and the same id can be tried again. One that the phone stopped keeps its row, so nothing it still makes is
-- saved and the id stays stopped, also when the request itself gets here later. The hourly
-- clean-up deletes the rows after a day.

create table public.ai_request (
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  id uuid not null,
  household_id uuid not null references public.household (id) on delete cascade,
  -- SHA-256 of what was asked, so one id can't stand for two different requests.
  fingerprint bytea not null check (octet_length(fingerprint) = 32),
  -- Which attempt it is. One that took too long can't finish after another one took over.
  attempt uuid not null,
  -- While it runs: until then no other attempt starts. The program ends an attempt before that; only a crash
  -- leaves one behind.
  running_until timestamptz,
  answer json,
  stopped boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (user_id, id),
  constraint ai_request_runs_or_is_answered check (num_nonnulls(running_until, answer) + stopped::int = 1)
);
create index on public.ai_request (household_id);
create index on public.ai_request (created_at);

alter table public.ai_request enable row level security;
revoke all on public.ai_request from anon, authenticated, service_role;
grant select, insert, update, delete on public.ai_request to authenticated;
grant select, delete on public.ai_request to service_role;

-- Not the household's: an answer names allergies, and it is for the phone that asked.
create policy "People have their own AI requests" on public.ai_request
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and household_id in (select private.user_household_ids()));

-- Whether the program needs its master key: it doesn't start without one while this is true.
create function public.ai_has_keys() returns boolean
language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.ai_provider where key_encrypted is not null) $$;
revoke all on function public.ai_has_keys() from public, anon, authenticated, service_role;
grant execute on function public.ai_has_keys() to service_role;
