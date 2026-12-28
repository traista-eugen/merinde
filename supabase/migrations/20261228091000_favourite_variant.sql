-- Favourites are per variant (#31): "No eggs" can be one while the original isn't.
-- The flag moves from recipe, where nothing used it yet, to recipe_variant.

alter table public.recipe_variant add column is_favourite boolean not null default false;

update public.recipe_variant v set is_favourite = true
from public.recipe r
where r.id = v.recipe_id and r.is_favourite
  and v.id = (
    select first.id from public.recipe_variant first
    where first.recipe_id = r.id order by first.created_at, first.id limit 1
  );

alter table public.recipe drop column is_favourite;

comment on column public.recipe_variant.is_favourite is 'Shared by the household. The planner can prefer these.';
