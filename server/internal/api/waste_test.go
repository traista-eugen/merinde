package api

import (
	"fmt"
	"strings"
	"testing"
)

const wasteOn = "&today=2026-10-30&zone=Europe/Bucharest"

// tosses throws food away at a moment, as the app does: `what` is the rest of the change.
func (h *homes) tosses(token, item, what, when string) (batch string) {
	h.t.Helper()
	batch = h.sqlID()
	h.want("PUT", "/v1/pantry/batches/"+batch, token, fmt.Sprintf(`{"changes": [{"action": "thrown_away", "item_id": "%s"%s}]}`, item, what), 200)
	h.exec(fmt.Sprintf(`update public.pantry_event set occurred_at = '%s' where batch_id = '%s'`, when, batch))
	return batch
}

// has adds food to the pantry by hand.
func (h *homes) has(token, food string) string {
	h.t.Helper()
	items := at(h.want("PUT", "/v1/pantry/batches/"+h.sqlID(), token, `{"changes": [{"action": "add", `+food+`}]}`, 200), "items")
	return at(items, 0, "id").(string)
}

func (h *homes) itemOf(product string) string {
	h.t.Helper()
	return strings.Trim(h.sql(`select id from public.pantry_item where household_id = '`+anasHome+`' and product_id = '`+product+`' order by created_at desc limit 1`), `"`)
}

func TestWaste(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	h.is("nothing yet", h.want("GET", "/v1/waste?period=month"+wasteOn, h.ana, "", 200)["products"], `[]`)

	// 800 g of cream for 16 lei, and a quarter of it goes: that is known, whatever others pay.
	h.buys(h.ana, "Lidl", "2026-10-20", 1600, `{"product_id": "`+cream+`", "quantity": 2, "pack": {"amount": 400, "unit": "g"}, "paid": 1600, "pantry": true}`)
	h.others(mega, cream, "2026-10-26", 90, "kg")
	h.tosses(h.ana, h.itemOf(cream), `, "quantity": 0.2, "unit": "kg"`, "2026-10-28 12:00Z")
	h.tosses(h.ioana, h.itemOf(cream), `, "quantity": 100, "unit": "g"`, "2026-10-29 12:00Z")

	// Bananas typed by hand: the middle of what others paid that week.
	banana := h.has(h.ana, `"product_id": "`+bananas+`", "name": "Banane", "quantity": 5, "unit": "kg"`)
	h.others(lidl, bananas, "2026-10-26", 6, "kg")
	h.others(mega, bananas, "2026-10-26", 8, "kg")
	h.others(kaufland, bananas, "2026-09-07", 2, "kg")
	h.tosses(h.ana, banana, `, "quantity": 1500, "unit": "g"`, "2026-10-27 12:00Z")
	h.tosses(h.ana, banana, `, "quantity": 1, "unit": "kg"`, "2026-09-08 12:00Z") // by September's price

	// Nobody knows what this costs.
	h.tosses(h.ana, h.has(h.ana, `"name": "Zacuscă", "quantity": 1, "unit": "pc"`), "", "2026-10-27 12:00Z")

	// None of these is waste in October.
	h.tosses(h.bogdan, h.has(h.bogdan, `"product_id": "`+bananas+`", "name": "Banane", "quantity": 9, "unit": "kg"`), "", "2026-10-27 12:00Z")
	h.want("DELETE", "/v1/pantry/batches/"+h.tosses(h.ana, banana, `, "quantity": 100, "unit": "g"`, "2026-10-27 12:00Z"), h.ana, "", 200)
	h.want("PUT", "/v1/pantry/batches/"+h.sqlID(), h.ana, `{"changes": [{"action": "used", "item_id": "`+banana+`", "quantity": 100, "unit": "g"}]}`, 200)
	h.exec(`update public.pantry_event set occurred_at = '2026-10-27 12:00Z' where reason = 'used'`)

	month := h.want("GET", "/v1/waste?period=month"+wasteOn, h.ioana, "", 200)
	h.is("October", at(month, "periods", 5), `{"from": "2026-10-01", "to": "2026-10-31", "items": 4, "value": 1650, "estimated": true, "unpriced": 1}`)
	h.is("September", at(month, "periods", 4), `{"from": "2026-09-01", "to": "2026-09-30", "items": 1, "value": 200, "estimated": true, "unpriced": 0}`)
	h.is("the first", at(month, "periods", 0), `{"from": "2026-05-01", "to": "2026-05-31", "items": 0, "value": 0, "estimated": false, "unpriced": 0}`)
	h.is("in", month["currency"], `"RON"`)
	h.is("by the 30th of September", at(month, "previous_so_far", "value"), `200`)
	h.is("most often first", month["products"], `[
		{"product": {"id": "`+cream+`", "name": "Smântână 20%"}, "items": 2, "value": 600, "estimated": false, "unpriced": 0},
		{"product": {"id": "`+bananas+`", "name": "Banane"}, "items": 1, "value": 1050, "estimated": true, "unpriced": 0},
		{"product": {"id": `+h.sql(`select to_json(id) from public.product where canonical_name = 'Zacuscă'`)+`, "name": "Zacuscă"}, "items": 1, "value": 0, "estimated": false, "unpriced": 1}]`)
	h.is("by the 7th", at(h.want("GET", "/v1/waste?period=month&today=2026-10-07&zone=Europe/Bucharest", h.ana, "", 200), "previous_so_far", "items"), `0`)
	week := h.want("GET", "/v1/waste?period=week"+wasteOn, h.ana, "", 200)
	h.is("this week", at(week, "periods", 5), `{"from": "2026-10-26", "to": "2026-11-01", "items": 4, "value": 1650, "estimated": true, "unpriced": 1}`)
	h.is("not September", at(week, "periods", 0, "from"), `"2026-09-21"`)
	// The household's own "BANANE" are bananas too, and then the most often.
	h.exec(`insert into public.product (id, canonical_name, household_id) values ('00000000-0000-0000-0000-0000000005c9', 'BANANE', '` + anasHome + `')`)
	own := h.has(h.ana, `"product_id": "00000000-0000-0000-0000-0000000005c9", "name": "BANANE", "quantity": 3, "unit": "kg"`)
	h.tosses(h.ana, own, `, "quantity": 1, "unit": "kg"`, "2026-10-26 12:00Z")
	h.tosses(h.ana, own, `, "quantity": 1, "unit": "kg"`, "2026-10-26 12:00Z")
	h.is("one food", at(h.want("GET", "/v1/waste?period=week"+wasteOn, h.ana, "", 200), "products", 0), `{"product": {"id": "`+bananas+`", "name": "Banane"}, "items": 3, "value": 2450, "estimated": true, "unpriced": 0}`)
	h.is("Bogdan's", at(h.want("GET", "/v1/waste?period=month"+wasteOn, h.bogdan, "", 200), "periods", 5, "items"), `1`)

	for _, query := range []string{"?period=month&today=2026-10-30", "?period=month&today=2026-10-30&zone=Europe/Atlantis", "?period=year" + wasteOn, "?period=week&zone=UTC"} {
		h.refused("GET", "/v1/waste"+query, h.ana, "", 400, "invalid_request")
	}
}

// The day is the one on the phone, not that of the server.
func TestWasteByTheDayAtHome(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	h.tosses(h.ana, anasMilk, `, "quantity": 1`, "2026-09-30 21:30Z")
	h.tosses(h.ana, anasMilk, `, "quantity": 1`, "2026-10-31 22:30Z")
	items := func(zone string) any {
		answer := h.want("GET", "/v1/waste?period=month&today=2026-10-31&zone="+zone, h.ana, "", 200)
		return []any{at(answer, "periods", 4, "items"), at(answer, "periods", 5, "items"), len(answer["products"].([]any))}
	}
	if got := fmt.Sprint(items("Europe/Bucharest")); got != "[0 1 1]" {
		t.Errorf("in Bucharest, where it was October by then: %v", got)
	}
	if got := fmt.Sprint(items("UTC")); got != "[1 1 1]" {
		t.Errorf("in UTC: %v", got)
	}
	h.exec(`update public.pantry_event set occurred_at = '2026-11-01 02:30Z' where reason = 'thrown_away'`)
	if got := fmt.Sprint(items("America/New_York")); got != "[0 2 1]" {
		t.Errorf("in New York, where it is still October: %v", got)
	}
}

// What food without a receipt is worth.
func TestWasteEstimates(t *testing.T) {
	t.Parallel()
	h := newPrices(t)
	value := func(food, what string) any {
		h.t.Helper()
		h.tosses(h.ana, h.has(h.ana, food), what, "2026-10-28 12:00Z")
		answer := h.want("GET", "/v1/waste?period=week"+wasteOn, h.ana, "", 200)
		h.exec(`delete from public.pantry_event where reason = 'thrown_away'`)
		if at(answer, "periods", 5, "unpriced").(float64) == 1 {
			return nil
		}
		return at(answer, "periods", 5, "value")
	}
	h.others(lidl, cream, "2026-10-26", 40, "kg", "pack_amount, pack_unit", "400, 'g'")
	h.is("a pot", value(`"product_id": "`+cream+`", "name": "x", "quantity": 1, "unit": "pc"`, ""), `1600`)
	h.is("some", value(`"product_id": "`+cream+`", "name": "x"`, ""), `1600`)
	h.is("in another kind of unit", value(`"product_id": "`+cream+`", "name": "x", "quantity": 1, "unit": "l"`, ""), `null`)

	// Salt that was low: half a pack.
	h.others(lidl, salt, "2026-10-26", 4, "kg", "pack_amount, pack_unit", "1000, 'g'")
	h.tosses(h.ana, anasSalt, "", "2026-10-28 12:00Z")
	h.is("half", at(h.want("GET", "/v1/waste?period=week"+wasteOn, h.ana, "", 200), "periods", 5, "value"), `200`)
	h.exec(`delete from public.pantry_event where reason = 'thrown_away'`)

	// Plain cream has no price, so the one with a number counts; milk by the piece as the household weighs bananas.
	h.is("a kind of it", value(`"name": "Smântână", "quantity": 100, "unit": "g"`, ""), `400`)
	h.others(lidl, bananas, "2026-10-26", 10, "kg")
	h.is("pieces of unknown weight", value(`"product_id": "`+bananas+`", "name": "x", "quantity": 2, "unit": "pc"`, ""), `null`)
	h.exec(`insert into public.food_estimate (household_id, food, piece_grams) values ('` + anasHome + `', 'banane', 150)`)
	h.is("weighed", value(`"product_id": "`+bananas+`", "name": "x", "quantity": 2, "unit": "pc"`, ""), `300`)

	// Bought in Germany: euros never add to lei.
	h.buys(h.ana, "Lidl", "2026-10-27", 100, `{"product_id": "`+cream+`", "pack": {"amount": 400, "unit": "g"}, "paid": 100}`)
	h.want("PUT", "/v1/receipts/"+h.sqlID(), h.ana, `{"date": "2026-10-28", "currency": "EUR", "total": 200, "save_anyway": true, "shop": {"chain": "Rewe", "country": "DE"},
		"lines": [{"name": "Brezel", "quantity": 2, "paid": 200, "pantry": true}]}`, 200)
	brezel := strings.Trim(h.sql(`select i.id from public.pantry_item i join public.product p on p.id = i.product_id where p.canonical_name = 'Brezel'`), `"`)
	h.tosses(h.ana, brezel, "", "2026-10-28 12:00Z")
	h.is("euros", at(h.want("GET", "/v1/waste?period=week"+wasteOn, h.ana, "", 200), "periods", 5), `{"from": "2026-10-26", "to": "2026-11-01", "items": 1, "value": 0, "estimated": false, "unpriced": 1}`)
}
