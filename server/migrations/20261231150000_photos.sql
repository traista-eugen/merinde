-- Photos (#116, docs/recipe-photos.md section 3). The pictures are files, <household>/<id>.jpg in the photos folder.
-- A row is what makes one count: without it nobody can open the picture, and server/deploy/merinde removes the files
-- after a later backup.

create table public.photo (
  -- Made on the phone, so sending a photo again makes no second one. Unique only within the household: otherwise the
  -- answer to an id that is taken would say that another household has it.
  id uuid not null,
  household_id uuid not null references public.household (id) on delete cascade,
  kind text not null check (kind in ('recipe')),
  bytes integer not null check (bytes > 0),
  width smallint not null check (width between 1 and 2048),
  height smallint not null check (height between 1 and 2048),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (household_id, id)
);

comment on table public.photo is 'Whoever shows a photo points here with (photo_id, household_id), on delete cascade, and adds itself to private.photo_is_used().';

-- created_by and created_at aren't among the columns that can be written. The size can: a picture that got lost on the
-- server may be sent again.
alter table public.photo enable row level security;
revoke all on public.photo from anon, authenticated, service_role;
grant select, delete, insert (id, household_id, kind, bytes, width, height), update (bytes, width, height)
  on public.photo to authenticated;
create policy "Members manage their household's photos" on public.photo
  for all to authenticated
  using (household_id in (select private.user_household_ids()))
  with check (household_id in (select private.user_household_ids()));

-- Whether anything shows a photo. Null: nobody can say, so it stays. That is every photo today: nothing can show one
-- before #117, and an answer "no" that someone forgets to change then would delete them all. A migration that lets
-- something show photos replaces this, for its kind only.
create function private.photo_is_used(one public.photo) returns boolean
language sql
stable
set search_path = ''
as $$ select null::boolean $$;
revoke all on function private.photo_is_used(public.photo) from public;

-- Deletes the photos nothing shows, a day after they were sent: a phone sends the photo first and then says where it
-- goes. The program calls this every hour.
create function public.delete_unused_photos() returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  one public.photo;
  deleted integer := 0;
begin
  -- Locked, and then asked again: someone may be putting it to use right now. Whoever comes after finds no photo.
  for one in
    select * from public.photo p
    where p.created_at < now() - interval '1 day' and private.photo_is_used(p) = false
    for update skip locked
  loop
    delete from public.photo p
    where p.household_id = one.household_id and p.id = one.id and private.photo_is_used(p) = false;
    if found then
      deleted := deleted + 1;
    end if;
  end loop;
  return deleted;
end;
$$;
revoke all on function public.delete_unused_photos() from public, anon, authenticated, service_role;
grant execute on function public.delete_unused_photos() to service_role;
