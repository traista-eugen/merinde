-- Pooled prices (decision 0005). The only way to add a price observation.
-- Each one comes from a receipt of a real household: it takes the receipt's shop, date and the shop's
-- currency, but keeps no link to the receipt, household or user. Demo households are skipped, so they
-- never feed pooled prices. Nobody can insert into price_observation directly, not even the service role.
-- A receipt feeds the pool once: a second call for the same receipt (a retried parse job) adds nothing.
-- An empty list doesn't count as that once, so a receipt whose lines are matched later can still feed it.

-- prices: [{product_id, price_paid, regular_price, loyalty_card_needed, unit_price, price_unit}, ...]
-- Returns how many observations were added: 0 for a demo household or a receipt already recorded.
create function public.record_price_observations(receipt_id uuid, prices jsonb) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  source record;
  added integer;
begin
  if prices is null or jsonb_typeof(prices) <> 'array' then
    raise exception 'prices must be a JSON array' using errcode = '22023';
  end if;

  -- Locks the receipt, so two calls at once can't both record it.
  select r.shop_id, r.purchased_on, r.prices_recorded_at, s.currency, h.is_demo
  into source
  from public.receipt r
  join public.household h on h.id = r.household_id
  left join public.shop s on s.id = r.shop_id
  where r.id = record_price_observations.receipt_id
  for update of r;

  if not found then
    raise exception 'receipt not found' using errcode = 'P0002';
  end if;
  if source.is_demo or source.prices_recorded_at is not null then
    return 0;
  end if;
  if source.shop_id is null or source.purchased_on is null then
    raise exception 'the receipt needs a shop and a date first' using errcode = '22023';
  end if;

  insert into public.price_observation (
    product_id, shop_id, price_paid, regular_price, loyalty_card_needed,
    unit_price, price_unit, currency, observed_on
  )
  select p.product_id, source.shop_id, p.price_paid, p.regular_price, coalesce(p.loyalty_card_needed, false),
         p.unit_price, p.price_unit, source.currency, source.purchased_on
  from jsonb_to_recordset(prices) as p (
    product_id uuid, price_paid numeric, regular_price numeric, loyalty_card_needed boolean,
    unit_price numeric, price_unit text
  );

  get diagnostics added = row_count;

  if added > 0 then
    update public.receipt r set prices_recorded_at = now()
    where r.id = record_price_observations.receipt_id;
  end if;

  return added;
end;
$$;

-- Prices come from the backend's receipt parsing, never straight from the app.
revoke all on function public.record_price_observations(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.record_price_observations(uuid, jsonb) to service_role;
