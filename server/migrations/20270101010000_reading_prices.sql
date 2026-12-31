-- Reading prices (#15, #19, #20, #35).
--   private.prices_seen()   what these products cost, per chain and week: everyone's prices, and the household's own that
--                           aren't shared.
--   private.foods_like()    the products a name on the list can stand for.

-- With the reader's rights. One row per product, chain, unit and week, with the price in the middle of what was seen, as somebody really paid it.
-- With 3 prices or more, one that is over 5 times the middle one or under a fifth of it is left out: a comma in the wrong
-- place, or somebody's joke. The household's own come from its receipts, for itself only: products and shops it named, what
-- somebody typed or corrected, and all of a demo household. Those that the pool has already count once.
create function private.prices_seen(
  p_household_id uuid, p_products uuid[], p_from date, p_country text, p_currency public.currency_code
) returns table (
  product_id uuid, chain_key text, chain text, price_unit text, week date,
  unit_price numeric, regular_unit_price numeric, paid numeric, regular numeric, loyalty_card boolean,
  pack_amount numeric, pack_unit public.measure_unit
)
language sql
stable
set search_path = ''
as $$
  with seen as (
    select o.product_id, private.normalise_name(s.chain) as chain_key, s.chain, o.price_unit, o.observed_on as week,
      o.unit_price, coalesce(o.unit_price * o.regular_price / nullif(o.price_paid, 0), o.unit_price) as regular_unit_price,
      o.price_paid as paid, coalesce(o.regular_price, o.price_paid) as regular, o.loyalty_card_needed as loyalty_card,
      o.pack_amount, o.pack_unit
    from public.price_observation o
    join public.shop s on s.id = o.shop_id
    where o.product_id = any (p_products) and o.observed_on >= p_from and s.country = p_country and o.currency = p_currency
    union all
    select l.product_id, private.normalise_name(s.chain), s.chain, a.price_unit, date_trunc('week', r.purchased_on)::date,
      l.paid / a.amount, (l.paid + l.discount) / a.amount, l.paid / each.pieces, (l.paid + l.discount) / each.pieces,
      l.loyalty_card, l.pack_amount, l.pack_unit
    from public.receipt_line l
    join public.receipt r on r.id = l.receipt_id
    join public.shop s on s.id = r.shop_id
    cross join lateral private.line_amount(l.quantity, l.unit, l.pack_amount, l.pack_unit) a
    cross join lateral (select case when l.unit = 'pc' then l.quantity else a.amount end as pieces) each
    where r.household_id = p_household_id and l.product_id = any (p_products) and l.kind = 'item'
      and date_trunc('week', r.purchased_on) >= p_from and s.country = p_country and r.currency = p_currency
      and l.paid / a.amount between 0.05 and 5000
      and not exists (
        select 1 from public.price_observation o
        where o.product_id = l.product_id and o.shop_id = r.shop_id and o.currency = r.currency
          and o.observed_on = date_trunc('week', r.purchased_on)::date and o.price_unit = a.price_unit
          and o.price_paid = round(l.paid / each.pieces, 2)
          and (o.pack_amount, o.pack_unit) is not distinct from (l.pack_amount, l.pack_unit))
  ), typical as (
    select s.product_id, s.price_unit, percentile_disc(0.5) within group (order by s.unit_price) as middle, count(*) as prices
    from seen s group by s.product_id, s.price_unit
  ), kept as (
    select s.* from seen s join typical t using (product_id, price_unit)
    where t.prices < 3 or s.unit_price between t.middle / 5 and t.middle * 5
  ), weekly as (
    select k.product_id, k.chain_key, k.price_unit, k.week, percentile_disc(0.5) within group (order by k.unit_price) as middle
    from kept k group by k.product_id, k.chain_key, k.price_unit, k.week
  )
  select distinct on (k.product_id, k.chain_key, k.price_unit, k.week)
    k.product_id, k.chain_key, k.chain, k.price_unit, k.week, k.unit_price, k.regular_unit_price, k.paid, k.regular,
    k.loyalty_card, k.pack_amount, k.pack_unit
  from kept k join weekly w using (product_id, chain_key, price_unit, week)
  where k.unit_price = w.middle
  order by k.product_id, k.chain_key, k.price_unit, k.week, k.loyalty_card, k.regular_unit_price, k.pack_amount, k.chain
$$;
revoke all on function private.prices_seen(uuid, uuid[], date, text, public.currency_code) from public, anon;
grant execute on function private.prices_seen(uuid, uuid[], date, text, public.currency_code) to authenticated;

-- What each name can stand for: `is_same` the product it has or one of that name; else those that only add a
-- number: "lapte" for "Lapte 3,5%". Never "Lapte de cocos". Only products the caller can see; security definer
-- for the index, like match_products().
create function private.foods_like(p_names text[], p_products uuid[])
returns table (ordinal integer, product_id uuid, is_same boolean)
language sql
stable
security definer
set search_path = ''
as $$
  with asked as (
    select u.ordinal::integer as ordinal, u.product, private.normalise_name(u.name) as name
    from unnest(p_names, p_products) with ordinality as u(name, product, ordinal)
  ), found as (
    select a.ordinal, a.product as id, true as is_same from asked a where a.product is not null
    union
    select a.ordinal, p.id, true from asked a
    join public.product p on private.normalise_name(p.canonical_name) = a.name
    where a.name <> ''
    union
    select a.ordinal, p.id, false from asked a
    join public.product p on private.normalise_name(p.canonical_name) like a.name || ' %'
    where char_length(a.name) >= 2
      and btrim(regexp_replace(' ' || private.normalise_name(p.canonical_name), ' [^ ]*[0-9][^ ]*', '', 'g')) = a.name
  )
  select f.ordinal, f.id, f.is_same
  from found f join public.product p on p.id = f.id
  where p.household_id is null and auth.uid() is not null or p.household_id in (select private.user_household_ids())
$$;
revoke all on function private.foods_like(text[], uuid[]) from public, anon;
grant execute on function private.foods_like(text[], uuid[]) to authenticated;
