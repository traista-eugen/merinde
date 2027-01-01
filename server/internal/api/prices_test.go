package api

import (
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgtype"
)

// Prices from other households. 2026-10-26 is a Monday; "today" is Friday 2026-10-30.
const (
	lidl     = "00000000-0000-0000-0000-00000000050a"
	mega     = "00000000-0000-0000-0000-00000000050b"
	kaufland = "00000000-0000-0000-0000-0000000000d5"
	cream    = "00000000-0000-0000-0000-0000000005c1"
	bananas  = "00000000-0000-0000-0000-0000000005c2"
	pricesOn = "?today=2026-10-30"
)

func newPrices(t *testing.T) *homes {
	h := newHomes(t)
	h.exec(`insert into public.shop (id, chain) values ('` + lidl + `', 'Lidl'), ('` + mega + `', 'Mega Image')`)
	h.exec(`insert into public.product (id, canonical_name) values ('` + cream + `', 'Smântână 20%'), ('` + bananas + `', 'Banane')`)
	return h
}

// others saw this price: in lei per kg, l or pc.
func (h *homes) others(shop, product, week string, unitPrice float64, unit string, more ...string) {
	h.t.Helper()
	columns, values := "", ""
	if len(more) == 2 {
		columns, values = ", "+more[0], ", "+more[1]
	}
	h.exec(fmt.Sprintf(`insert into public.price_observation (product_id, shop_id, observed_on, unit_price, price_unit, price_paid, currency%s)
		values ('%s', '%s', '%s', %g, '%s', %g, 'RON'%s)`, columns, product, shop, week, unitPrice, unit, unitPrice, values))
}

// buys saves a receipt with one line for each "paid|line".
func (h *homes) buys(token, chain, date string, total int, lines ...string) {
	h.t.Helper()
	h.want("PUT", "/v1/receipts/"+h.sqlID(), token, fmt.Sprintf(`{"date": "%s", "currency": "RON", "total": %d, "save_anyway": true,
		"shop": {"chain": "%s"}, "lines": [%s]}`, date, total, chain, strings.Join(lines, ",")), 200)
}

func (h *homes) sqlID() string { return strings.Trim(h.sql(`select gen_random_uuid()`), `"`) }

func TestSpending(t *testing.T) {
	t.Parallel()
	h := newPrices(t) // and Ana's receipt: Kaufland, 1 October, 7.77
	h.buys(h.ana, "Lidl", "2026-10-30", 10010)
	h.buys(h.ioana, "LIDL", "2026-10-05", 1)
	h.buys(h.ana, "", "2026-10-26", 250)
	h.buys(h.ana, "Lidl", "2026-09-30", 3000)
	h.buys(h.ana, "Lidl", "2026-09-29", 500)
	h.buys(h.ana, "Lidl", "2026-04-30", 99999) // more than six months ago
	h.buys(h.bogdan, "Lidl", "2026-10-30", 77777)
	h.want("PUT", "/v1/receipts/"+h.sqlID(), h.ana, `{"date": "2026-10-30", "currency": "EUR", "total": 1200, "shop": {"chain": "Lidl", "country": "DE"}, "lines": []}`, 200)

	month := h.want("GET", "/v1/spending?period=month&today=2026-10-30", h.ana, "", 200)
	ron := at(month, "currencies", 0)
	h.is("lei first, as most receipts are", at(ron, "currency"), `"RON"`)
	h.is("October", at(ron, "periods", 5), `{"from": "2026-10-01", "to": "2026-10-31", "total": 11038, "receipts": 4,
		"shops": [{"chain": "Lidl", "total": 10011}, {"chain": "Kaufland", "total": 777}, {"chain": null, "total": 250}]}`)
	h.is("September", []any{at(ron, "periods", 4, "from"), at(ron, "periods", 4, "to"), at(ron, "periods", 4, "total")}, `["2026-09-01", "2026-09-30", 3500]`)
	h.is("the first", at(ron, "periods", 0), `{"from": "2026-05-01", "to": "2026-05-31", "total": 0, "receipts": 0, "shops": []}`)
	h.is("euros on their own", []any{at(month, "currencies", 1, "currency"), at(month, "currencies", 1, "periods", 5, "total")}, `["EUR", 1200]`)
	h.is("by the 30th", at(ron, "previous_so_far"), `3500`)
	h.is("by the 29th", at(h.want("GET", "/v1/spending?period=month&today=2026-10-29", h.ana, "", 200), "currencies", 0, "previous_so_far"), `500`)
	h.is("the 31st, after a month of 30 days", at(h.want("GET", "/v1/spending?period=month&today=2026-10-31", h.ana, "", 200), "currencies", 0, "previous_so_far"), `3500`)

	week := at(h.want("GET", "/v1/spending?period=week&today=2026-10-30", h.ana, "", 200), "currencies", 0)
	h.is("this week", []any{at(week, "periods", 5, "from"), at(week, "periods", 5, "to"), at(week, "periods", 5, "total")}, `["2026-10-26", "2026-11-01", 10260]`)
	h.is("over the new month", []any{at(week, "periods", 1, "from"), at(week, "periods", 1, "total")}, `["2026-09-28", 4277]`)
	sunday := at(h.want("GET", "/v1/spending?period=week&today=2026-11-01", h.ana, "", 200), "currencies", 0)
	h.is("Sunday ends a week", at(sunday, "periods", 5, "from"), `"2026-10-26"`)

	h.is("nothing yet", h.want("GET", "/v1/spending?period=week&today=2020-01-01", h.ana, "", 200), `{"currencies": []}`)
	h.refused("GET", "/v1/spending?period=year&today=2026-10-30", h.ana, "", 400, "invalid_request")
	h.refused("GET", "/v1/spending?period=week", h.ana, "", 400, "invalid_request")
}

func TestProductPrices(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	h.others(kaufland, cream, "2026-10-26", 34.75, "kg", "pack_amount, pack_unit, regular_price, loyalty_card_needed", "400, 'g', 40, true")
	h.others(lidl, cream, "2026-10-19", 39.90, "kg")
	h.others(lidl, cream, "2026-10-26", 41.45, "kg")
	h.others(lidl, cream, "2026-10-26", 42.00, "kg")
	h.others(lidl, cream, "2026-10-26", 43.00, "kg")
	h.others(mega, cream, "2026-08-03", 20, "kg")   // too old to be a price of today
	h.others(mega, cream, "2026-07-27", 20, "kg")   // more than 3 months ago
	h.others(mega, cream, "2026-10-26", 4999, "kg") // a joke
	h.others(mega, cream, "2026-10-26", 0.05, "kg") // another
	h.others(mega, cream, "2026-10-26", 9, "pc")    // most are per kg

	prices := h.want("GET", "/v1/products/"+cream+"/prices"+pricesOn, h.ana, "", 200)
	h.is("product", at(prices, "product", "name"), `"Smântână 20%"`)
	h.is("per", []any{at(prices, "price_unit"), at(prices, "currency"), at(prices, "cheapest"), at(prices, "since_last")}, `["kg", "RON", "Kaufland", null]`)
	h.is("Kaufland", at(prices, "shops", 0), `{"chain": "Kaufland", "now": 3475, "points": [{"week": "2026-10-26", "unit_price": 3475}],
		"latest": {"week": "2026-10-26", "unit_price": 3475, "paid": 3475, "regular": 4000, "loyalty_card": true, "pack": {"amount": 400, "unit": "g"}}}`)
	h.is("Lidl: the one in the middle", at(prices, "shops", 1, "points"), `[{"week": "2026-10-19", "unit_price": 3990}, {"week": "2026-10-26", "unit_price": 4200}]`)
	h.is("Mega: not now", []any{at(prices, "shops", 2, "chain"), at(prices, "shops", 2, "now"), at(prices, "shops", 2, "points")}, `["Mega Image", null, [{"week": "2026-08-03", "unit_price": 2000}]]`)

	// An offer of three weeks ago is over.
	later := h.want("GET", "/v1/products/"+cream+"/prices?today=2026-11-18", h.ana, "", 200)
	h.is("without the discount", []any{at(later, "shops", 0, "chain"), at(later, "shops", 0, "now")}, `["Kaufland", 4000]`)

	// Since the last purchase, and only its own chain counts.
	h.buys(h.ana, "Lidl", "2026-10-20", 1494, `{"product_id": "`+cream+`", "quantity": 2, "pack": {"amount": 200, "unit": "g"}, "paid": 1400, "discount": 94}`)
	h.is("the rise", at(h.want("GET", "/v1/products/"+cream+"/prices"+pricesOn, h.ana, "", 200), "since_last"), `{"chain": "Lidl", "bought_on": "2026-10-20",
		"price_unit": "kg", "was": 3735, "now": 4200, "percent": 12, "seen_in": "2026-10-26"}`)
	week := func(token string) any {
		return at(h.want("GET", "/v1/products/"+cream+"/prices"+pricesOn, token, "", 200), "shops", 1, "points", 0, "unit_price")
	}
	h.is("what she typed counts for her", week(h.ana), `3500`)
	h.is("and for nobody else", week(h.bogdan), `3990`)
	changes := h.want("GET", "/v1/price-changes"+pricesOn, h.ioana, "", 200)
	h.is("in the list too", changes, `{"currency": "RON", "changes": [{"product": {"id": "`+cream+`", "name": "Smântână 20%"}, "chain": "Lidl", "bought_on": "2026-10-20",
		"price_unit": "kg", "was": 3735, "now": 4200, "percent": 12, "seen_in": "2026-10-26"}]}`)
	h.is("not another household's", h.want("GET", "/v1/price-changes"+pricesOn, h.bogdan, "", 200), `{"currency": "RON", "changes": []}`)
	h.buys(h.ana, "Lidl", "2026-10-27", 800, `{"product_id": "`+cream+`", "pack": {"amount": 200, "unit": "g"}, "paid": 800}`)
	h.is("bought again since", h.want("GET", "/v1/price-changes"+pricesOn, h.ana, "", 200), `{"currency": "RON", "changes": []}`)

	h.refused("GET", "/v1/products/"+nowhere+"/prices"+pricesOn, h.ana, "", 404, "gone")
	h.refused("GET", "/v1/products/"+cream+"/prices", h.ana, "", 400, "invalid_request")
}

// What a household named itself is only in its own prices.
func TestOwnPrices(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	h.buys(h.ana, "Piața Obor", "2026-10-27", 3500, `{"name": "Zacuscă de casă", "pack": {"amount": 350, "unit": "g"}, "paid": 1750}`)
	id := strings.Trim(h.sql(`select id from public.product where canonical_name = 'Zacuscă de casă'`), `"`)
	h.is("mine", at(h.want("GET", "/v1/products/"+id+"/prices"+pricesOn, h.ioana, "", 200), "shops", 0, "now"), `5000`)
	h.refused("GET", "/v1/products/"+id+"/prices"+pricesOn, h.bogdan, "", 404, "gone")
	h.is("nothing in the pool", h.pool(), `"null"`)
	// Nor is what somebody typed, but the household sees it.
	h.buys(h.ana, "Lidl", "2026-10-27", 800, `{"product_id": "`+cream+`", "pack": {"amount": 200, "unit": "g"}, "paid": 800}`)
	h.is("typed at home", at(h.want("GET", "/v1/products/"+cream+"/prices"+pricesOn, h.ioana, "", 200), "shops", 0, "now"), `4000`)
	h.is("not elsewhere", h.want("GET", "/v1/products/"+cream+"/prices"+pricesOn, h.bogdan, "", 200)["shops"], `[]`)

	// Euros and lei, Romania and Germany: never in one comparison.
	h.exec(`insert into public.shop (id, chain, country, currency) values ('00000000-0000-0000-0000-00000000050d', 'Rewe', 'DE', 'EUR')`)
	h.exec(`insert into public.price_observation (product_id, shop_id, observed_on, unit_price, price_unit, price_paid, currency)
		values ('` + milk + `', '00000000-0000-0000-0000-00000000050d', '2026-10-26', 1, 'l', 1, 'EUR')`)
	h.others(lidl, milk, "2026-10-26", 7, "l")
	h.is("in lei", at(h.want("GET", "/v1/products/"+milk+"/prices"+pricesOn, h.ana, "", 200), "shops"), `[{"chain": "Lidl", "now": 700, "points": [{"week": "2026-10-26", "unit_price": 700}],
		"latest": {"week": "2026-10-26", "unit_price": 700, "paid": 700, "regular": null, "loyalty_card": false, "pack": null}}]`)
}

func TestListShops(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	h.exec(`delete from public.shopping_list_item`)
	h.is("an empty list", h.want("GET", "/v1/list/shops"+pricesOn, h.ana, "", 200), `{"currency": "RON", "items": 0, "priced": 0, "cheapest": null, "shops": [], "split": null}`)
	add := func(id, name, amount string, checked bool) string {
		id = "aaaaaaaa-0000-0000-0000-0000000001" + id
		h.exec(fmt.Sprintf(`insert into public.shopping_list_item (id, household_id, name, quantity, unit, checked) values ('%s', '%s', '%s', %s, %t)`, id, anasHome, name, amount, checked))
		return id
	}
	milkItem := add("01", "lapte", "3, 'l'", false)
	creamItem := add("02", "Smantana", "null, null", false) // stands for "Smântână 20%"
	bananaItem := add("03", "Banane", "4, 'pc'", false)
	soap := add("04", "Săpun", "1, 'pc'", false)
	add("05", "Sare", "1, 'kg'", true) // ticked
	h.exec(`insert into public.food_estimate (household_id, food, piece_grams) values ('` + anasHome + `', 'banane', 150)`)
	for shop, prices := range map[string][3]float64{lidl: {7, 41.45, 10}, kaufland: {9, 20, 9}} {
		h.others(shop, milk, "2026-10-26", prices[0], "l")
		h.others(shop, milk, "2026-10-19", 5, "l") // the newest counts
		h.others(shop, cream, "2026-10-26", prices[1], "kg", "pack_amount, pack_unit", "400, 'g'")
		h.others(shop, bananas, "2026-10-26", prices[2], "kg")
	}
	h.others(mega, bananas, "2026-10-26", 2, "kg")
	h.others(mega, salt, "2026-10-26", 1, "kg")
	h.exec(`insert into public.product (id, canonical_name) values ('00000000-0000-0000-0000-0000000005c3', 'Lapte de cocos')`)
	h.others(mega, "00000000-0000-0000-0000-0000000005c3", "2026-10-26", 1, "l")

	// Somebody has a price for plain milk, so that is what the list means.
	h.exec(`insert into public.product (id, canonical_name) values ('00000000-0000-0000-0000-0000000005c4', 'Lapte 1,5%')`)
	h.others(mega, "00000000-0000-0000-0000-0000000005c4", "2026-10-26", 1, "l")

	got := h.want("GET", "/v1/list/shops"+pricesOn, h.ana, "", 200)
	h.is("how many", []any{got["items"], got["priced"], got["cheapest"]}, `[4, 3, "Kaufland"]`)
	// 27 + 8 + 5.40; 21 + 16.58 + 6; Mega only has the bananas, and the others count half way between the two: 24 + 12.29 + 1.20.
	h.is("shops", got["shops"], `[{"chain": "Kaufland", "total": 4040, "priced": 3, "missing": ["`+soap+`"]},
		{"chain": "Lidl", "total": 4358, "priced": 3, "missing": ["`+soap+`"]},
		{"chain": "Mega Image", "total": 3749, "priced": 1, "missing": ["`+milkItem+`", "`+creamItem+`", "`+soap+`"]}]`)
	h.is("a split", got["split"], `{"saves": 600, "total": 3440, "shops": [
		{"chain": "Kaufland", "total": 1340, "items": ["`+creamItem+`", "`+bananaItem+`"]}, {"chain": "Lidl", "total": 2100, "items": ["`+milkItem+`"]}], "left_out": ["`+soap+`"]}`)

	h.exec(`update public.shopping_list_item set quantity = 2 where id = '` + milkItem + `'`)
	h.is("saving 4 lei isn't worth it", at(h.want("GET", "/v1/list/shops"+pricesOn, h.ana, "", 200), "split"), `null`)
}

func TestChangeSince(t *testing.T) {
	on := func(text string) day { d, _ := parseDay(text); return d }
	b := bought{ChainKey: "lidl", PriceUnit: "kg", On: on("2026-07-01"), UnitPrice: 10}
	price := func(week, chain, unit string, regular float64) seen {
		return seen{Week: on(week), ChainKey: chain, PriceUnit: unit, UnitPrice: 1, RegularUnitPrice: regular}
	}
	for name, c := range map[string]struct {
		prices  []seen
		percent int
	}{
		"nothing seen":           {nil, 0},
		"the newest":             {[]seen{price("2026-10-19", "lidl", "kg", 12), price("2026-10-26", "lidl", "kg", 9)}, -10},
		"too long ago":           {[]seen{price("2026-08-24", "lidl", "kg", 12)}, 0},
		"60 days ago":            {[]seen{price("2026-08-31", "lidl", "kg", 12)}, 20},
		"another chain":          {[]seen{price("2026-10-26", "mega", "kg", 12)}, 0},
		"another unit":           {[]seen{price("2026-10-26", "lidl", "pc", 12)}, 0},
		"the same, nearly":       {[]seen{price("2026-10-26", "lidl", "kg", 10.04)}, 0},
		"the week it was bought": {[]seen{price("2026-06-29", "lidl", "kg", 12)}, 0},
	} {
		percent := 0
		if change := changeSince(b, c.prices, on("2026-10-30")); change != nil {
			percent = change.Percent
		}
		if percent != c.percent {
			t.Errorf("%s: got %d%%, want %d%%", name, percent, c.percent)
		}
	}
}

// Every shop is asked for the same amount.
func TestCostsOfAnItem(t *testing.T) {
	today, _ := parseDay("2026-10-30")
	price := func(chain, unit string, one float64, pack float64, packUnit string) seen {
		p := seen{ChainKey: chain, Chain: chain, PriceUnit: unit, Week: today, UnitPrice: one, RegularUnitPrice: one}
		if pack > 0 {
			p.PackAmount, p.PackUnit = &pack, &packUnit
		}
		return p
	}
	loose := func(chain string, one float64) seen { return price(chain, "kg", one, 0, "") }
	small, big, other := price("A", "kg", 40, 200, "g"), price("B", "kg", 34.75, 400, "g"), price("C", "kg", 36, 400, "g")
	n := func(v float64) *float64 { return &v }
	pc, g := "pc", "g"
	for name, c := range map[string]struct {
		item   listed
		prices []seen
		want   string
	}{
		"the usual pack everywhere":         {listed{}, []seen{small, big, other}, "A1600 B1390 C1440"},
		"as many of one as of another":      {listed{}, []seen{big, small}, "A800 B695"},
		"two of them":                       {listed{Quantity: n(2), Unit: &pc}, []seen{small, big, other}, "A3200 B2780 C2880"},
		"weighed, and in a pack":            {listed{}, []seen{loose("A", 10), loose("B", 12), price("C", "kg", 8, 500, "g")}, "A1000 B1200 C800"},
		"a pound":                           {listed{Quantity: n(500), Unit: &g}, []seen{small, big, price("C", "l", 1, 1, "l")}, "A2000 B1738"},
		"pieces that we know the weight of": {listed{Quantity: n(3), Unit: &pc, PieceKilos: n(0.2)}, []seen{loose("A", 10), loose("B", 12), price("C", "pc", 2.5, 1, "pc")}, "A600 B720 C750"},
		"and that we don't":                 {listed{Quantity: n(3), Unit: &pc}, []seen{price("A", "pc", 2, 1, "pc"), price("B", "pc", 3, 1, "pc"), price("C", "kg", 8, 500, "g")}, "A600 B900"},
		"ten eggs":                          {listed{Quantity: n(10), Unit: &pc}, []seen{price("A", "pc", 1, 10, "pc"), price("B", "pc", 1.1, 6, "pc")}, "A1000 B1100"},
		"eggs":                              {listed{}, []seen{price("A", "pc", 1, 10, "pc"), price("B", "pc", 1.1, 10, "pc"), price("C", "pc", 0.9, 6, "pc")}, "A1000 B1100 C900"},
		"nothing says how much":             {listed{Quantity: n(3), Unit: &pc}, []seen{loose("A", 10)}, ""},
	} {
		var got []string
		costs := c.item.costs(c.prices, today)
		for _, chain := range slices.Sorted(maps.Keys(costs)) {
			got = append(got, chain+strconv.Itoa(int(costs[chain].cost)))
		}
		if all := strings.Join(got, " "); all != c.want {
			t.Errorf("%s: got %q, want %q", name, all, c.want)
		}
	}
}

// A holiday doesn't change where a household shops.
func TestUsualMarket(t *testing.T) {
	t.Parallel()
	h := newPrices(t) // and Ana's receipt of 1 October
	currency := func(today string) any {
		return h.want("GET", "/v1/list/shops?today="+today, h.ana, "", 200)["currency"]
	}
	h.buys(h.ana, "Lidl", "2026-10-05", 1000)
	h.want("PUT", "/v1/receipts/"+h.sqlID(), h.ana, `{"date": "2026-10-29", "currency": "EUR", "total": 1200, "shop": {"chain": "Lidl", "country": "DE"}, "lines": []}`, 200)
	h.is("one receipt from Germany", currency("2026-10-30"), `"RON"`)
	h.is("nothing for a long time but that", currency("2026-12-20"), `"EUR"`)
	h.buys(h.ana, "Lidl", "2026-12-01", 1000)
	h.is("as many of both", currency("2026-12-20"), `"RON"`)
}

func TestCompareShops(t *testing.T) {
	items := make([]listed, 4)
	for i := range items {
		items[i].ID = pgtype.UUID{Bytes: [16]byte{byte(i)}, Valid: true}
	}
	costs := func(list ...string) (all []map[string]offer) {
		for _, one := range list {
			at := map[string]offer{}
			for _, shop := range strings.Fields(one) {
				var cost int64
				_, _ = fmt.Sscan(shop[1:], &cost)
				at[shop[:1]] = offer{shop[:1], cost}
			}
			all = append(all, at)
		}
		return all
	}
	for _, c := range []struct {
		name, currency, cheapest, split string
		costs                           []map[string]offer
	}{
		{"one shop", "RON", "", "", costs("A100", "A100", "", "")},
		{"just worth it", "RON", "A", "A8500+B0500 -23", costs("A8500 B9999", "A1000 B500", "", "")},
		{"a ban short of 5 lei", "RON", "A", "", costs("A5000 B9999", "A1000 B501", "", "")},
		{"5 lei of more than 100", "RON", "A", "", costs("A9600 B10999", "A1000 B500", "", "")},
		{"a euro is worth more", "EUR", "A", "A1000+B0100 -23", costs("A1000 B2000", "A200 B100", "", "")},
		// Only C has the last one, and B none of the cheap ones: nothing is saved by not knowing a price.
		{"unknown saves nothing", "RON", "A", "", costs("A1000 B1000", "A1000 B1000", "A1000", "C1 D9000")},
		{"nor costs anything", "RON", "A", "A5000+B0400 -23", costs("A5000 B5999", "A1000 B400", "B3000 C3000", "")},
		// B and C save more, but nobody knows what the third costs there.
		{"two shops without the rest", "RON", "A", "A6000+B4000 -3", costs("A5000 B4000 D9000", "A5000 C4000 D9000", "A1000 D9000", "")},
		// Half way between 12 and 20 counts for C, not the 12.
		{"not knowing isn't cheap", "RON", "A", "", costs("A1000 B1000 C900", "A1200 B2000", "", "")},
		{"too little known", "RON", "A", "", costs("A900 B1000", "A900 B1000", "A900 B1000", "C1")},
	} {
		t.Run(c.name, func(t *testing.T) {
			got := compareShops(c.currency, items, c.costs)
			cheapest, split := "", ""
			if got.Cheapest != nil {
				cheapest = *got.Cheapest
			}
			if got.Split != nil {
				split = fmt.Sprintf("%s%04d+%s%04d", got.Split.Shops[0].Chain, got.Split.Shops[0].Total, got.Split.Shops[1].Chain, got.Split.Shops[1].Total)
				if len(got.Split.LeftOut) > 0 {
					split += " -"
				}
				for _, id := range got.Split.LeftOut {
					split += strconv.Itoa(int(id.Bytes[0]))
				}
				if sum := got.Split.Shops[0].Total + got.Split.Shops[1].Total; got.Split.Total != sum {
					t.Errorf("the split is %d, and its shops %d", got.Split.Total, sum)
				}
			}
			if cheapest != c.cheapest || split != c.split {
				t.Errorf("got %q, %q; want %q, %q", cheapest, split, c.cheapest, c.split)
			}
		})
	}
}
