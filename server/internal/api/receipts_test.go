package api

import (
	"bytes"
	"encoding/base64"
	"image"
	"image/jpeg"
	"maps"
	"strings"
	"sync"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
)

const (
	anasHome    = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
	bogdansHome = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
)

var receiptPhoto = func() string {
	var out bytes.Buffer
	if err := jpeg.Encode(&out, image.NewGray(image.Rect(0, 0, 40, 90)), nil); err != nil {
		panic(err)
	}
	return base64.StdEncoding.EncodeToString(out.Bytes())
}()

// printed is a line as the AI gives it.
func printed(text, name string, paid float64, extra map[string]any) map[string]any {
	line := map[string]any{
		"kind": "item", "raw_text": text, "name": name, "quantity": 1, "unit": "pc", "unit_price": nil, "regular_price": paid, "paid_price": paid,
		"discount": nil, "discount_label": nil, "loyalty_card_needed": false, "pack_size": nil, "is_food": true,
		"product_id": nil, "new_product_name": name, "uncertain": false,
	}
	maps.Copy(line, extra)
	return line
}

func packed(n float64) map[string]any { return map[string]any{"amount": n, "unit": "g"} }

func paper(total float64, lines ...map[string]any) aitest.Reply {
	return answers(map[string]any{
		"is_receipt": true, "shop": map[string]any{"chain": "Lidl", "branch": "Calea Moșilor", "country": "RO"},
		"date": "2026-10-27", "time": "18:42", "currency": "RON", "total": total, "lines": lines,
	})
}

// scan reads a receipt as someone, and gives the reading and its request's id.
func (c *cooks) scan(token string) (read map[string]any, id string) {
	c.t.Helper()
	id = c.id()
	return c.want("POST", "/v1/ai/receipts", token, c.body(`"request_id": "`+id+`", "photos": ["`+receiptPhoto+`"]`), 200), id
}

// confirm is what a phone sends when the person changes nothing.
func confirm(read map[string]any, id string) map[string]any {
	body := map[string]any{"request_id": id}
	for _, key := range []string{"shop", "date", "time", "currency", "total"} {
		body[key] = read[key]
	}
	lines := []any{}
	for _, l := range read["lines"].([]any) {
		l := maps.Clone(l.(map[string]any))
		if p, ok := l["product"].(map[string]any); ok {
			l["product_id"] = p["id"]
		}
		lines = append(lines, l)
	}
	body["lines"] = lines
	return body
}

func (h *homes) anasPantry() string {
	h.t.Helper()
	return h.sql(`select string_agg(p.canonical_name || ' ' || coalesce(trim_scale(i.quantity) || i.unit, i.level), ', ' order by p.canonical_name, i.quantity)
		from public.pantry_item i join public.product p on p.id = i.product_id where i.household_id = '` + anasHome + `'`)
}

func (h *homes) pool() string {
	h.t.Helper()
	return h.sql(`select string_agg(s.chain || ' ' || p.canonical_name || ' ' || o.unit_price || '/' || o.price_unit || ' ' || o.observed_on, ', '
			order by p.canonical_name, o.unit_price)
		from public.price_observation o join public.product p on p.id = o.product_id join public.shop s on s.id = o.shop_id`)
}

func TestReceiptFromPhotoToPantry(t *testing.T) {
	t.Parallel()
	c := newCooks(t, paper(31.03,
		printed("USTUROI 250G 2 x 4,99 9,98 B", "Usturoi", 9.98, map[string]any{"quantity": 2, "unit_price": 4.99, "pack_size": packed(250)}),
		printed("SMANTANA 20% 400G 8,29 A", "Smântână", 5.29, map[string]any{"regular_price": 8.29, "discount": 3, "discount_label": "Lidl Plus", "loyalty_card_needed": true, "pack_size": packed(400)}),
		printed("LAPTE 7,49 A", "Lapte", 7.49, map[string]any{"product_id": milk, "new_product_name": nil}),
		printed("BANANE 0,456 kg x 6,99 3,19 A", "Banane", 3.19, map[string]any{"quantity": 0.456, "unit": "kg"}),
		printed("PUNGA 0,79 A", "Pungă", 0.79, map[string]any{"is_food": false}),
		printed("GARANTIE SGR 0,50", "Garanție", 0.50, map[string]any{"kind": "deposit"}),
		printed("RETUR SGR -0,50", "Retur", 0.50, map[string]any{"kind": "return"}),
	))
	read, id := c.scan(c.ana)
	c.is("shop", read["shop"], `{"chain": "Lidl", "branch": "Calea Moșilor", "country": "RO"}`)
	c.is("total", read["total"], `3103`)
	c.is("lines that don't add up", read["difference"], `429`)
	c.is("saved", read["saved"], `300`)
	c.is("new", read["already_saved"], `null`)
	c.is("cream", at(read, "lines", 1), `{"kind": "item", "raw_text": "SMANTANA 20% 400G 8,29 A", "name": "Smântână", "quantity": 1, "unit": "pc",
		"pack": {"amount": 400, "unit": "g"}, "packs": [], "paid": 529, "discount": 300, "discount_label": "Lidl Plus", "loyalty_card": true,
		"is_food": true, "uncertain": false, "product": null, "hidden_allergens": [], "on_list": false}`)
	c.is("milk", at(read, "lines", 2, "product"), `{"id": "`+milk+`", "name": "Lapte"}`)
	c.is("of an unknown size", at(read, "lines", 2, "pack"), `null`)
	c.has("the prompt", c.askedParts(), milk, "Lapte")

	c.is("nothing is saved before somebody checks it", c.sql(`select count(*) from public.receipt`), `"1"`)
	c.want("GET", "/v1/receipts/"+anasReceipt, c.ana, "", 200)

	receipt := "/v1/receipts/" + c.id()
	body := confirm(read, id)
	saved := c.want("PUT", receipt, c.ana, c.json(body), 200)
	c.is("the pantry", c.anasPantry(), `"Banane 0.456kg, Lapte 1pc, Lapte 2l, Sare low, Smântână 400g, Usturoi 500g"`)
	c.is("total", saved["total"], `3103`)
	c.is("difference", saved["difference"], `429`)
	c.is("chain", saved["chain"], `"Lidl"`)
	c.is("garlic", []any{at(saved, "lines", 0, "unit_price"), at(saved, "lines", 0, "price_unit"), at(saved, "lines", 0, "pantry")}, `[1996, "kg", "added"]`)
	c.is("milk has no price per litre", []any{at(saved, "lines", 2, "unit_price"), at(saved, "lines", 2, "price_unit"), at(saved, "lines", 2, "pack")}, `[null, null, null]`)
	c.is("the bag", []any{at(saved, "lines", 4, "pantry"), at(saved, "lines", 4, "price_unit")}, `[null, null]`)
	c.is("the return", []any{at(saved, "lines", 6, "kind"), at(saved, "lines", 6, "paid"), at(saved, "lines", 6, "product_id")}, `["return", 50, null]`)
	c.is("shared prices, by the week", c.pool(), `"Lidl Banane 6.9956/kg 2026-10-26, Lidl Smântână 13.2250/kg 2026-10-26, Lidl Usturoi 19.9600/kg 2026-10-26"`)
	c.is("bought that evening", c.sql(`select distinct stocked_at at time zone 'Europe/Bucharest' from public.pantry_item where updated_at > now() - interval '1 minute' and stocked_at < '2026-12-01'`), `"2026-10-27 18:42:00"`)

	// A double tap, a lost answer: the same id changes nothing.
	all, pool := c.everything(), c.pool()
	c.is("again", c.want("PUT", receipt, c.ana, c.json(body), 200), c.json(saved))
	if c.everything() != all || c.pool() != pool {
		t.Error("saving again changed something")
	}
	c.is("open", c.want("GET", receipt, c.ioana, "", 200), c.json(saved))
	c.refused("GET", receipt, c.bogdan, "", 404, "gone")
	list := c.want("GET", "/v1/receipts", c.ioana, "", 200)
	c.is("list", []any{at(list, "more"), at(list, "receipts", 0, "id"), at(list, "receipts", 0, "items"), at(list, "receipts", 0, "saved"), at(list, "receipts", 0, "time")},
		`[false, "`+strings.TrimPrefix(receipt, "/v1/receipts/")+`", 5, 300, "18:42"]`)
	c.is("others see none", c.want("GET", "/v1/receipts", c.bogdan, "", 200), `{"receipts": [], "more": false}`)

	// Deleting it, with what it brought.
	c.want("DELETE", receipt+"?pantry=undo", c.bogdan, "", 204)
	c.want("GET", receipt, c.ana, "", 200)
	c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
	c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
	c.is("the pantry as it was", c.anasPantry(), `"Lapte 2l, Sare low"`)
	c.refused("PUT", receipt, c.ana, c.json(body), 404, "gone")
	c.is("the prices stay", c.pool(), c.json(strings.Trim(pool, `"`)))
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("and the same paper again adds none", c.pool(), c.json(strings.Trim(pool, `"`)))
}

// askedParts is asked for a request with photos: the text part.
func (c *cooks) askedParts() string {
	c.t.Helper()
	all := c.fake.Requests()
	text, _ := at(all[len(all)-1].Body, "messages", 1, "content", 0, "text").(string)
	return text
}

// Two people save the same paper.
func TestSamePaperTwice(t *testing.T) {
	t.Parallel()
	line := printed("USTUROI 250G 4,99 B", "Usturoi", 4.99, map[string]any{"pack_size": packed(250)})
	c := newCooks(t, paper(4.99, line), paper(4.99, line), paper(4.99, line))
	read, id := c.scan(c.ana)
	first, second := c.id(), c.id()
	c.want("PUT", "/v1/receipts/"+first, c.ana, c.json(confirm(read, id)), 200)

	read, id = c.scan(c.ioana)
	c.is("the reading says so", at(read, "already_saved", "id"), `"`+first+`"`)
	c.is("by whom", at(read, "already_saved", "created_by"), `"`+c.anaID+`"`)
	c.is("known without the AI", at(read, "lines", 0, "product", "name"), `"Usturoi"`)
	body := confirm(read, id)
	answer := c.want("PUT", "/v1/receipts/"+second, c.ioana, c.json(body), 409)
	c.is("code", []any{at(answer, "error", "code"), at(answer, "error", "id")}, `["receipt_exists", "`+first+`"]`)
	c.is("once", c.anasPantry(), `"Lapte 2l, Sare low, Usturoi 250g"`)
	body["save_anyway"] = true
	c.want("PUT", "/v1/receipts/"+second, c.ioana, c.json(body), 200)
	c.is("two of them, if somebody insists", c.anasPantry(), `"Lapte 2l, Sare low, Usturoi 250g, Usturoi 250g"`)
	c.is("one price all the same", c.pool(), `"Lidl Usturoi 19.9600/kg 2026-10-26"`)

	read, _ = c.scan(c.bogdan)
	c.is("another household isn't told", read["already_saved"], `null`)
}

// All at the same moment: one receipt, one of everything.
func TestSavingAtTheSameTime(t *testing.T) {
	t.Parallel()
	line := printed("USTUROI 250G 4,99 B", "Usturoi", 4.99, map[string]any{"pack_size": packed(250)})
	c := newCooks(t, paper(4.99, line), paper(4.99, line))
	read, id := c.scan(c.ana)
	anas := c.json(confirm(read, id))
	read, id = c.scan(c.ioana)
	ioanas := c.json(confirm(read, id))
	same, other := c.id(), c.id()
	statuses := map[int]int{}
	var mu sync.Mutex
	var all sync.WaitGroup
	for i := range 8 {
		receipt, who, body := same, c.ana, anas
		if i%2 == 1 {
			receipt, who, body = other, c.ioana, ioanas
		}
		all.Go(func() {
			status, _, _ := c.do("PUT", "/v1/receipts/"+receipt, who, body)
			mu.Lock()
			defer mu.Unlock()
			statuses[status]++
		})
	}
	all.Wait()
	if statuses[200] != 4 || statuses[409] != 4 {
		t.Errorf("got %v, want one id saved and the other refused", statuses)
	}
	c.is("receipts", c.sql(`select count(*) from public.receipt`), `"2"`)
	c.is("pantry", c.anasPantry(), `"Lapte 2l, Sare low, Usturoi 250g"`)
	c.is("pool", c.pool(), `"Lidl Usturoi 19.9600/kg 2026-10-26"`)
}

// Corrected names help everyone, and a name somebody types stays at home.
func TestNamesAreLearned(t *testing.T) {
	t.Parallel()
	line := printed("SMANT PILOS 200G 3,49 A", "Smântână Pilos", 3.49, map[string]any{"uncertain": true})
	c := newCooks(t, paper(3.49, line), paper(3.49, line), paper(3.49, line), paper(3.49, line))
	read, id := c.scan(c.ana)
	c.is("not known", at(read, "lines", 0, "product"), `null`)
	body := confirm(read, id)
	at(body, "lines", 0).(map[string]any)["pack"] = packed(200)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)

	read, id = c.scan(c.bogdan)
	c.is("known to Bogdan", at(read, "lines", 0, "product", "name"), `"Smântână Pilos"`)
	c.is("with its size", at(read, "lines", 0, "pack"), `{"amount": 200, "unit": "g"}`)
	c.is("to choose from", at(read, "lines", 0, "packs"), `[{"amount": 200, "unit": "g"}]`)
	// He has his own name for it.
	body = confirm(read, id)
	l := at(body, "lines", 0).(map[string]any)
	delete(l, "product_id")
	l["name"] = "Smântâna lui Bogdan"
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(body), 200)
	c.is("his", c.sql(`select household_id from public.product where canonical_name = 'Smântâna lui Bogdan'`), `"`+bogdansHome+`"`)
	read, _ = c.scan(c.bogdan)
	c.is("what he said comes first for him", at(read, "lines", 0, "product", "name"), `"Smântâna lui Bogdan"`)
	read, _ = c.scan(c.ana)
	c.is("and changes nothing for Ana", at(read, "lines", 0, "product", "name"), `"Smântână Pilos"`)
	c.is("nor what is shared", c.sql(`select string_agg(p.canonical_name, ',') from public.product_alias a join public.product p on p.id = a.product_id`), `"Smântână Pilos"`)
	c.is("found by search", c.want("GET", "/v1/products?q=smantana+pil", c.ana, "", 200)["products"], `[{"id": `+c.json(strings.Trim(c.sql(`select id from public.product where canonical_name = 'Smântână Pilos'`), `"`))+`, "name": "Smântână Pilos"}]`)
	c.is("not his", c.want("GET", "/v1/products?q=bogdan", c.ana, "", 200)["products"], `[]`)
}

// Nothing that wasn't read from a photo reaches the others.
func TestTypedReceiptStaysAtHome(t *testing.T) {
	t.Parallel()
	c := newCooks(t, paper(4.99, printed("USTUROI 250G 4,99 B", "Usturoi", 4.99, map[string]any{"pack_size": packed(250)})))
	typed := `"date": "2026-10-27", "currency": "RON", "total": 499, "shop": {"chain": "La Ion"},
		"lines": [{"raw_text": "MIERE ION 500G", "name": "Miere de la Ion", "paid": 499, "pack": {"amount": 500, "unit": "g"}},
			{"raw_text": "SARE GROSU ION", "product_id": "` + salt + `", "paid": 100, "pack": {"amount": 1, "unit": "kg"}}]`
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{`+typed+`}`, 200)
	// Also not with somebody else's reading, or one that had other lines.
	_, his := c.scan(c.bogdan)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"save_anyway": true, "request_id": "`+his+`", `+typed+`}`, 200)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, `{"request_id": "`+his+`", `+typed+`}`, 200)
	// Nor at a shop everyone knows.
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"save_anyway": true, `+strings.Replace(typed, "La Ion", "Kaufland", 1)+`}`, 200)
	c.is("prices", c.pool(), `"null"`)
	c.is("texts", c.sql(`select count(*) from public.product_alias`), `"0"`)
	c.is("shops", c.sql(`select count(*) from public.shop where household_id is null`), `"1"`)       // Kaufland, from before
	c.is("products", c.sql(`select count(*) from public.product where household_id is null`), `"2"`) // milk and salt
	c.is("each has their own", c.sql(`select count(distinct household_id) from public.shop`), `"2"`)

	c.exec(`update public.household set is_demo = true where id = '` + bogdansHome + `'`)
	read := c.want("POST", "/v1/ai/receipts", c.bogdan, c.body(`"request_id": "`+his+`", "photos": ["`+receiptPhoto+`"]`), 200)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, his)), 200)
	c.is("a demo household shares nothing", c.pool(), `"null"`)
	c.is("not even a product", c.sql(`select household_id from public.product where canonical_name = 'Usturoi'`), `"`+bogdansHome+`"`)
}

// Allergies are strict: a name learned for everyone never hides what the receipt says.
func TestReceiptAllergens(t *testing.T) {
	t.Parallel()
	line := printed("PB ARAH 350G 14,99 A", "Unt de arahide", 14.99, map[string]any{"pack_size": packed(350), "is_food": true})
	c := newCooks(t, paper(14.99, line), paper(14.99, line), paper(14.99, line), answers(pie))
	c.exec(`insert into public.product (id, canonical_name, allergens) values ('00000000-0000-0000-0000-0000000000d7', 'Cremă de masă', '{}')`)
	read, id := c.scan(c.ana)
	body := confirm(read, id)
	l := at(body, "lines", 0).(map[string]any)
	delete(l, "name")
	l["raw_text"], l["product_id"] = "PB ARAH 350G 14,99 A", "00000000-0000-0000-0000-0000000000d7"
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("the text alone names none", c.sql(`select count(*) from public.product_alias`), `"1"`)

	read, id = c.scan(c.bogdan)
	c.is("the match isn't used, as the product hides peanuts", at(read, "lines", 0, "product"), `null`)
	c.is("so it is a new one", at(read, "lines", 0, "name"), `"Unt de arahide"`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, id)), 200)
	c.is("with its allergen", c.sql(`select array_to_string(allergens, ',') from public.product where canonical_name = 'Unt de arahide'`), `"peanuts"`)

	read, id = c.scan(c.ana)
	c.is("Ana's own match", at(read, "lines", 0, "product", "name"), `"Cremă de masă"`)
	c.is("is shown to check", []any{at(read, "lines", 0, "uncertain"), at(read, "lines", 0, "hidden_allergens")}, `[true, ["peanuts"]]`)
	body = confirm(read, id)
	body["save_anyway"] = true
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("the food keeps it", c.sql(`select string_agg(array_to_string(allergens, ','), ';' order by created_at) from public.pantry_item where product_id = '00000000-0000-0000-0000-0000000000d7'`), `";peanuts"`)
	c.is("and the shared name isn't hers", c.sql(`select string_agg(p.canonical_name, ',') from public.product_alias a join public.product p on p.id = a.product_id`), `"Unt de arahide"`)
	c.ask("recipes", `"request": "ceva bun"`, 200)
	c.has("the prompt for a recipe", c.asked(), "Cremă de masă", "peanuts")
}

// Ticked in the shop, then scanned at home, or the other way round.
func TestReceiptAndList(t *testing.T) {
	t.Parallel()
	line := func(name string) map[string]any {
		return printed(strings.ToUpper(name)+" 200G 9,99 A", name, 9.99, map[string]any{"pack_size": packed(200)})
	}
	c := newCooks(t, paper(19.98, line("Unt"), line("Cafea")))
	c.exec(`insert into public.shopping_list_item (id, household_id, name) values ('aaaaaaaa-0000-0000-0000-0000000000c5', '` + anasHome + `', 'Cafea')`)
	today := strings.Trim(c.sql(`select (now() at time zone 'utc')::date`), `"`)
	tick := func(item string) {
		c.t.Helper()
		answer := c.want("POST", "/v1/list/ticks", c.ana, strings.ReplaceAll(anasTick, anasButter, item), 200)
		c.is("ticked", at(answer, "ticks", 0, "result"), `"saved"`)
	}
	tick(anasButter)
	c.is("ticked", c.anasPantry(), `"Lapte 2l, Sare low, Unt have"`)
	read, id := c.scan(c.ana)
	body := confirm(read, id)
	body["date"], body["time"] = today, nil
	saved := c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("places", []any{at(saved, "lines", 0, "pantry"), at(saved, "lines", 1, "pantry")}, `["from_list", "added"]`)
	c.is("not twice, and now with its amount", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g"`)
	tick("aaaaaaaa-0000-0000-0000-0000000000c5")
	c.is("a tick that comes after the receipt adds nothing", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g"`)

	// Deleting the receipt leaves what was ticked, on either side of it.
	c.want("DELETE", "/v1/receipts/"+at(saved, "id").(string)+"?pantry=undo", c.ana, "", 204)
	c.has("the butter stays", c.anasPantry(), "Unt 200g", "Lapte 2l")
}

// Food tracked by level is refilled, and goes back to how it was.
func TestReceiptRefills(t *testing.T) {
	t.Parallel()
	c := newCooks(t, paper(2.50, printed("SARE 1KG 2,50 A", "Sare", 2.50, map[string]any{"product_id": salt, "new_product_name": nil, "pack_size": map[string]any{"amount": 1, "unit": "kg"}})))
	c.exec(`update public.pantry_item set stocked_at = '2026-09-01' where id = '` + anasSalt + `'`)
	read, id := c.scan(c.ana)
	receipt := "/v1/receipts/" + c.id()
	c.want("PUT", receipt, c.ana, c.json(confirm(read, id)), 200)
	c.is("full again", c.anasPantry(), `"Lapte 2l, Sare have"`)
	c.is("since then", c.sql(`select stocked_at::date from public.pantry_item where id = '`+anasSalt+`'`), `"2026-10-27"`)
	c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
	c.is("as it was", c.sql(`select level || stocked_at::date from public.pantry_item where id = '`+anasSalt+`'`), `"low2026-09-01"`)
}

// Personal data goes, whoever sent it.
func TestReceiptPersonalData(t *testing.T) {
	t.Parallel()
	c := newCooks(t, paper(4.99,
		printed("USTUROI 250G 4,99 B", "Usturoi", 4.99, nil),
		printed("CARD VISA **** **** **** 1234", "Card", 4.99, nil),
		printed("Casier: Maria Pop", "Casier", 1, nil)))
	read, _ := c.scan(c.ana)
	if raw := c.json(read) + c.sql(`select string_agg(answer::text, ' ') from public.ai_request`); strings.Contains(raw, "1234") || strings.Contains(raw, "Maria") {
		t.Errorf("personal data: %s", raw)
	}
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"date": "2026-10-27", "currency": "RON", "total": 499,
		"shop": {"chain": "Lidl", "branch": "Moșilor, tel. 0721 234 567"},
		"lines": [{"raw_text": "PLATA CARD VISA **** 1234", "name": "Pâine 4111 1111 1111 1111", "paid": 499, "discount": 10, "discount_label": "Card 2700012345678"}]}`, 200)
	if kept := c.everything(); strings.Contains(kept, "1234") || strings.Contains(kept, "1111 1111 1111") || strings.Contains(kept, "0721") {
		t.Errorf("personal data was kept: %s", kept)
	}
	if strings.Contains(c.log.String(), "USTUROI") {
		t.Error("a receipt is in the log")
	}
}

func TestReceiptRequests(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	good := map[string]any{"date": "2026-10-27", "currency": "RON", "total": 499, "shop": map[string]any{"chain": "Lidl"},
		"lines": []any{map[string]any{"name": "Pâine", "paid": 499}}}
	with := func(change map[string]any) string {
		body := maps.Clone(good)
		maps.Copy(body, change)
		return c.json(body)
	}
	line := func(change map[string]any) string {
		l := map[string]any{"name": "Pâine", "paid": 499}
		maps.Copy(l, change)
		return with(map[string]any{"lines": []any{l}})
	}
	before := c.everything()
	for name, body := range map[string]string{
		"no date":          with(map[string]any{"date": nil}),
		"no total":         with(map[string]any{"total": nil}),
		"a fraction":       with(map[string]any{"total": 4.99}),
		"negative":         with(map[string]any{"total": -1}),
		"too much":         with(map[string]any{"total": 100_000_001}),
		"the future":       with(map[string]any{"date": "2199-01-01"}),
		"no currency":      with(map[string]any{"currency": "lei"}),
		"no country":       with(map[string]any{"currency": "EUR"}),
		"kind":             line(map[string]any{"kind": "gift"}),
		"unit":             line(map[string]any{"unit": "lb"}),
		"no quantity":      line(map[string]any{"quantity": 0}),
		"tiny quantity":    line(map[string]any{"quantity": 0.0001}),
		"no pack":          line(map[string]any{"pack": map[string]any{"amount": 0, "unit": "g"}}),
		"no price":         line(map[string]any{"paid": nil}),
		"negative line":    line(map[string]any{"paid": -5}),
		"nothing to call":  line(map[string]any{"name": " "}),
		"too many lines":   with(map[string]any{"lines": make([]map[string]any, 201)}),
		"not even a thing": `[]`,
	} {
		t.Run(name, func(t *testing.T) { c.refused("PUT", "/v1/receipts/"+c.id(), c.ana, body, 400, "invalid_request") })
	}
	c.refused("PUT", "/v1/receipts/"+c.id(), c.ana, line(map[string]any{"product_id": nowhere}), 404, "gone")
	if c.everything() != before {
		t.Error("a refused receipt left something")
	}
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, with(map[string]any{"currency": "EUR", "shop": map[string]any{"chain": "Lidl", "country": "DE"}}), 200)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, with(nil), 200) // the same number in another currency is another receipt
	c.refused("GET", "/v1/receipts?limit=0", c.ana, "", 400, "invalid_request")
	c.refused("GET", "/v1/receipts?before=x", c.ana, "", 400, "invalid_request")
	c.refused("GET", "/v1/receipts?before="+nowhere, c.ana, "", 404, "gone")
	first := c.want("GET", "/v1/receipts?limit=1", c.ana, "", 200)
	c.is("more", first["more"], `true`)
	next := c.want("GET", "/v1/receipts?limit=1&before="+at(first, "receipts", 0, "id").(string), c.ana, "", 200)
	c.is("the rest", []any{next["more"], at(next, "receipts", 1)}, `[true, null]`)
	if at(first, "receipts", 0, "id") == at(next, "receipts", 0, "id") {
		t.Error("the same receipt twice")
	}

	for name, photos := range map[string]string{
		"none": `[]`, "five": `["` + strings.Repeat(receiptPhoto+`","`, 4) + receiptPhoto + `"]`, "not base64": `["?"]`, "not a JPEG": `["aGVsbG8gd29ybGQ="]`,
	} {
		t.Run(name, func(t *testing.T) {
			c.refused("POST", "/v1/ai/receipts", c.ana, c.body(`"photos": `+photos), 400, "invalid_request")
		})
	}
	c.refused("POST", "/v1/ai/receipts", c.ana, c.body(`"photos": ["`+strings.Repeat("A", 6<<20)+`"]`), 413, "too_large")
	if len(c.fake.Requests()) != 0 {
		t.Error("the AI was asked about a bad photo")
	}
}

func TestNotAReceipt(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(map[string]any{"is_receipt": false, "shop": map[string]any{"chain": nil, "branch": nil, "country": nil},
		"date": nil, "time": nil, "currency": nil, "total": nil, "lines": []any{}}))
	read, _ := c.scan(c.ana)
	c.is("reading", read, `{"is_receipt": false, "shop": {"chain": null, "branch": null, "country": null}, "date": null, "time": null, "currency": null,
		"total": null, "difference": null, "saved": 0, "already_saved": null, "lines": []}`)
}

func TestAliasKey(t *testing.T) {
	for raw, want := range map[string]string{
		"GARL 250G 4,99 B":                       "garl 250g",
		"SMANTANA 20% 400G 2 x 8,29 16,58 A":     "smantana 20 400g",
		"Smântână 20% 400g 8.29":                 "smantana 20 400g",
		"2 BUC X 5,49 LAPTE ZUZU 1,5% 1L 10,98A": "lapte zuzu 1 5 1l",
		"LAPTE ZUZU 1,5% 1L":                     "lapte zuzu 1 5 1l",
		"LAPTE ZUZU 3,5% 1L 7,49 A":              "lapte zuzu 3 5 1l",
		"BANANE 0,456 kg x 6,99 lei/kg 3,19 A":   "banane",
		"BANANE 1,204 KG 8,42":                   "banane",
		"BERE 6X330ML 24,99 C":                   "bere 6x330ml",
		"APA PLATA 1,50L 3,49 B":                 "apa plata 1 50l",
		"APA PLATA 1,50 L 3,49 B":                "apa plata 1 50 l",
		"OUA M 10BUC 12,49 LEI":                  "oua m 10buc",
		"3 x IAURT 125G 1,99 5,97 B":             "iaurt 125g",
		"VITAMINA A 9,99 A":                      "vitamina a",
		"4,99":                                   "",
	} {
		if got := aliasKey(raw); got != want {
			t.Errorf("%q: got %q, want %q", raw, got, want)
		}
	}
}

// A photo goes to the AI without where and when it was taken.
func TestPlainJPEG(t *testing.T) {
	raw, _ := base64.StdEncoding.DecodeString(receiptPhoto)
	segment := func(marker byte, text string) []byte {
		return append([]byte{0xFF, marker, 0, byte(len(text) + 2)}, text...)
	}
	tagged := bytes.Join([][]byte{raw[:2], segment(0xE1, "Exif: Calea Mosilor 1"), segment(0xFE, "by Ana"), raw[2:], []byte("a film after the picture")}, nil)
	got, err := plainJPEG(tagged)
	if err != nil {
		t.Fatal(err)
	}
	for _, text := range []string{"Exif", "Ana", "film"} {
		if bytes.Contains(got, []byte(text)) {
			t.Errorf("%q is still there", text)
		}
	}
	if _, err := jpeg.Decode(bytes.NewReader(got)); err != nil {
		t.Errorf("it doesn't open any more: %v", err)
	}
	for i := range raw {
		if _, err := plainJPEG(raw[:i]); err == nil {
			t.Fatalf("the first %d of %d bytes pass for a whole picture", i, len(raw))
		}
	}
	var big bytes.Buffer
	_ = jpeg.Encode(&big, image.NewGray(image.Rect(0, 0, 8, 2049)), nil)
	if _, err := plainJPEG(big.Bytes()); problemFor(err).Code != "too_large" {
		t.Errorf("a photo of 2049 px: %v", err)
	}
}
