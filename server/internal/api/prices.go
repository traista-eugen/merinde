package api

import (
	"cmp"
	"context"
	"maps"
	"math"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// Spending and prices (#15, #19, #20, #35). The rules: docs/architecture.md, "Prices". Money is whole bani or cents.

const (
	periodsShown = 6
	// A price older than this says nothing about today.
	priceDays = 60
	// The chart of a product.
	historyMonths = 3
	// Offers last about a week: after that, the price without its discount counts.
	offerDays = 14
	// A second shop has to be worth the way: this part of the total, and this much.
	splitPercent = 5
)

// splitLeast is about one euro.
func splitLeast(currency string) int64 {
	if currency == "RON" {
		return 500
	}
	return 100
}

func queryDay(r *http.Request) (day, error) {
	today, err := parseDay(r.URL.Query().Get("today"))
	if err != nil {
		return today, invalid("today must be a date such as 2026-10-30.")
	}
	return today, nil
}

func (d day) minus(days int) day {
	return day{pgtype.Date{Time: d.Time.AddDate(0, 0, -days), Valid: true}}
}

// --- Spending ---

type shopSpending struct {
	Chain *string `json:"chain"` // null: the receipt named none
	Total int64   `json:"total"`
}

type periodSpending struct {
	From     day            `json:"from"`
	To       day            `json:"to"`
	Total    int64          `json:"total"`
	Receipts int            `json:"receipts"`
	Shops    []shopSpending `json:"shops"` // the most first
}

type currencySpending struct {
	Currency string `json:"currency"`
	// What was spent in the period before by the same day: half a month isn't compared with a whole one.
	PreviousSoFar int64            `json:"previous_so_far"`
	Periods       []periodSpending `json:"periods"` // the oldest first
}

// periodStart is the first day of the period `back` before the one with this day.
func periodStart(period string, today time.Time, back int) time.Time {
	if period == "week" {
		return today.AddDate(0, 0, -(int(today.Weekday())+6)%7-7*back)
	}
	return time.Date(today.Year(), today.Month()-time.Month(back), 1, 0, 0, 0, 0, time.UTC)
}

// periods are the weeks or months that a chart shows, and how far the last one is.
type periods struct {
	period     string // week or month
	today      day
	first, end day // the first day of all, and the first one after them
	previous   time.Time
	soFar      day // the same day in the period before
}

func toDay(t time.Time) day { return day{pgtype.Date{Time: t, Valid: true}} }

func queryPeriods(r *http.Request) (periods, error) {
	today, err := queryDay(r)
	if err != nil {
		return periods{}, err
	}
	period := r.URL.Query().Get("period")
	if period != "week" && period != "month" {
		return periods{}, invalid("period must be week or month.")
	}
	current, previous := periodStart(period, today.Time, 0), periodStart(period, today.Time, 1)
	// The 31st has no day in a shorter month before: then all of it counts.
	soFar := toDay(previous.Add(today.Time.Sub(current)))
	if !soFar.Time.Before(current) {
		soFar = toDay(current.AddDate(0, 0, -1))
	}
	return periods{
		period, today, toDay(periodStart(period, today.Time, periodsShown-1)), toDay(periodStart(period, today.Time, -1)), previous, soFar,
	}, nil
}

type span struct{ from, to day }

// spans are all of them, the oldest first.
func (p periods) spans() (all []span) {
	for back := periodsShown - 1; back >= 0; back-- {
		all = append(all, span{toDay(periodStart(p.period, p.today.Time, back)), toDay(periodStart(p.period, p.today.Time, back-1).AddDate(0, 0, -1))})
	}
	return all
}

func (s *api) spending(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	at, err := queryPeriods(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		type sum struct {
			Currency        string
			From            day
			Chain           *string
			Total, UntilNow int64
			Receipts        int
		}
		found, err := rows[sum](ctx, tx, `
			select r.currency::text, date_trunc($2, r.purchased_on)::date as "from", min(s.chain) as chain,
				(sum(r.total) * 100)::bigint as total, (coalesce(sum(r.total) filter (where r.purchased_on <= $5), 0) * 100)::bigint as until_now,
				count(*)::integer as receipts
			from public.receipt r left join public.shop s on s.id = r.shop_id
			where r.household_id = $1 and r.purchased_on >= $3 and r.purchased_on < $4 and r.total is not null
			group by r.currency, 2, private.normalise_name(s.chain)
			order by 1, 2, sum(r.total) desc, 3`, m.household, at.period, at.first, at.end, at.soFar)
		if err != nil {
			return nil, err
		}
		list := []currencySpending{}
		for _, one := range found {
			if len(list) == 0 || list[len(list)-1].Currency != one.Currency {
				c := currencySpending{Currency: one.Currency}
				for _, span := range at.spans() {
					c.Periods = append(c.Periods, periodSpending{From: span.from, To: span.to, Shops: []shopSpending{}})
				}
				list = append(list, c)
			}
			c := &list[len(list)-1]
			for i := range c.Periods {
				if p := &c.Periods[i]; p.From.Time.Equal(one.From.Time) {
					p.Total += one.Total
					p.Receipts += one.Receipts
					p.Shops = append(p.Shops, shopSpending{one.Chain, one.Total})
				}
			}
			if one.From.Time.Equal(at.previous) {
				c.PreviousSoFar += one.UntilNow
			}
		}
		// The currency of most receipts first.
		receipts := func(c currencySpending) (n int) {
			for _, p := range c.Periods {
				n += p.Receipts
			}
			return n
		}
		slices.SortStableFunc(list, func(a, b currencySpending) int { return receipts(b) - receipts(a) })
		return map[string]any{"currencies": list}, nil
	})
}

// --- Prices ---

// market is where a household shops: prices are only compared within a country and a currency.
type market struct{ Country, Currency string }

// It is where most receipts of the last 60 days are from, so that a holiday doesn't change it, else the latest.
func findMarket(ctx context.Context, tx db.Tx, m member, today day) (market, error) {
	found, err := rows[market](ctx, tx, `
		select s.country::text, r.currency::text from public.receipt r join public.shop s on s.id = r.shop_id
		where r.household_id = $1 group by s.country, r.currency
		order by count(*) filter (where r.purchased_on >= $2) desc, max(r.purchased_on) desc, 1, 2 limit 1`, m.household, today.minus(priceDays))
	if err != nil || len(found) == 0 {
		return market{"RO", "RON"}, err
	}
	return found[0], nil
}

// seen is what a product cost at a chain in a week.
type seen struct {
	ProductID        pgtype.UUID
	ChainKey, Chain  string
	PriceUnit        string
	Week             day
	UnitPrice        float64
	RegularUnitPrice float64
	Paid, Regular    float64
	LoyaltyCard      bool
	PackAmount       *float64
	PackUnit         *string
}

func bani(amount float64) int64 { return int64(math.Round(amount * 100)) }

func (p seen) onOffer(today day) bool { return p.Week.Time.AddDate(0, 0, offerDays).After(today.Time) }

// now is what it costs per kg, litre or piece today, as far as we know.
func (p seen) now(today day) float64 {
	if p.onOffer(today) {
		return p.UnitPrice
	}
	return p.RegularUnitPrice
}

func (p seen) fresh(today day) bool { return !p.Week.Time.Before(today.minus(priceDays).Time) }

func (p seen) pack() *pack {
	if p.PackAmount == nil || p.PackUnit == nil {
		return nil
	}
	return &pack{*p.PackAmount, *p.PackUnit}
}

// readPrices gives what these products cost since a day, the oldest first.
func readPrices(ctx context.Context, tx db.Tx, m member, where market, products []pgtype.UUID, from day) ([]seen, error) {
	return rows[seen](ctx, tx, `
		select p.product_id, p.chain_key, p.chain, p.price_unit, p.week, p.unit_price::float8, p.regular_unit_price::float8,
			p.paid::float8, p.regular::float8, p.loyalty_card, p.pack_amount::float8, p.pack_unit::text
		from private.prices_seen($1, $2, $3, $4, $5) p order by p.week, p.chain_key, p.product_id`,
		m.household, products, from, where.Country, where.Currency)
}

// bought is the last time a household bought a product, at a price per kg, litre or piece. Without the discount: the end
// of an offer isn't a rise.
type bought struct {
	ProductID pgtype.UUID
	Name      string
	ChainKey  string
	Chain     string
	PriceUnit string
	On        day
	UnitPrice float64
}

func lastBought(ctx context.Context, tx db.Tx, m member, where market, product *pgtype.UUID, from day) ([]bought, error) {
	return rows[bought](ctx, tx, `
		select distinct on (l.product_id) l.product_id, p.canonical_name as name, private.normalise_name(s.chain) as chain_key, s.chain,
			a.price_unit, r.purchased_on as "on", ((l.paid + l.discount) / a.amount)::float8 as unit_price
		from public.receipt_line l
		join public.receipt r on r.id = l.receipt_id
		join public.shop s on s.id = r.shop_id
		join public.product p on p.id = l.product_id
		cross join lateral private.line_amount(l.quantity, l.unit, l.pack_amount, l.pack_unit) a
		where r.household_id = $1 and l.kind = 'item' and ($2::uuid is null or l.product_id = $2) and r.purchased_on >= $3
			and s.country = $4 and r.currency = $5 and l.paid + l.discount > 0
		order by l.product_id, r.purchased_on desc, r.created_at desc, l.line_no`,
		m.household, product, from, where.Country, where.Currency)
}

type priceChange struct {
	Chain     string `json:"chain"`
	BoughtOn  day    `json:"bought_on"`
	PriceUnit string `json:"price_unit"`
	Was       int64  `json:"was"`
	Now       int64  `json:"now"`
	Percent   int    `json:"percent"` // below 0: cheaper
	SeenIn    day    `json:"seen_in"` // the Monday of the week
}

// changeSince compares the last purchase with the newest price at the same chain, seen in a later week. Nil when there is
// none, or it is the same within 1%.
func changeSince(b bought, prices []seen, today day) *priceChange {
	var newest *seen
	for i, p := range prices {
		if p.ProductID == b.ProductID && p.ChainKey == b.ChainKey && p.PriceUnit == b.PriceUnit && p.fresh(today) &&
			p.Week.Time.After(b.On.Time) && (newest == nil || p.Week.Time.After(newest.Week.Time)) {
			newest = &prices[i]
		}
	}
	if newest == nil {
		return nil
	}
	change := priceChange{
		Chain: b.Chain, BoughtOn: b.On, PriceUnit: b.PriceUnit, Was: bani(b.UnitPrice), Now: bani(newest.RegularUnitPrice),
		Percent: int(math.Round((newest.RegularUnitPrice/b.UnitPrice - 1) * 100)), SeenIn: newest.Week,
	}
	if change.Percent == 0 {
		return nil
	}
	return &change
}

type productChange struct {
	Product product `json:"product"`
	priceChange
}

// priceChanges are the products that cost more or less than when the household last bought them, what rose most first.
func (s *api) priceChanges(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	today, err := queryDay(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		where, err := findMarket(ctx, tx, m, today)
		if err != nil {
			return nil, err
		}
		last, err := lastBought(ctx, tx, m, where, nil, today.minus(180))
		if err != nil {
			return nil, err
		}
		var ids []pgtype.UUID
		for _, b := range last {
			ids = append(ids, b.ProductID)
		}
		prices, err := readPrices(ctx, tx, m, where, ids, today.minus(priceDays))
		if err != nil {
			return nil, err
		}
		changes := []productChange{}
		for _, b := range last {
			if c := changeSince(b, prices, today); c != nil {
				changes = append(changes, productChange{product{b.ProductID, b.Name}, *c})
			}
		}
		slices.SortFunc(changes, func(a, b productChange) int {
			return cmp.Or(b.Percent-a.Percent, strings.Compare(a.Product.Name, b.Product.Name), slices.Compare(a.Product.ID.Bytes[:], b.Product.ID.Bytes[:]))
		})
		// Rises from the top, falls from the bottom.
		if const20 := 20; len(changes) > const20 {
			changes = slices.Concat(changes[:const20/2], changes[len(changes)-const20/2:])
		}
		return map[string]any{"currency": where.Currency, "changes": changes}, nil
	})
}

type pricePoint struct {
	Week      day   `json:"week"`
	UnitPrice int64 `json:"unit_price"`
}

type latestPrice struct {
	Week        day    `json:"week"`
	UnitPrice   int64  `json:"unit_price"`
	Paid        int64  `json:"paid"`    // for one piece, or a kilo or litre of what is weighed
	Regular     *int64 `json:"regular"` // before a discount, or null
	LoyaltyCard bool   `json:"loyalty_card"`
	Pack        *pack  `json:"pack"`
}

type shopPrices struct {
	Chain  string       `json:"chain"`
	Now    *int64       `json:"now"` // null: the last price is older than 60 days
	Latest latestPrice  `json:"latest"`
	Points []pricePoint `json:"points"`

	key string
}

type productPrices struct {
	Product   product      `json:"product"`
	Currency  string       `json:"currency"`
	PriceUnit *string      `json:"price_unit"`
	Cheapest  *string      `json:"cheapest"`
	SinceLast *priceChange `json:"since_last"`
	Shops     []shopPrices `json:"shops"`
}

func (s *api) productPrices(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	today, err := queryDay(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		p, err := row[product](ctx, tx, `select id, canonical_name as name from public.product where id = $1`, id)
		if err != nil {
			return nil, err
		}
		where, err := findMarket(ctx, tx, m, today)
		if err != nil {
			return nil, err
		}
		// The household's own "Lapte" and everyone's are one food.
		ids, err := rows[struct{ ID pgtype.UUID }](ctx, tx, `
			select product_id as id from private.foods_like(array[$1::text], array[$2::uuid]) where is_same`, p.Name, p.ID)
		if err != nil {
			return nil, err
		}
		var same []pgtype.UUID
		for _, one := range ids {
			same = append(same, one.ID)
		}
		prices, err := readPrices(ctx, tx, m, where, same, day{pgtype.Date{Time: today.Time.AddDate(0, -historyMonths, 0), Valid: true}})
		if err != nil {
			return nil, err
		}
		for i := range prices {
			prices[i].ProductID = p.ID
		}
		var last *bought
		for _, one := range same {
			found, err := lastBought(ctx, tx, m, where, &one, today.minus(365))
			if err != nil {
				return nil, err
			}
			if len(found) == 1 && (last == nil || found[0].On.Time.After(last.On.Time)) {
				last = &found[0]
				last.ProductID = p.ID
			}
		}
		return newProductPrices(*p, where, prices, last, today), nil
	})
}

func newProductPrices(p product, where market, prices []seen, last *bought, today day) productPrices {
	out := productPrices{Product: p, Currency: where.Currency, Shops: []shopPrices{}}
	// Some are sold by the piece here and by the kilo there. One chart has one unit: what most prices are in.
	units := map[string]int{}
	for _, one := range prices {
		units[one.PriceUnit]++
	}
	for unit, n := range units {
		if out.PriceUnit == nil || n > units[*out.PriceUnit] || n == units[*out.PriceUnit] && unit < *out.PriceUnit {
			out.PriceUnit = new(unit)
		}
	}
	for _, one := range prices { // the oldest first
		if one.PriceUnit != *out.PriceUnit {
			continue
		}
		i := slices.IndexFunc(out.Shops, func(s shopPrices) bool { return s.key == one.ChainKey })
		if i < 0 {
			out.Shops = append(out.Shops, shopPrices{key: one.ChainKey})
			i = len(out.Shops) - 1
		}
		shop := &out.Shops[i]
		shop.Chain, shop.Now = one.Chain, nil
		if one.fresh(today) {
			shop.Now = new(bani(one.now(today)))
		}
		shop.Latest = latestPrice{Week: one.Week, UnitPrice: bani(one.UnitPrice), Paid: bani(one.Paid), LoyaltyCard: one.LoyaltyCard, Pack: one.pack()}
		if one.Regular > one.Paid {
			shop.Latest.Regular = new(bani(one.Regular))
		}
		if n := len(shop.Points); n > 0 && shop.Points[n-1].Week == one.Week { // the household's own and everyone's
			shop.Points = shop.Points[:n-1]
		}
		shop.Points = append(shop.Points, pricePoint{one.Week, bani(one.UnitPrice)})
	}
	slices.SortStableFunc(out.Shops, func(a, b shopPrices) int {
		switch {
		case a.Now == nil && b.Now == nil:
			return strings.Compare(a.key, b.key)
		case a.Now == nil:
			return 1
		case b.Now == nil:
			return -1
		}
		return cmp.Or(cmp.Compare(*a.Now, *b.Now), strings.Compare(a.key, b.key))
	})
	if len(out.Shops) > 0 && out.Shops[0].Now != nil {
		out.Cheapest = &out.Shops[0].Chain
	}
	if last != nil {
		out.SinceLast = changeSince(*last, prices, today)
	}
	return out
}

// --- Where the list is cheapest ---

// listed is something on the list that isn't ticked.
type listed struct {
	ID        pgtype.UUID
	Name      string
	ProductID pgtype.UUID
	Quantity  *float64
	Unit      *string
	// What one weighs, in kg, from the household's estimates.
	PieceKilos *float64
}

// amounts say how much of it every shop is asked for, by the unit of its prices: a shop with a smaller pot isn't cheaper.
// Without an amount that is one pack, of the size that most of these prices are for, or one kilo or litre of what is
// weighed. "2" are two of those. Pieces and kilos can only stand for each other when it is known what one weighs. A price
// in another unit can't be compared.
func (item listed) amounts(prices []seen) map[string]float64 {
	isCounted, times := false, 1.0
	if item.Quantity != nil && item.Unit != nil {
		if *item.Unit != "pc" {
			amount, unit := inPriceUnit(*item.Quantity, *item.Unit)
			return map[string]float64{unit: amount}
		}
		isCounted, times = true, *item.Quantity
	}
	type size struct {
		unit   string
		amount float64
	}
	sizes := map[size]int{}
	for _, p := range prices {
		switch {
		case isCounted && p.PriceUnit == "pc":
			sizes[size{"pc", 1}]++
		case p.PackAmount != nil && p.PackUnit != nil:
			amount, unit := inPriceUnit(*p.PackAmount, *p.PackUnit)
			sizes[size{unit, amount}]++
		case !isCounted:
			sizes[size{p.PriceUnit, 1}]++
		case p.PriceUnit == "kg" && item.PieceKilos != nil:
			sizes[size{"kg", *item.PieceKilos}]++
		}
	}
	if len(sizes) == 0 {
		return nil
	}
	usual := slices.MinFunc(slices.Collect(maps.Keys(sizes)), func(a, b size) int {
		return cmp.Or(sizes[b]-sizes[a], cmp.Compare(a.amount, b.amount), strings.Compare(a.unit, b.unit))
	})
	if isCounted && item.PieceKilos != nil && (usual == size{"pc", 1} || usual == size{"kg", *item.PieceKilos}) {
		return map[string]float64{"pc": times, "kg": times * *item.PieceKilos}
	}
	return map[string]float64{usual.unit: times * usual.amount}
}

// costs are what the item costs at each chain, by chain key, from the cheapest of the products it stands for.
func (item listed) costs(prices []seen, today day) map[string]offer {
	var costs map[string]offer
	amounts := item.amounts(prices)
	for _, p := range prices {
		amount, ok := amounts[p.PriceUnit]
		if !ok {
			continue
		}
		if costs == nil {
			costs = map[string]offer{}
		}
		cost := bani(amount * p.now(today))
		if known, ok := costs[p.ChainKey]; !ok || cost < known.cost {
			costs[p.ChainKey] = offer{p.Chain, cost}
		}
	}
	return costs
}

func inPriceUnit(amount float64, unit string) (float64, string) {
	switch unit {
	case "g":
		return amount / 1000, "kg"
	case "ml":
		return amount / 1000, "l"
	}
	return amount, unit
}

type shopTotal struct {
	Chain   string        `json:"chain"`
	Total   int64         `json:"total"`
	Priced  int           `json:"priced"`
	Missing []pgtype.UUID `json:"missing"`

	key string
}

type splitShop struct {
	Chain string        `json:"chain"`
	Total int64         `json:"total"`
	Items []pgtype.UUID `json:"items"`
}

type split struct {
	Saves int64       `json:"saves"`
	Total int64       `json:"total"`
	Shops []splitShop `json:"shops"`
	// LeftOut are the items that neither sum has: the cheapest shop alone has no price for them, so nothing can be saved.
	LeftOut []pgtype.UUID `json:"left_out"`
}

type listShops struct {
	Currency string      `json:"currency"`
	Items    int         `json:"items"`
	Priced   int         `json:"priced"` // of these somebody has a price
	Cheapest *string     `json:"cheapest"`
	Shops    []shopTotal `json:"shops"`
	Split    *split      `json:"split"`
}

func (s *api) listShops(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	today, err := queryDay(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		where, err := findMarket(ctx, tx, m, today)
		if err != nil {
			return nil, err
		}
		items, err := rows[listed](ctx, tx, `
			select id, name, product_id, quantity::float8, unit::text, null::float8 as piece_kilos
			from public.shopping_list_item where household_id = $1 and not checked order by created_at, id limit 500`, m.household)
		if err != nil || len(items) == 0 {
			return compareShops(where.Currency, items, nil), err
		}
		if err := addPieceWeights(ctx, tx, m, items); err != nil {
			return nil, err
		}

		same, alike, err := pricesOf(ctx, tx, m, where, items, today.minus(priceDays))
		if err != nil {
			return nil, err
		}
		costs := make([]map[string]offer, len(items))
		for i := range costs {
			costs[i] = items[i].costs(newest(same[i]), today)
			if costs[i] == nil { // "Lapte 3,5%" only when nobody has a price for "lapte"
				costs[i] = items[i].costs(newest(alike[i]), today)
			}
		}
		return compareShops(where.Currency, items, costs), nil
	})
}

// pricesOf gives, for each item, the prices of its own product since a day, and of those that only add a number to its name.
func pricesOf(ctx context.Context, tx db.Tx, m member, where market, items []listed, from day) (same, alike [][]seen, err error) {
	names, products := make([]string, len(items)), make([]pgtype.UUID, len(items))
	for i, item := range items {
		names[i], products[i] = item.Name, item.ProductID
	}
	type like struct {
		Ordinal   int
		ProductID pgtype.UUID
		IsSame    bool
	}
	foods, err := rows[like](ctx, tx, `select ordinal, product_id, is_same from private.foods_like($1, $2)`, names, products)
	if err != nil {
		return nil, nil, err
	}
	var ids []pgtype.UUID
	for _, f := range foods {
		ids = append(ids, f.ProductID)
	}
	prices, err := readPrices(ctx, tx, m, where, ids, from)
	if err != nil {
		return nil, nil, err
	}
	of := map[pgtype.UUID][]seen{}
	for _, p := range prices {
		of[p.ProductID] = append(of[p.ProductID], p)
	}
	same, alike = make([][]seen, len(items)), make([][]seen, len(items))
	for _, f := range foods {
		list := alike
		if f.IsSame {
			list = same
		}
		list[f.Ordinal-1] = append(list[f.Ordinal-1], of[f.ProductID]...)
	}
	return same, alike, nil
}

// newest keeps the last price of each product, chain and unit.
func newest(prices []seen) []seen {
	type key struct {
		product     pgtype.UUID
		chain, unit string
	}
	last := map[key]seen{}
	for _, p := range prices {
		k := key{p.ProductID, p.ChainKey, p.PriceUnit}
		if known, ok := last[k]; !ok || p.Week.Time.After(known.Week.Time) {
			last[k] = p
		}
	}
	return slices.Collect(maps.Values(last))
}

// addPieceWeights is for "3 tomatoes" where tomatoes are sold by the kilo.
func addPieceWeights(ctx context.Context, tx db.Tx, m member, items []listed) error {
	var keys []string
	for _, item := range items {
		keys = append(keys, nutrition.Key(item.Name))
	}
	type weight struct {
		Food  string
		Kilos float64
	}
	found, err := rows[weight](ctx, tx, `
		select food, (piece_grams / 1000)::float8 as kilos from public.food_estimate
		where household_id = $1 and food = any ($2) and piece_grams is not null`, m.household, keys)
	if err != nil {
		return err
	}
	for _, f := range found {
		for i, key := range keys {
			if key == f.Food {
				items[i].PieceKilos = &f.Kilos
			}
		}
	}
	return nil
}

// offer is what one item of the list costs at a chain.
type offer struct {
	chain string
	cost  int64
}

// compareShops adds up the list at every chain. costs has, for each item, its cost by chain key.
//
// Totals must stand for the same items to be compared: where a chain has no price for one that another has, the price in
// the middle of the others counts. A chain that knows less than half of them can't be the cheapest.
func compareShops(currency string, items []listed, costs []map[string]offer) listShops {
	out := listShops{Currency: currency, Items: len(items), Shops: []shopTotal{}}
	names, usual := map[string]string{}, make([]int64, len(items))
	for i := range costs {
		var all []int64
		for key, o := range costs[i] {
			if names[key] == "" || o.chain < names[key] {
				names[key] = o.chain
			}
			all = append(all, o.cost)
		}
		if len(all) > 0 {
			slices.Sort(all)
			// Of an even number, half way between the two in the middle: not knowing a price is no advantage.
			usual[i] = (all[(len(all)-1)/2] + all[len(all)/2] + 1) / 2
			out.Priced++
		}
	}
	for key, chain := range names {
		shop := shopTotal{Chain: chain, Missing: []pgtype.UUID{}, key: key}
		for i, item := range items {
			if o, ok := costs[i][key]; ok {
				shop.Total += o.cost
				shop.Priced++
			} else {
				shop.Total += usual[i]
				shop.Missing = append(shop.Missing, item.ID)
			}
		}
		out.Shops = append(out.Shops, shop)
	}
	enough := func(s shopTotal) bool { return 2*s.Priced >= out.Priced }
	slices.SortFunc(out.Shops, func(a, b shopTotal) int {
		if enough(a) != enough(b) {
			if enough(a) {
				return -1
			}
			return 1
		}
		return cmp.Or(cmp.Compare(a.Total, b.Total), b.Priced-a.Priced, strings.Compare(a.key, b.key))
	})
	if len(out.Shops) < 2 || !enough(out.Shops[1]) {
		return out // nothing to compare with
	}
	out.Cheapest = &out.Shops[0].Chain
	out.Split = bestSplit(currency, items, costs, out.Shops)
	return out
}

// bestSplit is the pair of chains that saves most against the cheapest one, or nil when it isn't worth it. Only what the
// cheapest chain has a price for is in it, and the two together must have one for all of that: nobody should go to two
// shops to find that the rest costs who knows what.
func bestSplit(currency string, items []listed, costs []map[string]offer, shops []shopTotal) *split {
	base := shops[0]
	var best *split
	for a := range shops {
		for _, second := range shops[a+1:] {
			if this := splitBetween(items, costs, base, shops[a], second); this != nil && (best == nil || this.Saves > best.Saves) {
				best = this
			}
		}
	}
	if best == nil || best.Saves < splitLeast(currency) || best.Saves*100 < splitPercent*base.Total {
		return nil
	}
	return best
}

// splitBetween is nil when these two can't replace the base, or one of them does it alone.
func splitBetween(items []listed, costs []map[string]offer, base, one, two shopTotal) *split {
	this := split{Shops: []splitShop{{Chain: one.Chain}, {Chain: two.Chain}}, LeftOut: []pgtype.UUID{}}
	for i, item := range items {
		now, ok := costs[i][base.key]
		if !ok {
			this.LeftOut = append(this.LeftOut, item.ID)
			continue
		}
		first, inFirst := costs[i][one.key]
		other, inOther := costs[i][two.key]
		if !inFirst && !inOther {
			return nil
		}
		at, cost := 0, first.cost
		if !inFirst || inOther && other.cost < first.cost {
			at, cost = 1, other.cost
		}
		this.Shops[at].Total += cost
		this.Shops[at].Items = append(this.Shops[at].Items, item.ID)
		this.Total += cost
		this.Saves += now.cost - cost
	}
	if len(this.Shops[0].Items) == 0 || len(this.Shops[1].Items) == 0 {
		return nil
	}
	return &this
}
