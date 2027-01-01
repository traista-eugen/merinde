package api

import (
	"bytes"
	"encoding/base64"
	"image"
	"image/jpeg"
	"io"
	"maps"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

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

func uuidOf(text string) (id pgtype.UUID) {
	if err := id.Scan(text); err != nil {
		panic(err)
	}
	return id
}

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
		"pack": {"amount": 400, "unit": "g"}, "packs": [], "shared_packs": [{"amount": 400, "unit": "g"}], "paid": 529, "discount": 300, "discount_label": "Lidl Plus", "loyalty_card": true,
		"is_food": true, "uncertain": false, "product": null, "allergens": ["milk"], "hidden_allergens": [], "ticked_id": null}`)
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
	line := printed("SMANT PILOS 200G 3,49 A", "Smântână Pilos", 3.49, map[string]any{"uncertain": true, "pack_size": packed(200)})
	unsized := printed("SMANT PILOS 200G 3,49 A", "Smântână Pilos", 3.49, map[string]any{"uncertain": true})
	c := newCooks(t, paper(3.49, line), paper(3.49, unsized), paper(3.49, line), paper(3.49, line))
	read, id := c.scan(c.ana)
	c.is("not known", at(read, "lines", 0, "product"), `null`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(confirm(read, id)), 200)

	read, id = c.scan(c.bogdan)
	c.is("known to Bogdan", at(read, "lines", 0, "product", "name"), `"Smântână Pilos"`)
	c.is("with its size", at(read, "lines", 0, "pack"), `{"amount": 200, "unit": "g"}`)
	c.is("to choose from", at(read, "lines", 0, "packs"), `[{"amount": 200, "unit": "g"}]`)
	c.is("not sure, as the AI isn't", at(read, "lines", 0, "uncertain"), `true`)
	// He has his own name for it.
	body := confirm(read, id)
	l := at(body, "lines", 0).(map[string]any)
	delete(l, "product_id")
	l["name"] = "Smântâna lui Bogdan"
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(body), 200)
	c.is("his", c.sql(`select household_id from public.product where canonical_name = 'Smântâna lui Bogdan'`), `"`+bogdansHome+`"`)
	read, _ = c.scan(c.bogdan)
	c.is("what he said comes first for him", at(read, "lines", 0, "product", "name"), `"Smântâna lui Bogdan"`)
	c.is("and he isn't asked again", at(read, "lines", 0, "uncertain"), `false`)
	read, _ = c.scan(c.ana)
	c.is("and changes nothing for Ana", at(read, "lines", 0, "product", "name"), `"Smântână Pilos"`)
	c.is("nor what is shared", c.sql(`select string_agg(p.canonical_name, ',') from public.product_alias a join public.product p on p.id = a.product_id`), `"Smântână Pilos"`)
	c.is("found by search", c.want("GET", "/v1/products?q=smantana+pil", c.ana, "", 200)["products"], `[{"id": `+c.json(strings.Trim(c.sql(`select id from public.product where canonical_name = 'Smântână Pilos'`), `"`))+`, "name": "Smântână Pilos",
		"allergens": ["milk"], "packs": [{"amount": 200, "unit": "g"}], "ticked_id": null}]`)
	c.is("not his", c.want("GET", "/v1/products?q=bogdan", c.ana, "", 200)["products"], `[]`)
}

// A new product for everyone has the allergens that were read. Nobody could take away what a phone adds.
func TestAllergensOfANewProduct(t *testing.T) {
	t.Parallel()
	yoghurt := printed("IAURT 400G 5,29 B", "Iaurt", 5.29, nil)
	c := newCooks(t, paper(5.29, yoghurt), paper(5.29, yoghurt))
	products := `select string_agg(coalesce(household_id::text, 'all') || ' ' || array_to_string(allergens, ','), ';' order by household_id nulls last)
		from public.product where canonical_name = 'Iaurt'`
	read, id := c.scan(c.ana)
	body := confirm(read, id)
	at(body, "lines", 0).(map[string]any)["allergens"] = []string{"milk", "peanuts"}
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("one more stays at home", c.sql(products), `"`+anasHome+` peanuts,milk"`)
	c.is("where the food has them all", c.allergensOf("Iaurt"), `"milk,peanuts"`)
	c.is("and is no vote", c.sql(`select count(*) from public.product_alias`), `"0"`)
	read, id = c.scan(c.bogdan)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, id)), 200)
	c.is("as read it is everyone's", c.sql(products), `"`+anasHome+` peanuts,milk;all milk"`)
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
	read, his := c.scan(c.bogdan)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(confirm(read, his)), 200) // even with the lines that he read
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"save_anyway": true, "request_id": "`+his+`", `+typed+`}`, 200)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, `{"request_id": "`+his+`", `+typed+`}`, 200)
	// Nor at a shop everyone knows.
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"save_anyway": true, `+strings.Replace(typed, "La Ion", "Kaufland", 1)+`}`, 200)
	c.is("prices", c.pool(), `"null"`)
	c.is("texts", c.sql(`select count(*) from public.product_alias`), `"0"`)
	c.is("a known chain is everyone's, others aren't", c.sql(`select string_agg(chain, ',' order by chain) from public.shop where household_id is null`), `"Kaufland,Lidl"`)
	c.is("products", c.sql(`select count(*) from public.product where household_id is null`), `"2"`) // milk and salt
	c.is("each has their own", c.sql(`select count(distinct household_id) from public.shop`), `"2"`)

	c.exec(`update public.household set is_demo = true where id = '` + bogdansHome + `'`)
	c.exec(`update public.ai_request set receipt_id = null`) // as if he had not used his reading yet
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, his)), 200)
	c.is("a demo household shares nothing", c.pool(), `"null"`)
	c.is("not even a product", c.sql(`select string_agg(household_id::text, ',' order by household_id) from public.product where canonical_name = 'Usturoi'`), `"`+anasHome+`,`+bogdansHome+`"`)
}

const table = "00000000-0000-0000-0000-0000000000d7" // a product whose name says nothing

// allergensOf are those on a food in Ana's pantry, by its product's name.
func (h *homes) allergensOf(name string) string {
	h.t.Helper()
	return h.sql(`select string_agg(array_to_string(i.allergens, ','), ';' order by i.created_at) from public.pantry_item i
		join public.product p on p.id = i.product_id where p.canonical_name = '` + name + `' and i.household_id = '` + anasHome + `'`)
}

// Allergies are strict: what the receipt says goes with the food, whatever product somebody chooses, and a name learned
// for everyone never hides it.
func TestReceiptAllergens(t *testing.T) {
	t.Parallel()
	line := printed("PB ARAH 350G 14,99 A", "Unt de arahide", 14.99, map[string]any{"pack_size": packed(350)})
	c := newCooks(t, paper(14.99, line), paper(14.99, line), paper(14.99, line), answers(pie))
	c.exec(`insert into public.product (id, canonical_name, allergens) values ('` + table + `', 'Cremă de masă', '{}')`)
	choose := func(body map[string]any) map[string]any {
		l := at(body, "lines", 0).(map[string]any)
		delete(l, "name")
		l["product_id"] = table
		return body
	}
	// The line had no product, and Ana picks one.
	read, id := c.scan(c.ana)
	c.is("what the receipt says", []any{at(read, "lines", 0, "product"), at(read, "lines", 0, "allergens")}, `[null, ["peanuts"]]`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(choose(confirm(read, id))), 200)
	c.is("the food has it", c.allergensOf("Cremă de masă"), `"peanuts"`)
	c.is("everyone else doesn't get the match", c.sql(`select count(*) from public.product_alias`), `"0"`)
	c.is("nor its price", c.pool(), `"null"`)

	read, id = c.scan(c.bogdan)
	c.is("so it is a new one for Bogdan", []any{at(read, "lines", 0, "product"), at(read, "lines", 0, "name")}, `[null, "Unt de arahide"]`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, id)), 200)
	c.is("with its allergen", c.sql(`select array_to_string(allergens, ',') from public.product where canonical_name = 'Unt de arahide'`), `"peanuts"`)

	// Long after, without the reading: the phone still has what it said.
	read, id = c.scan(c.ana)
	c.is("Ana's own match", at(read, "lines", 0, "product", "name"), `"Cremă de masă"`)
	c.is("is shown to check", []any{at(read, "lines", 0, "uncertain"), at(read, "lines", 0, "hidden_allergens")}, `[true, ["peanuts"]]`)
	for _, field := range []string{"allergens", "hidden_allergens"} {
		c.exec(`delete from public.pantry_item where product_id = '` + table + `'; delete from public.ai_request`)
		body := confirm(read, id)
		body["save_anyway"] = true
		delete(at(body, "lines", 0).(map[string]any), field)
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.is("without "+field, c.allergensOf("Cremă de masă"), `"peanuts"`)
	}
	c.is("the shared name isn't hers", c.sql(`select string_agg(p.canonical_name, ',') from public.product_alias a join public.product p on p.id = a.product_id`), `"Unt de arahide"`)
	c.has("the pantry says it", c.json(c.want("GET", "/v1/pantry", c.ana, "", 200)), `"allergens":["peanuts"]`)
	c.ask("recipes", `"request": "ceva bun"`, 200)
	c.has("the prompt for a recipe", c.asked(), "Cremă de masă", "peanuts")
}

// The reading had the right product, and somebody picks another.
func TestAnotherProductKeepsAllergens(t *testing.T) {
	t.Parallel()
	const butter = "00000000-0000-0000-0000-0000000000d8"
	line := printed("PB FIN 350G 14,99 A", "Unt de arahide", 14.99, map[string]any{"product_id": butter, "new_product_name": nil, "pack_size": packed(350)})
	c := newCooks(t, paper(14.99, line), paper(14.99, line))
	c.exec(`insert into public.product (id, canonical_name, allergens) values ('` + table + `', 'Cremă de masă', '{}'), ('` + butter + `', 'Unt de arahide', '{}')`)
	for i, sent := range []bool{true, false} {
		read, id := c.scan(c.ana)
		c.is("nothing is hidden yet", []any{at(read, "lines", 0, "allergens"), at(read, "lines", 0, "hidden_allergens")}, `[["peanuts"], []]`)
		body := confirm(read, id)
		body["save_anyway"] = true
		l := at(body, "lines", 0).(map[string]any)
		l["product_id"] = table
		if !sent { // an app that forgets them: the reading is still there
			delete(l, "allergens")
			delete(l, "hidden_allergens")
		}
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.is("the food has them", c.allergensOf("Cremă de masă"), []string{`"peanuts"`, `"peanuts;peanuts"`}[i])
		c.exec(`delete from public.receipt_name`)
	}
	c.is("no vote", c.sql(`select count(*) from public.product_alias`), `"0"`)
}

// tickSoon ticks an item of Ana's list, now.
func (c *cooks) tickSoon(item string) {
	c.t.Helper()
	answer := c.want("POST", "/v1/list/ticks", c.ana, strings.ReplaceAll(anasTick, anasButter, item), 200)
	c.is("ticked", at(answer, "ticks", 0, "result"), `"saved"`)
}

// listed puts something on Ana's list, before any receipt.
func (c *cooks) listed(name string, quantity float64, unit string) (id string) {
	c.t.Helper()
	id = c.id()
	if _, err := c.d.Owner.Exec(c.t.Context(), `insert into public.shopping_list_item (id, household_id, name, quantity, unit, created_at)
		values ($1, $2, $3, nullif($4::numeric, 0), nullif($5, '')::public.measure_unit, now() - interval '1 hour')`, id, anasHome, name, quantity, unit); err != nil {
		c.t.Fatal(err)
	}
	return id
}

// today makes a receipt from today, as ticks are.
func (c *cooks) today(body map[string]any) map[string]any {
	c.t.Helper()
	body["date"], body["time"] = c.sql(`select (now() at time zone 'utc')::date`), nil
	return body
}

// Food that is there under another name gets the allergens of the product on the receipt.
func TestTickedAndRefilledFoodKeepAllergens(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.exec(`insert into public.product (id, canonical_name, allergens) values
		('` + table + `', 'Cremă de masă', '{nuts}'), ('00000000-0000-0000-0000-0000000000d8', 'SARE!', '{celery}')`)
	c.tickSoon(c.listed("Tartinabil", 0, ""))
	tick := c.sql(`select id from public.pantry_event where shopping_list_item_id is not null`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(c.today(map[string]any{"currency": "RON", "total": 1500, "lines": []any{
		map[string]any{"raw_text": "CREMA 350G", "product_id": table, "paid": 1000, "ticked_id": tick, "pack": packed(350)},
		map[string]any{"raw_text": "SR 1KG", "product_id": "00000000-0000-0000-0000-0000000000d8", "paid": 500},
	}})), 200)
	c.is("the pantry", c.anasPantry(), `"Lapte 2l, Sare have, Tartinabil 350g"`)
	c.is("ticked", c.allergensOf("Tartinabil"), `"nuts"`)
	c.is("refilled", c.allergensOf("Sare"), `"celery"`)
	c.has("the app sees them", c.json(c.want("GET", "/v1/pantry", c.ana, "", 200)), `"allergens":["nuts"]`, `"allergens":["celery"]`)
}

// Ticked in the shop, then scanned at home, or the other way round.
func TestReceiptAndList(t *testing.T) {
	t.Parallel()
	line := func(name string) map[string]any {
		return printed(strings.ToUpper(name)+" 200G 9,99 A", name, 9.99, map[string]any{"pack_size": packed(200)})
	}
	c := newCooks(t, paper(29.97, line("Unt"), line("Cafea"), line("Zahar")))
	coffee := c.listed("Cafea", 0, "")
	c.tickSoon(anasButter)
	c.is("ticked", c.anasPantry(), `"Lapte 2l, Sare low, Unt have"`)
	read, id := c.scan(c.ana)
	saved := c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(c.today(confirm(read, id))), 200)
	c.is("places", []any{at(saved, "lines", 0, "pantry"), at(saved, "lines", 1, "pantry"), at(saved, "lines", 2, "pantry")}, `["from_list", "added", "added"]`)
	c.is("not twice, and now with its amount", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g, Zahar 200g"`)
	c.tickSoon(coffee)
	c.is("a tick that comes after the receipt adds nothing", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g, Zahar 200g"`)
	c.exec(`insert into public.shopping_list_item (id, household_id, name, created_at) values ('aaaaaaaa-0000-0000-0000-0000000000c6', '` + anasHome + `', 'Unt', now() + interval '1 second')`)
	c.tickSoon("aaaaaaaa-0000-0000-0000-0000000000c6")
	c.is("put on the list after it, it is another one", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g, Unt have, Zahar 200g"`)

	// The same when the receipt brought the first, and nobody ticked it.
	c.exec(`insert into public.shopping_list_item (id, household_id, name, created_at) values ('aaaaaaaa-0000-0000-0000-0000000000c7', '` + anasHome + `', 'Zahar', now() + interval '1 second')`)
	c.tickSoon("aaaaaaaa-0000-0000-0000-0000000000c7")
	c.is("also when the receipt brought the first", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g, Unt have, Zahar 200g, Zahar have"`)

	// Deleting the receipt leaves what was ticked, on either side of it.
	c.want("DELETE", "/v1/receipts/"+at(saved, "id").(string)+"?pantry=undo", c.ana, "", 204)
	c.is("what was ticked stays", c.anasPantry(), `"Cafea 200g, Lapte 2l, Sare low, Unt 200g, Unt have, Zahar have"`)
}

// "It isn't that one": more food than what was ticked, before the receipt or after it.
func TestNotTicked(t *testing.T) {
	t.Parallel()
	for name, x := range map[string]struct {
		amount     float64 // on the list, in g; 0: only the food
		after      bool    // ticked after the receipt
		byProduct  bool    // the line has the product that was ticked, not its name
		notTicked  any
		pantry     string
		from, said string
	}{
		"as before":                  {200, false, false, nil, "Cafea 250g", "from_list", "false"},
		"as before, by its product":  {200, false, true, nil, "Cafea 250g", "from_list", "false"},
		"as before, ticked after":    {200, true, false, nil, "Cafea 250g", "added", "false"},
		"said so, but it is":         {200, false, false, false, "Cafea 250g", "from_list", "false"},
		"isn't, by its name":         {200, false, false, true, "Cafea 200g, Cafea 250g", "added", "true"},
		"isn't, by its product":      {200, false, true, true, "Cafea 200g, Cafea 250g", "added", "true"},
		"isn't, ticked after":        {200, true, false, true, "Cafea 200g, Cafea 250g", "added", "true"},
		"isn't, with no amount":      {0, false, false, true, "Cafea 250g, Cafea have", "added", "true"},
		"isn't, no amount and after": {0, true, false, true, "Cafea 250g, Cafea have", "added", "true"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newCooks(t)
			c.exec(`delete from public.pantry_item`)
			unit := "g"
			if x.amount == 0 {
				unit = ""
			}
			coffee := c.listed("Cafea", x.amount, unit)
			if !x.after {
				c.tickSoon(coffee)
			}
			line := map[string]any{"raw_text": "CAFEA 250G", "name": "Cafea", "pack": packed(250), "paid": 1500}
			if x.byProduct {
				delete(line, "name")
				line["product_id"] = strings.Trim(c.sql(`select product_id from public.pantry_item`), `"`)
			}
			if x.notTicked != nil {
				line["not_ticked"] = x.notTicked
			}
			receipt := "/v1/receipts/" + c.id()
			body := c.today(map[string]any{"currency": "RON", "total": 1500, "shop": map[string]any{"chain": "Lidl"}, "lines": []any{line}})
			saved := c.want("PUT", receipt, c.ana, c.json(body), 200)
			c.is("where it is from, and what was said", []any{at(saved, "lines", 0, "pantry"), at(saved, "lines", 0, "not_ticked")}, `["`+x.from+`", `+x.said+`]`)
			if x.after {
				c.tickSoon(coffee)
			}
			c.is("pantry", c.anasPantry(), `"`+x.pantry+`"`)
			if x.notTicked == true {
				c.is("when it is opened again", at(c.want("GET", receipt, c.ana, "", 200), "lines", 0, "not_ticked"), `true`)
				c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
				c.is("only the receipt's goes", c.anasPantry(), `"`+strings.Trim(strings.Replace(x.pantry, "Cafea 250g", "", 1), ", ")+`"`)
			}
		})
	}
	c := newCooks(t)
	c.refused("PUT", "/v1/receipts/"+c.id(), c.ana, `{"date": "2026-10-27", "currency": "RON", "total": 1, "lines": [{"name": "Cafea", "paid": 1,
		"not_ticked": true, "ticked_id": "`+nowhere+`"}]}`, 400, "invalid_request")
}

// A receipt that was thrown away while it was on its way isn't saved any more, and nobody else notices.
func TestThrownAwayBeforeItWasSaved(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	body := `{"date": "2026-10-27", "currency": "RON", "total": 499, "save_anyway": true, "lines": [{"name": "Miere", "paid": 499}]}`
	receipt := "/v1/receipts/" + c.id()
	c.want("DELETE", receipt, c.ana, "", 204)
	c.refused("PUT", receipt, c.ana, body, 404, "gone")
	c.refused("PUT", receipt, c.ioana, body, 404, "gone") // the same household
	c.is("nothing is saved", c.sql(`select count(*) from public.receipt where total = 4.99`), `"0"`)
	c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
	c.want("PUT", receipt, c.bogdan, body, 200) // his own, which has nothing to do with it

	// Bogdan can't tell that Ana has this one, nor take it from her.
	receipt = "/v1/receipts/" + c.id()
	c.want("PUT", receipt, c.ana, body, 200)
	c.want("DELETE", receipt+"?pantry=undo", c.bogdan, "", 204)
	c.refused("PUT", receipt, c.bogdan, body, 404, "gone")
	c.want("GET", receipt, c.ana, "", 200)
	c.want("PUT", receipt, c.ana, body, 200)
	c.refused("DELETE", receipt, c.dan, "", 403, "no_household")
}

// How much of what was ticked: the receipt knows, if it says so.
func TestAmountsOfTickedFood(t *testing.T) {
	t.Parallel()
	of := func(name string, quantity float64, unit string, pack any) map[string]any {
		return map[string]any{"name": name, "raw_text": name, "quantity": quantity, "unit": unit, "pack": pack, "paid": 500}
	}
	size := func(n float64, unit string) any { return map[string]any{"amount": n, "unit": unit} }
	for name, x := range map[string]struct {
		quantity float64 // ticked
		unit     string
		before   string // done in between
		lines    []any
		want     string
	}{
		"eggs in a box":                 {0, "", "", []any{of("Ouă", 1, "pc", size(10, "pc"))}, "10pc"},
		"two boxes":                     {6, "pc", "", []any{of("Ouă", 2, "pc", size(10, "pc"))}, "20pc"},
		"pieces of who knows what size": {2, "l", "", []any{of("Ouă", 2, "pc", nil)}, "2l"},
		"or sold by the piece":          {2, "l", "", []any{of("Ouă", 2, "pc", size(1, "pc"))}, "2l"},
		"ten ticked, one box":           {10, "pc", "", []any{of("Ouă", 1, "pc", nil)}, "10pc"},
		"nothing ticked but the food":   {0, "", "", []any{of("Ouă", 3, "pc", nil)}, "3pc"},
		"two lines":                     {2, "l", "", []any{of("Ouă", 1, "pc", size(1, "l")), of("Ouă", 1, "pc", size(1000, "ml"))}, "2l"},
		"three":                         {2, "l", "", []any{of("Ouă", 1, "l", nil), of("Ouă", 1, "l", nil), of("Ouă", 1, "l", nil)}, "3l"},
		"one of them says nothing":      {2, "l", "", []any{of("Ouă", 1, "pc", size(1, "l")), of("Ouă", 1, "pc", nil)}, "2l"},
		"some was drunk":                {2, "l", "quantity = 1.5", []any{of("Ouă", 1, "pc", size(1, "l")), of("Ouă", 1, "pc", size(1, "l"))}, "1.5l"},
		"all was":                       {2, "l", "quantity = 0", []any{of("Ouă", 1, "pc", size(2, "l"))}, "0l"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newCooks(t)
			c.tickSoon(c.listed("Ouă", x.quantity, x.unit))
			if x.before != "" {
				c.exec(`update public.pantry_item i set ` + x.before + ` from public.pantry_event e where e.pantry_item_id = i.id and e.shopping_list_item_id is not null`)
			}
			saved := c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(c.today(map[string]any{"currency": "RON", "total": 500, "lines": x.lines})), 200)
			c.is("pantry", c.anasPantry(), `"Lapte 2l, Ouă `+x.want+`, Sare low"`)
			for i := range x.lines {
				c.is("each line", at(saved, "lines", i, "pantry"), `"from_list"`)
			}
			c.want("DELETE", "/v1/receipts/"+at(saved, "id").(string)+"?pantry=undo", c.ana, "", 204)
			c.is("ticked, so it stays", c.anasPantry(), `"Lapte 2l, Ouă `+x.want+`, Sare low"`)
		})
	}
	t.Run("without a tick", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t)
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(c.today(map[string]any{"currency": "RON", "total": 500, "lines": []any{of("Ouă", 1, "pc", size(10, "pc"))}})), 200)
		c.is("pantry", c.anasPantry(), `"Lapte 2l, Ouă 10pc, Sare low"`)
	})
}

// "Lapte" is ticked, and the receipt has "Lapte Zuzu": the AI may know, or somebody says so.
func TestTickedUnderAnotherName(t *testing.T) {
	t.Parallel()
	const zuzu = "00000000-0000-0000-0000-0000000000d9"
	of := func(extra map[string]any) aitest.Reply {
		return paper(7.49, printed("LAPTE ZUZU 1L 7,49 A", "Lapte", 7.49, extra))
	}
	unseen := map[string]any{"name": "Lapte Zuzu", "new_product_name": "Lapte Zuzu"}
	c := newCooks(t, of(map[string]any{"product_id": milk, "new_product_name": nil}), of(unseen))
	c.exec(`insert into public.product (id, canonical_name) values ('` + zuzu + `', 'Lapte Zuzu');
		insert into public.receipt_name (household_id, chain, raw_text, product_id) values ('` + anasHome + `', 'lidl', 'lapte zuzu 1l', '` + zuzu + `');
		delete from public.pantry_item`)
	c.tickSoon(c.listed("Lapte", 1, "l"))
	c.exec(`update public.pantry_event set occurred_at = '2026-10-27 15:00Z'`)
	tick := c.sql(`select id from public.pantry_event where shopping_list_item_id is not null`)
	c.exec(`update public.pantry_item set product_id = '` + milk + `'; update public.pantry_event set product_id = '` + milk + `'`)

	read, id := c.scan(c.ana)
	c.is("what was ticked", read["ticked"], `[{"id": "`+tick+`", "name": "Lapte", "quantity": 1, "unit": "l", "level": null}]`)
	c.is("the text says which product, the AI that it was ticked", []any{at(read, "lines", 0, "product", "id"), at(read, "lines", 0, "ticked_id")}, `["`+zuzu+`", "`+tick+`"]`)
	receipt := "/v1/receipts/" + c.id()
	saved := c.want("PUT", receipt, c.ana, c.json(confirm(read, id)), 200)
	c.is("once", c.anasPantry(), `"Lapte 1l"`)
	c.is("from the list", []any{at(saved, "lines", 0, "pantry"), at(saved, "lines", 0, "product_id")}, `["from_list", "`+zuzu+`"]`)
	c.is("found by search, with a receipt's day", at(c.want("GET", "/v1/products?q=lapte&date=2026-10-27", c.ana, "", 200), "products", 0, "ticked_id"), `null`)
	c.want("DELETE", receipt, c.ana, "", 204)

	// The AI doesn't see it, and nobody says so: another product.
	read, id = c.scan(c.ana)
	c.is("no link", []any{at(read, "lines", 0, "ticked_id"), at(read, "ticked", 0, "id")}, `[null, "`+tick+`"]`)
	c.is("found by search", at(c.want("GET", "/v1/products?q=lapte&date=2026-10-27", c.ana, "", 200), "products", 0, "ticked_id"), `"`+tick+`"`)
	c.is("not around another day", at(c.want("GET", "/v1/products?q=lapte&date=2026-10-20", c.ana, "", 200), "products", 0, "ticked_id"), `null`)
	c.refused("GET", "/v1/products?q=lapte&date=x", c.ana, "", 400, "invalid_request")
	// Ana points at it.
	body := confirm(read, id)
	at(body, "lines", 0).(map[string]any)["ticked_id"] = tick
	receipt = "/v1/receipts/" + c.id()
	c.want("PUT", receipt, c.ana, c.json(body), 200)
	c.is("once", c.anasPantry(), `"Lapte 1l"`)
	// It can't be used for a second receipt, nor by others.
	body["save_anyway"] = true
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
	c.is("the next one is more milk", c.anasPantry(), `"Lapte 1l, Lapte Zuzu 1pc"`)
	c.want("DELETE", receipt, c.ana, "", 204)
	delete(at(body, "lines", 0).(map[string]any), "product_id")
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(body), 200)
	c.is("Bogdan's own", c.sql(`select count(*) from public.pantry_item where household_id = '`+bogdansHome+`'`), `"1"`)
}

// The AI picks "Lapte Zuzu" itself, and calls it milk.
func TestTickedUnderItsPlainName(t *testing.T) {
	t.Parallel()
	const zuzu = "00000000-0000-0000-0000-0000000000d9"
	picked := func(text, name string, id any) map[string]any {
		extra := map[string]any{"product_id": id}
		if id != nil {
			extra["new_product_name"] = nil
		} else {
			extra["new_product_name"] = "Lapte Pilos"
		}
		return printed(text, name, 7.49, extra)
	}
	for name, x := range map[string]struct {
		lines  []map[string]any
		linked string
		pantry string
	}{
		"picked":                   {[]map[string]any{picked("LAPTE ZUZU 1L", "Lapte", zuzu)}, `[true]`, "Lapte 1l"},
		"new":                      {[]map[string]any{picked("LAPTE PILOS 1L", "Lapte", nil)}, `[true]`, "Lapte 1l"},
		"another food":             {[]map[string]any{picked("LAPTE ZUZU 1L", "Lapte de cocos", zuzu)}, `[false]`, "Lapte 1l, Lapte Zuzu 1pc"},
		"two of them":              {[]map[string]any{picked("LAPTE ZUZU 1L", "Lapte", zuzu), picked("LAPTE ZUZU 1L", "Lapte", zuzu)}, `[true,true]`, "Lapte 1l"},
		"another took it by name":  {[]map[string]any{picked("LAPTE ZUZU 1L", "Lapte", zuzu), picked("LAPTE PILOS 1L", "Lapte", nil)}, `[true,false]`, "Lapte 1l, Lapte Pilos 1pc"},
		"what was ticked is there": {[]map[string]any{picked("LAPTE ZUZU 1L", "Lapte", zuzu), picked("LAPTE 1L", "Lapte", milk)}, `[false,true]`, "Lapte 1l, Lapte Zuzu 1pc"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newCooks(t, paper(7.49*float64(len(x.lines)), x.lines...))
			c.exec(`insert into public.product (id, canonical_name) values ('` + zuzu + `', 'Lapte Zuzu'); delete from public.pantry_item`)
			c.tickSoon(c.listed("Lapte", 1, "l"))
			c.exec(`update public.pantry_event set occurred_at = '2026-10-27 15:00Z'`)
			read, id := c.scan(c.ana)
			var linked []bool
			for i := range x.lines {
				linked = append(linked, at(read, "lines", i, "ticked_id") != nil)
			}
			if got := c.json(linked); got != x.linked {
				t.Errorf("linked: got %s, want %s", got, x.linked)
			}
			c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(confirm(read, id)), 200)
			c.is("pantry", c.anasPantry(), `"`+x.pantry+`"`)
		})
	}
}

// The household's own "Cafea" becomes everyone's with a receipt, and a tick after it still finds it.
func TestTickAfterTheProductChanged(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.exec(`insert into public.product (id, canonical_name, household_id) values
		('` + table + `', 'Cafea', '` + anasHome + `'), ('00000000-0000-0000-0000-0000000000d8', 'cafea', null)`)
	coffee := c.listed("Cafea", 0, "")
	c.exec(`update public.shopping_list_item set product_id = '` + table + `' where id = '` + coffee + `'`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(c.today(map[string]any{"currency": "RON", "total": 500, "lines": []any{
		map[string]any{"product_id": table, "paid": 500, "pack": packed(200)}}})), 200)
	c.is("everyone's", c.anasPantry(), `"cafea 200g, Lapte 2l, Sare low"`)
	c.tickSoon(coffee)
	c.is("once", c.anasPantry(), `"cafea 200g, Lapte 2l, Sare low"`)
}

// Only what the receipt brought goes with it.
func TestTakingAReceiptBack(t *testing.T) {
	t.Parallel()
	body := func(name string, pack any) map[string]any {
		return map[string]any{"currency": "RON", "total": 500, "save_anyway": true, "lines": []any{map[string]any{"name": name, "paid": 500, "pack": pack}}}
	}
	cocoa := `(select i.id from public.pantry_item i join public.product p on p.id = i.product_id where p.canonical_name = 'Cacao')`
	for name, x := range map[string]struct {
		between     string
		left, level string
	}{
		"nobody touched it": {``, `Lapte 2l, Sare low`, ``},
		"some was used":     {`{"changes": [{"action": "used", "item_id": "%", "quantity": 50, "unit": "g"}]}`, `Cacao 0g, Lapte 2l, Sare low`, ``},
		"all was used":      {`{"changes": [{"action": "used", "item_id": "%"}]}`, `Cacao 0g, Lapte 2l, Sare low`, ``},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newCooks(t)
			receipt := "/v1/receipts/" + c.id()
			c.want("PUT", receipt, c.ana, c.json(c.today(body("Cacao", packed(200)))), 200)
			if x.between != "" {
				c.want("PUT", "/v1/pantry/batches/"+c.id(), c.ana, strings.Replace(x.between, "%", c.sql(cocoa), 1), 200)
			}
			c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
			c.is("pantry", c.anasPantry(), `"`+x.left+`"`)
		})
	}
	t.Run("somebody added to it", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t)
		receipt := "/v1/receipts/" + c.id()
		c.want("PUT", receipt, c.ana, c.json(c.today(body("Cacao", packed(200)))), 200)
		c.want("PATCH", "/v1/pantry/"+c.sql(cocoa), c.ana, `{"quantity": 500}`, 200)
		c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
		c.is("the rest stays", c.anasPantry(), `"Cacao 300g, Lapte 2l, Sare low"`)
	})
	t.Run("two receipts refilled it", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t)
		first, second := "/v1/receipts/"+c.id(), "/v1/receipts/"+c.id()
		c.want("PUT", first, c.ana, c.json(c.today(body("Sare", nil))), 200)
		c.want("PUT", second, c.ana, c.json(c.today(body("Sare", nil))), 200)
		c.want("DELETE", first+"?pantry=undo", c.ana, "", 204)
		c.is("the other one is still there", c.anasPantry(), `"Lapte 2l, Sare have"`)
		c.want("DELETE", second+"?pantry=undo", c.ana, "", 204)
		c.is("now it's as before both", c.anasPantry(), `"Lapte 2l, Sare low"`)
	})
	t.Run("a receipt made it, another refilled it", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t)
		first, second := "/v1/receipts/"+c.id(), "/v1/receipts/"+c.id()
		c.want("PUT", first, c.ana, c.json(c.today(body("Cacao", packed(200)))), 200)
		c.want("PATCH", "/v1/pantry/"+c.sql(cocoa), c.ana, `{"level": "have"}`, 200)
		c.want("PUT", second, c.ana, c.json(c.today(body("Cacao", packed(200)))), 200)
		c.want("DELETE", first+"?pantry=undo", c.ana, "", 204)
		c.is("the other one is still there", c.anasPantry(), `"Cacao have, Lapte 2l, Sare low"`)
	})
	t.Run("somebody said since how much there is", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t)
		receipt := "/v1/receipts/" + c.id()
		c.want("PUT", receipt, c.ana, c.json(c.today(body("Sare", nil))), 200)
		for _, level := range []string{"out", "have"} {
			c.want("PATCH", "/v1/pantry/"+anasSalt, c.ana, `{"level": "`+level+`"}`, 200)
		}
		c.want("DELETE", receipt+"?pantry=undo", c.ana, "", 204)
		c.is("that stays", c.anasPantry(), `"Lapte 2l, Sare have"`)
	})
}

// Everyone gets only what was read, once: whatever the phone sends instead stays at home.
func TestOnlyTheReadingIsShared(t *testing.T) {
	t.Parallel()
	garlic := printed("USTUROI 250G 4,99 B", "Usturoi", 4.99, map[string]any{"pack_size": packed(250)})
	for name, x := range map[string]struct {
		change         func(body, line map[string]any)
		prices, voices int
	}{
		"as read":          {func(_, _ map[string]any) {}, 1, 1},
		"another day":      {func(b, _ map[string]any) { b["date"] = "2026-10-20" }, 0, 1},
		"another chain":    {func(b, _ map[string]any) { b["shop"].(map[string]any)["chain"] = "Kaufland" }, 0, 0},
		"another price":    {func(_, l map[string]any) { l["paid"] = 99 }, 0, 1},
		"another discount": {func(_, l map[string]any) { l["discount"] = 300 }, 0, 1},
		"another card":     {func(_, l map[string]any) { l["loyalty_card"] = true }, 0, 1},
		"another quantity": {func(_, l map[string]any) { l["quantity"] = 5 }, 0, 1},
		"another pack":     {func(_, l map[string]any) { l["pack"] = packed(25) }, 0, 1},
		"not food":         {func(_, l map[string]any) { l["is_food"] = false }, 0, 0},
		"another text":     {func(_, l map[string]any) { l["raw_text"] = "USTUROI 250G" }, 0, 0},
		"twice":            {func(b, l map[string]any) { b["lines"] = append(b["lines"].([]any), maps.Clone(l), maps.Clone(l)) }, 1, 1},
		"for two products": {func(b, l map[string]any) {
			other := maps.Clone(l)
			delete(other, "name")
			other["product_id"] = salt
			b["lines"] = append(b["lines"].([]any), other)
		}, 1, 0}, // a text that means two things is no vote
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			c := newCooks(t, paper(4.99, garlic))
			read, id := c.scan(c.ana)
			body := confirm(read, id)
			body["shop"] = maps.Clone(body["shop"].(map[string]any))
			x.change(body, at(body, "lines", 0).(map[string]any))
			c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
			c.is("prices", c.sql(`select count(*) from public.price_observation`), `"`+strconv.Itoa(x.prices)+`"`)
			c.is("texts", c.sql(`select count(*) from public.product_alias`), `"`+strconv.Itoa(x.voices)+`"`)
			if name == "another pack" {
				c.is("no size for everyone", c.sql(`select pack_amount from public.product_alias`), `"null"`)
				c.is("one at home", c.sql(`select trim_scale(pack_amount) from public.receipt_name`), `"25"`)
			}
		})
	}
	t.Run("a typed pack comes back in the next reading", func(t *testing.T) {
		t.Parallel()
		unsized := printed("USTUROI VRAC 4,99 B", "Usturoi", 4.99, nil)
		c := newCooks(t, paper(4.99, unsized), paper(4.99, unsized), paper(4.99, unsized), paper(4.99, unsized))
		for scans := range 2 {
			read, id := c.scan(c.ana)
			c.is("nothing of it is everyone's", at(read, "lines", 0, "shared_packs"), `[]`)
			body := confirm(read, id)
			body["save_anyway"] = true
			if scans == 0 {
				at(body, "lines", 0).(map[string]any)["pack"] = packed(25)
			} else {
				c.is("Ana isn't asked again", at(read, "lines", 0, "pack", "amount"), `25`)
				c.is("and can choose it", at(read, "lines", 0, "packs"), `[{"amount": 25, "unit": "g"}]`)
			}
			c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
			c.is("prices", c.sql(`select count(*) from public.price_observation`), `"0"`)
			c.is("the text, without a size", c.sql(`select count(*)::text || count(pack_amount) from public.product_alias`), `"10"`)
		}
		// What another photo gave is everyone's, and stays so.
		c.exec(`update public.receipt_name set pack_amount = 250, pack_is_read = true`)
		c.exec(`insert into public.product_alias (chain, raw_text, product_id, pack_amount, pack_unit)
			select 'kaufland', 'usturoi', id, 500, 'g' from public.product where canonical_name = 'Usturoi'`)
		read, id := c.scan(c.ana)
		c.is("read once", at(read, "lines", 0, "shared_packs", 0, "amount"), `250`)
		if got := c.json(at(read, "lines", 0, "shared_packs")); !strings.Contains(got, "500") {
			t.Errorf("a size from another chain isn't shared: %s", got)
		}
		body := confirm(read, id)
		body["save_anyway"] = true
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.is("a price", c.pool(), `"Lidl Usturoi 19.9600/kg 2026-10-26"`)
		read, _ = c.scan(c.bogdan)
		c.is("and Bogdan gets the size", at(read, "lines", 0, "shared_packs", 0, "amount"), `250`)
	})
	t.Run("one reading, one receipt", func(t *testing.T) {
		t.Parallel()
		c := newCooks(t, paper(4.99, garlic))
		read, id := c.scan(c.ana)
		body := confirm(read, id)
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.exec(`delete from public.price_observation; delete from private.price_given; delete from public.product_alias`)
		body["save_anyway"] = true
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.is("prices", c.pool(), `"null"`)
		c.is("texts", c.sql(`select count(*) from public.product_alias`), `"0"`)
		c.is("but Ana's own vote stays", c.sql(`select shared from public.receipt_name`), `"true"`)
	})
	t.Run("a line can only be used once", func(t *testing.T) {
		t.Parallel()
		// The same text twice, for two prices: each is somebody's own line.
		cheap := maps.Clone(garlic)
		cheap["paid_price"], cheap["regular_price"] = 3.99, 3.99
		c := newCooks(t, paper(8.98, garlic, cheap))
		read, id := c.scan(c.ana)
		body := confirm(read, id)
		lines := body["lines"].([]any)
		lines[0].(map[string]any)["name"] = "Usturoi scump" // the first is typed, the second as read
		c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(body), 200)
		c.is("prices", c.pool(), `"Lidl Usturoi 15.9600/kg 2026-10-26"`)
	})
}

// What isn't food, and what isn't a chain we know, stays at home.
func TestShopsAndThingsAtHome(t *testing.T) {
	t.Parallel()
	in := func(chain string) aitest.Reply {
		reply := map[string]any{
			"is_receipt": true, "shop": map[string]any{"chain": chain, "branch": nil, "country": "RO"}, "date": "2024-10-27", "time": nil, "currency": "RON", "total": 14.98,
			"lines": []any{printed("USTUROI 250G", "Usturoi", 4.99, map[string]any{"pack_size": packed(250)}), printed("TEST SARCINA", "Test de sarcină", 9.99, map[string]any{"is_food": false}),
				printed("5941234567890", "5941234567890", 1, nil)}}
		return answers(reply)
	}
	c := newCooks(t, in("II Popescu Ana"), in("PENNY MARKET"))
	read, id := c.scan(c.ana)
	c.is("a year that may be misread", read["is_old"], `true`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, c.json(confirm(read, id)), 200)
	c.is("a person's shop", c.sql(`select household_id from public.shop where chain = 'II Popescu Ana'`), `"`+anasHome+`"`)
	c.is("not even for a household that is told", c.sql(`select count(*) from public.product_alias`), `"0"`)
	c.is("not food", c.sql(`select household_id from public.product where canonical_name = 'Test de sarcină'`), `"`+anasHome+`"`)
	c.is("a barcode as a name", c.sql(`select household_id from public.product where canonical_name = '5941234567890'`), `"`+anasHome+`"`)

	read, id = c.scan(c.bogdan)
	c.is("a chain we know, as we spell it", at(read, "shop", "chain"), `"Penny"`)
	c.want("PUT", "/v1/receipts/"+c.id(), c.bogdan, c.json(confirm(read, id)), 200)
	c.is("is everyone's", c.sql(`select count(*) from public.shop where chain = 'Penny' and household_id is null`), `"1"`)
	c.is("what is learned there", c.sql(`select string_agg(chain || ':' || raw_text, ',') from public.product_alias`), `"penny:usturoi 250g"`)
}

// The text says one thing for everyone, and the AI sees another.
func TestTextAgainstAI(t *testing.T) {
	t.Parallel()
	const bueno = "00000000-0000-0000-0000-0000000000d8"
	c := newCooks(t,
		paper(4.99, printed("KINDER BUENO", "Kinder Bueno", 4.99, map[string]any{"product_id": bueno, "new_product_name": nil})),
		paper(4.99, printed("KINDER BUENO", "Kinder Bueno", 4.99, map[string]any{"product_id": bueno, "new_product_name": nil})),
		paper(4.99, printed("KINDER BUENO", "Kinder Bueno", 4.99, nil)),
		paper(4.99, printed("KINDER BUENO", "Baton Kinder", 4.99, nil)))
	c.exec(`insert into public.product (id, canonical_name) values ('` + table + `', 'Baton'), ('` + bueno + `', 'Kinder Bueno');
		insert into public.product_alias (chain, raw_text, product_id) values ('lidl', 'kinder bueno', '` + table + `')`)
	line := func() string {
		read, _ := c.scan(c.ana)
		return c.json([]any{at(read, "lines", 0, "product", "name"), at(read, "lines", 0, "uncertain"), at(read, "lines", 0, "allergens")})
	}
	is := func(what, got, want string) {
		t.Helper()
		if got != want {
			t.Errorf("%s: got %s, want %s", what, got, want)
		}
	}
	is("they differ", line(), `["Baton",true,[]]`)
	c.exec(`update public.product set allergens = '{milk,nuts}' where id = '` + bueno + `'`)
	is("and one has allergens the other doesn't", line(), `["Kinder Bueno",true,["milk","nuts"]]`)
	is("nothing in common", line(), `["Baton",true,[]]`)
	is("nearly the same", line(), `["Baton",false,[]]`)
}

// Only members send photos, one at a time, and not for ever.
func TestReceiptsArriving(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.inside.scanTime = 500 * time.Millisecond
	// A phone that stops in the middle.
	send := func(token string, wait <-chan struct{}) *http.Response {
		body, stuck := io.Pipe()
		go func() {
			_, _ = stuck.Write([]byte(`{"photos": ["`))
			<-wait
			stuck.Close()
		}()
		r, err := http.NewRequestWithContext(t.Context(), "POST", c.URL+"/v1/ai/receipts", body)
		if err != nil {
			t.Error(err)
			return nil
		}
		r.Header.Set("Authorization", "Bearer "+token)
		res, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Error(err)
			return nil
		}
		res.Body.Close()
		return res
	}
	never := make(chan struct{})
	defer close(never)
	alone, _ := c.enter("elena") // in no household
	if res := send(alone, never); res == nil || res.StatusCode != http.StatusForbidden {
		t.Errorf("someone without a household: %v", res)
	}
	leave, ok := c.inside.scans.enter(uuidOf(c.anaID))
	if !ok {
		t.Fatal("no place")
	}
	c.refused("POST", "/v1/ai/receipts", c.ana, c.body(`"photos": ["`+receiptPhoto+`"]`), 503, "unavailable")
	c.refused("POST", "/v1/ai/receipts", c.ioana, c.body(`"photos": ["?"]`), 400, "invalid_request") // she has her own
	leave()
	start := time.Now()
	if res := send(c.ana, never); res == nil || res.StatusCode != 503 || time.Since(start) > 10*time.Second {
		t.Errorf("too slow: %v after %v", res, time.Since(start))
	}
	c.refused("POST", "/v1/ai/receipts", c.ana, c.body(`"photos": ["?"]`), 400, "invalid_request") // her place is free again
}

// Food tracked by level is refilled, and goes back to how it was.
func TestReceiptRefills(t *testing.T) {
	t.Parallel()
	c := newCooks(t, paper(2.50, printed("SARE 1KG 2,50 A", "Sare", 2.50, map[string]any{"product_id": salt, "new_product_name": nil, "pack_size": map[string]any{"amount": 1, "unit": "kg"}})))
	c.exec(`update public.pantry_item set stocked_at = '2026-09-01' where id = '` + anasSalt + `'`)
	read, id := c.scan(c.ana)
	receipt := "/v1/receipts/" + c.id()
	body := confirm(read, id)
	body["lines"] = append(body["lines"].([]any), maps.Clone(at(body, "lines", 0).(map[string]any))) // two of them
	c.want("PUT", receipt, c.ana, c.json(body), 200)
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
		"no allergen":      line(map[string]any{"allergens": []string{"love"}}),
		"too many lines":   with(map[string]any{"lines": make([]map[string]any, 201)}),
		"not even a thing": `[]`,
	} {
		t.Run(name, func(t *testing.T) { c.refused("PUT", "/v1/receipts/"+c.id(), c.ana, body, 400, "invalid_request") })
	}
	unknown := c.want("PUT", "/v1/receipts/"+c.id(), c.ana, line(map[string]any{"product_id": nowhere}), 404)
	c.is("which product", []any{at(unknown, "error", "code"), at(unknown, "error", "id")}, `["unknown_product", "`+nowhere+`"]`)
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

// One line that can't be read is no reason to refuse the others.
func TestABarcodeForAName(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.want("PUT", "/v1/receipts/"+c.id(), c.ana, `{"date": "2026-10-27", "currency": "RON", "total": 499, "lines": [
		{"raw_text": "5941234567890", "name": "5941234567890", "paid": 400}, {"name": "Pâine", "paid": 99}]}`, 200)
	c.has("both are there", c.anasPantry(), "5941234567890 1pc", "Pâine 1pc")
}

func TestNotAReceipt(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(map[string]any{"is_receipt": false, "shop": map[string]any{"chain": nil, "branch": nil, "country": nil},
		"date": nil, "time": nil, "currency": nil, "total": nil, "lines": []any{}}))
	read, _ := c.scan(c.ana)
	c.is("reading", read, `{"is_receipt": false, "shop": {"chain": null, "branch": null, "country": null}, "date": null, "time": null, "currency": null,
		"is_old": false, "total": null, "difference": null, "saved": 0, "already_saved": null, "ticked": [], "lines": []}`)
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
		"LAPTE 1L 7,49 B 11%":                    "lapte 1l",
		"LAPTE 1L 7,49 11%":                      "lapte 1l",
		"TELEVIZOR 1.234,56 A":                   "televizor",
		"TELEVIZOR 2 x 1.234,56 2.469,12 A":      "televizor",
		"TELEVIZOR 1,234.56 A":                   "televizor",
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
