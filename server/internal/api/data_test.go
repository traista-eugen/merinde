package api

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"reflect"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// Made-up ids, so a test can say which row it means.
const (
	milk        = "00000000-0000-0000-0000-0000000000d1" // products
	salt        = "00000000-0000-0000-0000-0000000000d2"
	anasMilk    = "aaaaaaaa-0000-0000-0000-0000000000f1" // in the pantry
	anasSalt    = "aaaaaaaa-0000-0000-0000-0000000000f2"
	anasSoup    = "aaaaaaaa-0000-0000-0000-0000000000a1" // a recipe
	original    = "aaaaaaaa-0000-0000-0000-0000000000a2" // its variants
	noEggs      = "aaaaaaaa-0000-0000-0000-0000000000a3"
	version1    = "aaaaaaaa-0000-0000-0000-0000000000a4" // of the original
	version2    = "aaaaaaaa-0000-0000-0000-0000000000a5"
	version1b   = "aaaaaaaa-0000-0000-0000-0000000000a6" // of the other
	anasLunch   = "aaaaaaaa-0000-0000-0000-0000000000b1" // on 2026-10-30
	anasBread   = "aaaaaaaa-0000-0000-0000-0000000000c1" // on the list, ticked
	anasButter  = "aaaaaaaa-0000-0000-0000-0000000000c2" // not ticked
	anasBatch   = "aaaaaaaa-0000-0000-0000-0000000000e1"
	anasInvite  = "aaaaaaaa-0000-0000-0000-0000000000e2"
	anasPhoto   = "aaaaaaaa-0000-0000-0000-0000000000e3"
	anasOther   = "aaaaaaaa-0000-0000-0000-0000000000e4" // another photo
	anasReceipt = "aaaaaaaa-0000-0000-0000-0000000000e5"
	anasHoney   = "aaaaaaaa-0000-0000-0000-0000000000e6"
	nowhere     = "ffffffff-ffff-ffff-ffff-ffffffffffff"
)

// homes is a server with Ana (owner) and Ioana in one household with some of everything, Bogdan in another, and
// Dan in none.
type homes struct {
	*server
	ana, ioana, bogdan, dan         string // tokens
	anaID, ioanaID, bogdanID, danID string
}

func newHomes(t *testing.T) *homes { return furnish(newServer(t)) }

func furnish(s *server) *homes {
	h := &homes{server: s}
	h.ana, h.anaID = s.enter("ana")
	h.ioana, h.ioanaID = s.enter("ioana")
	h.bogdan, h.bogdanID = s.enter("bogdan")
	h.dan, h.danID = s.enter("dan")
	_, err := s.d.Owner.Exec(s.t.Context(), fmt.Sprintf(`
		insert into public.household (id, name) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Acasa'), ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Bogdan');
		insert into public.member (household_id, user_id, role, display_name, joined_at) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '%[1]s', 'owner', 'Ana', now() - interval '1 day'),
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '%[2]s', 'member', null, now()),
			('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', '%[3]s', 'owner', null, now());
		insert into public.product (id, canonical_name, category, default_unit) values
			('`+milk+`', 'Lapte', 'dairy_fresh', 'l'), ('`+salt+`', 'Sare', null, 'g');
		insert into public.pantry_item (id, household_id, product_id, quantity, unit, level) values
			('`+anasMilk+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+milk+`', 2, 'l', null),
			('`+anasSalt+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+salt+`', null, null, 'low');
		insert into public.pantry_event (household_id, pantry_item_id, product_id, change, unit, reason, user_id, batch_id) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+anasMilk+`', '`+milk+`', -1, 'l', 'used', '%[1]s', '`+anasBatch+`');
		insert into public.recipe (id, household_id, title, cover_colour) values ('`+anasSoup+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Supa', 3);
		insert into public.recipe_variant (id, household_id, recipe_id, name, created_at) values
			('`+original+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+anasSoup+`', 'Original', now() - interval '1 hour'),
			('`+noEggs+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+anasSoup+`', 'No eggs', now());
		insert into public.recipe_version (id, household_id, recipe_variant_id, version, content) values
			('`+version1+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+original+`', 1, '{"servings": 2, "newerApp": {"x": [1.50, "<ă>"]}}');
		insert into public.recipe_version (id, household_id, recipe_variant_id, version, content, change_note) values
			('`+version2+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+original+`', 2, '{"servings": 4}', 'more'),
			('`+version1b+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '`+noEggs+`', 1, '{"servings": 1}', null);
		insert into public.meal_plan_entry (id, household_id, planned_on, meal, recipe_variant_id, servings) values
			('`+anasLunch+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-10-30', 'lunch', '`+original+`', 2);
		insert into public.shopping_list_item (id, household_id, name, checked, created_at) values
			('`+anasBread+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Paine', true, now() - interval '1 hour'),
			('`+anasButter+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Unt', false, now());
		insert into public.photo (id, household_id, kind, bytes, width, height) values
			('`+anasPhoto+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 1, 60, 40),
			('`+anasOther+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'recipe', 1, 60, 40);
		insert into public.shop (id, chain) values ('00000000-0000-0000-0000-0000000000d5', 'Kaufland');
		insert into public.product (id, canonical_name, household_id) values ('`+anasHoney+`', 'Miere Ana', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
		insert into public.receipt (id, household_id, shop_id, purchased_on, total) values
			('`+anasReceipt+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000d5', '2026-10-01', 7.77);
		insert into public.invite (id, household_id, code) values ('`+anasInvite+`', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'ANAS2345');
	`, h.anaID, h.ioanaID, h.bogdanID), pgx.QueryExecModeSimpleProtocol)
	if err != nil {
		s.t.Fatal(err)
	}
	home := testdb.UUID(s.t, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
	for _, id := range []string{anasPhoto, anasOther} {
		size, err := s.photos.Save(home, testdb.UUID(s.t, id), []byte(testJPEG))
		if err != nil {
			s.t.Fatal(err)
		}
		h.exec(`update public.photo set bytes = ` + strconv.Itoa(size.Bytes) + ` where id = '` + id + `'`)
	}
	return h
}

func (h *homes) exec(sql string) {
	h.t.Helper()
	if _, err := h.d.Owner.Exec(h.t.Context(), sql); err != nil {
		h.t.Fatal(err)
	}
}

// enter makes an account and signs in.
func (s *server) enter(name string) (token, id string) {
	s.t.Helper()
	s.add(name+"@example.test", "s3cret "+name)
	answer := s.want("POST", "/v1/auth/sign-in", "", `{"email": "`+name+`@example.test", "password": "s3cret `+name+`"}`, 200)
	return at(answer, "token").(string), at(answer, "user", "id").(string)
}

func (s *server) want(method, path, token, body string, status int) map[string]any {
	s.t.Helper()
	got, answer, _ := s.do(method, path, token, body)
	if got != status {
		s.t.Errorf("%s %s %s: got %d %v, want %d", method, path, body, got, answer, status)
	}
	return answer
}

// at follows names and numbers into an answer; nil when it leads nowhere.
func at(answer any, path ...any) any {
	for _, step := range path {
		switch v := answer.(type) {
		case map[string]any:
			answer = v[step.(string)]
		case []any:
			i, ok := step.(int)
			if !ok || i >= len(v) {
				return nil
			}
			answer = v[i]
		default:
			return nil
		}
	}
	return answer
}

// is compares part of an answer with JSON.
func (s *server) is(what string, got any, want string) {
	s.t.Helper()
	var wanted any
	if err := json.Unmarshal([]byte(want), &wanted); err != nil {
		s.t.Fatalf("%s: %v", what, err)
	}
	if !reflect.DeepEqual(got, wanted) {
		text, _ := json.Marshal(got)
		s.t.Errorf("%s:\n got %s\nwant %s", what, text, want)
	}
}

// sql reads one text as the owner of the database.
func (s *server) sql(query string, args ...any) (text string) {
	s.t.Helper()
	if err := s.d.Owner.QueryRow(s.t.Context(), "select coalesce(("+query+")::text, 'null')", args...).Scan(&text); err != nil {
		s.t.Fatalf("%s: %v", query, err)
	}
	return text
}

// everything is all of Ana's household, to see that nothing in it changed.
func (h *homes) everything() (all string) {
	h.t.Helper()
	tables, err := h.d.Owner.Query(h.t.Context(), `
		select table_name from information_schema.columns
		where table_schema = 'public' and column_name = 'household_id' order by 1`)
	if err != nil {
		h.t.Fatal(err)
	}
	names, err := pgx.CollectRows(tables, pgx.RowTo[string])
	if err != nil || len(names) < 12 {
		h.t.Fatal(names, err)
	}
	for _, name := range names {
		all += name + h.sql(`select jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text) from public.`+pgx.Identifier{name}.Sanitize()+` t
			where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'`) + "\n"
	}
	return all + h.sql(`select name from public.household where name = 'Acasa'`)
}

const anasTick = `{"sent_at": "2026-12-28T10:00:00.000Z", "ticks": [{"item_id": "` + anasButter + `", "checked": true, "at": "2026-12-28T10:00:00.000Z"}]}`

// Every endpoint for signed-in people, each with a request that would work for Ana. What Bogdan gets for it is
// either nothing of hers or an error; "" is a success that changed nothing.
var endpoints = []struct{ route, path, body, bogdan string }{
	{"GET /v1/me", "", "", ""},
	{"GET /v1/me/calorie-goal", "", "", ""},
	{"PUT /v1/me/calorie-goal", "", `{"kcal": 2000, "consent_version": "1"}`, ""},
	{"DELETE /v1/me/calorie-goal", "", "", ""},
	{"GET /v1/live", "", "", "unavailable"}, // nothing listens in this test
	{"GET /v1/household", "", "", ""},
	{"POST /v1/household", "", `{"name": "Noua"}`, "already_in_household"},
	{"PATCH /v1/household", "", `{"name": "Bogdan"}`, ""},
	{"POST /v1/household/join", "", `{"code": "ANAS2345"}`, "already_in_household"},
	{"PATCH /v1/household/me", "", `{"diets": ["vegan"]}`, ""},
	{"PATCH /v1/household/members/{id}", "Ana", `{"portion": 1}`, "gone"},
	{"GET /v1/household/invites", "", "", ""},
	{"POST /v1/household/invites", "", "", ""},
	{"DELETE /v1/household/invites/{id}", anasInvite, "", ""},
	{"GET /v1/pantry", "", "", ""},
	{"PATCH /v1/pantry/{id}", anasMilk, `{"quantity": 9}`, "gone"},
	{"DELETE /v1/pantry/{id}", anasMilk, "", ""},
	{"GET /v1/pantry/{id}/events", anasMilk, "", "gone"},
	{"PUT /v1/pantry/batches/{id}", nowhere, `{"changes": [{"action": "used", "item_id": "` + anasMilk + `"}]}`, "gone"},
	{"DELETE /v1/pantry/batches/{id}", anasBatch, "", ""},
	{"GET /v1/recipes", "", "", ""},
	{"DELETE /v1/recipes/{id}", anasSoup, "", ""},
	{"PATCH /v1/variants/{id}", original, `{"name": "Hacked", "is_favourite": true}`, "gone"},
	{"DELETE /v1/variants/{id}", noEggs, "", ""},
	{"GET /v1/variants/{id}/versions", original, "", "gone"},
	{"POST /v1/variants/{id}/versions", original, `{"restore": "` + version1 + `", "current": "` + version2 + `"}`, "gone"},
	{"GET /v1/plan", "?from=2026-10-01", "", ""},
	{"POST /v1/plan", "", `{"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": null, "variant_id": "` + original + `"}]}`, "gone"},
	{"PATCH /v1/plan/{id}", anasLunch, `{"cooked": true}`, "gone"},
	{"PUT /v1/plan/{id}/part", anasLunch, `{"part": 1.5}`, "gone"},
	{"POST /v1/plan/remove", "", `{"ids": ["` + anasLunch + `"]}`, ""},
	{"POST /v1/photos", "?kind=recipe&id=" + anasPhoto, testJPEG, ""}, // his own, under the same id
	{"GET /v1/photos/{id}", anasOther, "", "gone"},
	{"PATCH /v1/recipes/{id}", anasSoup, `{"cover_photo_id": "` + anasPhoto + `", "replaces": null}`, "gone"},
	{"POST /v1/variants/{id}/photos", original, `{"photo_id": "` + anasPhoto + `", "version_id": "` + version1 + `"}`, "gone"},
	{"POST /v1/variants/{id}/photos", noEggs, `{"photo_id": "` + anasPhoto + `", "version_id": "` + version1b + `"}`, "gone"},
	{"POST /v1/variants/{id}/photos/move", noEggs, `{"photo_id": "` + anasPhoto + `", "version_id": "` + version1b + `", "step": null}`, "gone"},
	{"PATCH /v1/photos/{id}", anasPhoto, `{"caption": "Hacked"}`, "gone"},
	{"POST /v1/variants/{id}/photos/remove", noEggs, `{"photo_id": "` + anasPhoto + `"}`, "gone"},
	{"DELETE /v1/photos/{id}", anasPhoto, "", ""},
	{"GET /v1/list", "", "", ""},
	{"POST /v1/list", "", `{"items": [{"name": "Unt", "quantity": 1, "unit": "pc"}]}`, ""},
	{"POST /v1/list/undo", "", `{"additions": [{"id": "` + anasButter + `", "added": true, "quantity": null}]}`, ""},
	{"POST /v1/list/ticks", "", anasTick, ""},
	{"POST /v1/list/clear", "", `{"ids": ["` + anasBread + `"]}`, ""},
	{"PATCH /v1/list/{id}", anasButter, `{"quantity": 3, "unit": "kg"}`, "gone"},
	{"PUT /v1/list/{id}", anasButter, `{"name": "Hacked"}`, "gone"},
	{"DELETE /v1/list/{id}", anasButter, "", ""},
	// No AI answers in this test: whatever gets as far as asking it is about Bogdan's own household (ai_test.go).
	{"POST /v1/ai/recipes", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "request": "x"}`, "ai_unavailable"},
	{"POST /v1/ai/edits", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "change": "x", "variant_id": "` + original + `", "version": 2}`, "gone"},
	{"POST /v1/ai/variants", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "request": "x", "variant_id": "` + original + `", "version": 2}`, "gone"},
	{"POST /v1/ai/step-times", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "variant_id": "` + original + `", "version": 2}`, "gone"},
	{"POST /v1/ai/nutrition", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "version_ids": ["` + version2 + `"]}`, "gone"},
	{"POST /v1/ai/plan", "", `{"request_id": "` + nowhere + `", "today": "2026-10-28", "meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "` + anasLunch + `"}]}`, ""},
	{"POST /v1/ai/list", "", `{"request_id": "` + original + `", "today": "2026-10-28", "text": "x"}`, "ai_unavailable"},
	{"GET /v1/receipts", "", "", ""},
	{"GET /v1/receipts/{id}", anasReceipt, "", "gone"},
	{"PUT /v1/receipts/{id}", nowhere, `{"date": "2026-10-27", "currency": "RON", "total": 100, "lines": [{"product_id": "` + milk + `", "paid": 100}]}`, ""},
	{"DELETE /v1/receipts/{id}", anasReceipt, "", ""},
	{"GET /v1/products", "?q=miere", "", ""},
	{"GET /v1/products/{id}/prices", anasHoney + "?today=2026-10-30", "", "gone"},
	{"GET /v1/spending", "?period=month&today=2026-10-30", "", ""},
	{"GET /v1/waste", "?period=month&today=2026-10-30&zone=Europe/Bucharest", "", ""},
	{"GET /v1/price-changes", "?today=2026-10-30", "", ""},
	{"GET /v1/list/shops", "?today=2026-10-30", "", ""},
	{"POST /v1/ai/receipts", "", `{"request_id": "` + noEggs + `", "today": "2026-10-28", "photos": ["` + receiptPhoto + `"]}`, "ai_unavailable"},
	{"DELETE /v1/ai/requests/{id}", anasSoup, "", ""},
}

// idOf is Ana's id, which each test makes anew, or the one that is given.
func (h *homes) idOf(path string) string {
	if path == "Ana" {
		return h.anaID
	}
	return path
}

// fill puts an id, a query or both into a route.
func (h *homes) fill(route, with string) string {
	id, query, _ := strings.Cut(with, "?")
	return strings.Replace(route, "{id}", h.idOf(id), 1) + "?" + query
}

func TestNobodyElseGetsIn(t *testing.T) {
	t.Parallel()
	h := newHomes(t)

	// The list above has every address there is.
	source, err := os.ReadFile("api.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, found := range regexp.MustCompile(`"([A-Z]+ /v1/[^"]+)"`).FindAllSubmatch(source, -1) {
		route := string(found[1])
		isOpen := strings.Contains(route, "/auth/") || strings.HasSuffix(route, "/health")
		if !isOpen && !slices.ContainsFunc(endpoints, func(e struct{ route, path, body, bogdan string }) bool { return e.route == route }) {
			t.Errorf("%s isn't tested", route)
		}
	}

	before := h.everything()
	for _, e := range endpoints {
		method, path, _ := strings.Cut(e.route, " ")
		path = h.fill(path, e.path)

		h.refused(method, path, "", e.body, 401, "not_signed_in")
		h.refused(method, path, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", e.body, 401, "not_signed_in")
		if !strings.Contains(e.route, " /v1/me") && e.route != "POST /v1/household" && e.route != "POST /v1/household/join" {
			h.refused(method, path, h.dan, e.body, 403, "no_household")
		}

		status, answer, _ := h.do(method, path, h.bogdan, e.body)
		code, _ := at(answer, "error", "code").(string)
		if code != e.bogdan || (code == "") != (status < 300) {
			t.Errorf("%s as Bogdan: %d %v, want %q", e.route, status, answer, e.bogdan)
		}
		text, _ := json.Marshal(answer)
		for _, hers := range []string{"Acasa", "Ana", "Paine", "Supa", "ANAS", h.anaID, h.ioanaID} {
			if strings.Contains(string(text), hers) {
				t.Errorf("%s shows Bogdan %q: %s", e.route, hers, text)
			}
		}
		if e.route == "POST /v1/list/ticks" {
			h.is("the tick for Ana's butter", answer, `{"ticks": [{"item_id": "`+anasButter+`", "result": "gone"}]}`)
		}
	}
	if after := h.everything(); after != before {
		t.Errorf("Ana's household changed:\n%s\n---\n%s", before, after)
	}

	// The same requests do work for Ana, so the refusals above aren't for another reason.
	for _, e := range endpoints {
		if e.bogdan != "gone" || strings.Contains(e.route, "/v1/ai/") {
			continue
		}
		method, path, _ := strings.Cut(e.route, " ")
		h.want(method, h.fill(path, e.path), h.ana, e.body, 200)
	}
}

func TestIdsInEitherCaseAndBadOnes(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.want("PATCH", "/v1/pantry/"+strings.ToUpper(anasMilk), h.ana, `{"quantity": 1}`, 200)
	h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "servings": 2,
		"replaces": "`+strings.ToUpper(anasLunch)+`", "variant_id": "`+strings.ToUpper(noEggs)+`", "eaters": ["`+strings.ToUpper(h.anaID)+`"]}]}`, 200)
	for _, bad := range []string{"1", "aaaaaaaa-0000-0000-0000-0000000000f", strings.ReplaceAll(anasMilk, "-", ""), "%27%20or%201=1"} {
		h.refused("PATCH", "/v1/pantry/"+bad, h.ana, `{"quantity": 1}`, 400, "invalid_request")
	}
}

func TestHousehold(t *testing.T) {
	t.Parallel()
	h := newHomes(t)

	answer := h.want("GET", "/v1/household", h.ioana, "", 200)
	h.is("household", answer, `{"id": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "name": "Acasa", "meal_times": {}, "members": [
		{"user_id": "`+h.anaID+`", "display_name": "Ana", "role": "owner", "diets": [], "allergies": [], "allergy_checks": [], "portion": null},
		{"user_id": "`+h.ioanaID+`", "display_name": null, "role": "member", "diets": [], "allergies": [], "allergy_checks": [], "portion": null}]}`)

	// What the owner may do, a member may not.
	h.refused("PATCH", "/v1/household", h.ioana, `{"name": "x"}`, 409, "owner_only")
	h.refused("POST", "/v1/household/invites", h.ioana, "", 409, "owner_only")
	h.refused("DELETE", "/v1/household/invites/"+anasInvite, h.ioana, "", 409, "owner_only")
	h.is("renamed", at(h.want("PATCH", "/v1/household", h.ana, `{"name": " Casa noastră "}`, 200), "name"), `"Casa noastră"`)
	for _, name := range []string{`""`, `"  "`, `"` + strings.Repeat("ă", 81) + `"`, "null", "1"} {
		h.refused("PATCH", "/v1/household", h.ana, `{"name": `+name+`}`, 400, "invalid_request")
	}

	// The usual meal times are everyone's.
	h.is("set by a member", at(h.want("PATCH", "/v1/household", h.ioana, `{"meal_times": {"lunch": "13:00", "dinner": "19:00"}}`, 200), "meal_times"),
		`{"lunch": "13:00", "dinner": "19:00"}`)
	h.is("the others stay", at(h.want("PATCH", "/v1/household", h.ana, `{"meal_times": {"lunch": null, "breakfast": "08:00"}}`, 200), "meal_times"),
		`{"breakfast": "08:00", "dinner": "19:00"}`)
	h.refused("PATCH", "/v1/household", h.ioana, `{"name": "x", "meal_times": {"dinner": "20:00"}}`, 409, "owner_only")
	for _, body := range []string{`{}`, `{"meal_times": null}`, `{"meal_times": ["19:00"]}`, `{"meal_times": {"brunch": "11:00"}}`, `{"meal_times": {"dinner": "24:00"}}`,
		`{"meal_times": {"dinner": "7:00"}}`, `{"meal_times": {"dinner": "19:00:30"}}`, `{"meal_times": {"dinner": 19}}`} {
		h.refused("PATCH", "/v1/household", h.ana, body, 400, "invalid_request")
	}
	h.is("nothing of a refused request is kept", at(h.want("GET", "/v1/household", h.ioana, "", 200), "meal_times"), `{"breakfast": "08:00", "dinner": "19:00"}`)
	h.is("someone else's", at(h.want("GET", "/v1/household", h.bogdan, "", 200), "meal_times"), `{}`)

	// Invites
	h.want("DELETE", "/v1/household/invites/"+anasInvite, h.ana, "", 204)
	h.want("DELETE", "/v1/household/invites/"+anasInvite, h.ana, "", 204)
	h.is("no invites", h.want("GET", "/v1/household/invites", h.ana, "", 200), `{"invites": []}`)
	h.refused("POST", "/v1/household/join", h.dan, `{"code": "ANAS2345"}`, 404, "invalid_invite")
	first := h.want("POST", "/v1/household/invites", h.ana, "", 200)
	h.is("asked again after a lost answer", h.want("POST", "/v1/household/invites", h.ana, "", 200), h.json(first))
	if _, err := h.d.Owner.Exec(t.Context(), `update public.invite set created_at = now() - interval '2 minutes'`); err != nil {
		t.Fatal(err)
	}
	second := h.want("POST", "/v1/household/invites", h.ana, "", 200)
	if at(first, "uses") != 0.0 || at(first, "max_uses") != 5.0 || !regexp.MustCompile(`^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$`).MatchString(at(first, "expires_at").(string)) {
		t.Errorf("invite: %v", first)
	}
	h.is("the newest first", h.want("GET", "/v1/household/invites", h.ana, "", 200), h.json(map[string]any{"invites": []any{second, first}}))
	if _, err := h.d.Owner.Exec(t.Context(), `update public.invite set expires_at = now() where code = $1`, at(second, "code")); err != nil {
		t.Fatal(err)
	}
	h.is("without the expired one", h.want("GET", "/v1/household/invites", h.ana, "", 200), h.json(map[string]any{"invites": []any{first}}))

	// Joining and creating
	h.refused("POST", "/v1/household/join", h.dan, `{"code": "`+at(second, "code").(string)+`"}`, 404, "invalid_invite")
	h.refused("POST", "/v1/household/join", h.dan, `{}`, 404, "invalid_invite")
	code := strings.ToLower(at(first, "code").(string))
	joined := h.want("POST", "/v1/household/join", h.dan, `{"code": "`+code[:4]+"-"+code[4:]+`"}`, 200)
	if len(at(joined, "members").([]any)) != 3 {
		t.Errorf("joined: %v", joined)
	}
	h.refused("POST", "/v1/household/join", h.dan, `{"code": "`+code+`"}`, 409, "already_in_household")
	h.refused("POST", "/v1/household", h.dan, `{"name": "x"}`, 409, "already_in_household")
	eva, evaID := h.enter("eva")
	h.is("created", at(h.want("POST", "/v1/household", eva, `{"name": "Eva"}`, 200), "members"),
		`[{"user_id": "`+evaID+`", "display_name": null, "role": "owner", "diets": [], "allergies": [], "allergy_checks": [], "portion": null}]`)
}

func (s *server) json(v any) string {
	s.t.Helper()
	text, err := json.Marshal(v)
	if err != nil {
		s.t.Fatal(err)
	}
	return string(text)
}

func TestOwnMember(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	me := "/v1/household/me"
	h.is("needs", h.want("PATCH", me, h.ioana, `{"diets": ["vegan"], "allergies": ["milk", " Kiwi și nuci "]}`, 200),
		`{"user_id": "`+h.ioanaID+`", "display_name": null, "role": "member", "diets": ["vegan"], "allergies": ["milk", " Kiwi și nuci "],
			"allergy_checks": [{"allergy": "milk", "codes": ["milk"], "unchecked": []}, {"allergy": " Kiwi și nuci ", "codes": ["nuts"], "unchecked": ["Kiwi"]}], "portion": null}`)
	h.is("only what is sent changes", h.want("PATCH", me, h.ioana, `{"display_name": " Ioana ", "diets": []}`, 200),
		`{"user_id": "`+h.ioanaID+`", "display_name": "Ioana", "role": "member", "diets": [], "allergies": ["milk", " Kiwi și nuci "],
			"allergy_checks": [{"allergy": "milk", "codes": ["milk"], "unchecked": []}, {"allergy": " Kiwi și nuci ", "codes": ["nuts"], "unchecked": ["Kiwi"]}], "portion": null}`)
	h.is("no name", at(h.want("PATCH", me, h.ioana, `{"display_name": null}`, 200), "display_name"), "null")
	h.is("an empty name is none", at(h.want("PATCH", me, h.ioana, `{"display_name": " "}`, 200), "display_name"), "null")
	h.is("nobody else changed", at(h.want("GET", "/v1/household", h.ioana, "", 200), "members", 0),
		`{"user_id": "`+h.anaID+`", "display_name": "Ana", "role": "owner", "diets": [], "allergies": [], "allergy_checks": [], "portion": null}`)
	// An allergy must be saved or refused, never dropped.
	for _, body := range []string{`{}`, `{"role": "owner"}`, `{"allergies": null}`, `{"allergies": "milk"}`, `{"allergies": ["milk", ""]}`,
		`{"allergies": [null]}`, `{"allergies": ["` + strings.Repeat("x", 201) + `"]}`, `{"display_name": "` + strings.Repeat("x", 81) + `"}`} {
		h.refused("PATCH", me, h.ioana, body, 400, "invalid_request")
	}
	h.is("still", at(h.want("GET", "/v1/household", h.ioana, "", 200), "members", 1, "allergies"), `["milk", " Kiwi și nuci "]`)
}

// Anyone in the household says how much someone eats, and nothing else about them.
func TestPortion(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	of := func(id string) string { return "/v1/household/members/" + id }

	h.exec(`update public.member set allergies = '{nuts}' where user_id = '` + h.anaID + `'`)
	h.is("the answer", h.want("PATCH", of(h.anaID), h.ioana, `{"portion": 1.25}`, 200),
		`{"user_id": "`+h.anaID+`", "display_name": "Ana", "role": "owner", "diets": [], "allergies": ["nuts"],
			"allergy_checks": [{"allergy": "nuts", "codes": ["nuts"], "unchecked": []}], "portion": 1.25}`)
	h.is("for the others too", at(h.want("GET", "/v1/household", h.ana, "", 200), "members", 0, "portion"), "1.25")
	h.is("and nobody else", at(h.want("GET", "/v1/household", h.ana, "", 200), "members", 1, "portion"), "null")
	h.is("what they change themself keeps it", at(h.want("PATCH", "/v1/household/me", h.ana, `{"diets": ["vegan"]}`, 200), "portion"), "1.25")
	for _, size := range []string{"0.5", "0.75", "2", "null"} {
		h.is("saved", at(h.want("PATCH", of(h.anaID), h.ana, `{"portion": `+size+`}`, 200), "portion"), size)
	}
	for _, body := range []string{`{}`, `{"portion": 0.25}`, `{"portion": 2.25}`, `{"portion": 1.1}`, `{"portion": -1}`, `{"portion": "1"}`} {
		h.refused("PATCH", of(h.anaID), h.ana, body, 400, "invalid_request")
	}
	h.is("not their allergies", at(h.want("PATCH", of(h.anaID), h.ioana, `{"portion": 1, "allergies": []}`, 200), "allergies"), `["nuts"]`)
	h.refused("PATCH", of("ana"), h.ana, `{"portion": 1}`, 400, "invalid_request")
	h.refused("PATCH", of(h.bogdanID), h.ana, `{"portion": 1}`, 404, "gone")
	h.refused("PATCH", of(h.danID), h.dan, `{"portion": 1}`, 403, "no_household")
	h.is("another household's", at(h.want("GET", "/v1/household", h.bogdan, "", 200), "members", 0, "portion"), "null")
}

// What the cooked dish came to is only that dish's, and comes and goes with its unit.
func TestCookedAmount(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	made := h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`",
		"own_dishes": [{"variant_id": "`+noEggs+`", "for_people": ["`+h.ioanaID+`"]}]}]}`, 200)
	path := "/v1/plan/" + at(made, "meals", 0, "id").(string) + "?dishes=all"
	is := func(what string, amount, unit string) {
		t.Helper()
		dish := h.dinner(h.ioana)[0]
		h.is(what, at(dish, "cooked_amount"), amount)
		h.is(what, at(dish, "cooked_unit"), unit)
		h.is("the other dish", at(h.dinner(h.ioana)[1], "cooked_amount"), "null")
	}
	h.is("the answer", at(h.want("PATCH", path, h.ioana, `{"cooked_amount": 1600, "cooked_unit": "g"}`, 200), "cooked_amount"), "1600")
	is("weighed", "1600", `"g"`)
	h.want("PATCH", path, h.ana, `{"cooked": true, "ready_at": "19:00"}`, 200)
	is("anything else keeps it", "1600", `"g"`)
	h.want("PATCH", path, h.ana, `{"cooked_amount": 2500, "cooked_unit": "ml"}`, 200)
	is("measured", "2500", `"ml"`)
	for _, body := range []string{`{"cooked_amount": 1600}`, `{"cooked_unit": "g"}`, `{"cooked_amount": 0, "cooked_unit": "g"}`, `{"cooked_amount": null, "cooked_unit": "g"}`,
		`{"cooked_amount": 50001, "cooked_unit": "g"}`, `{"cooked_amount": 1.5, "cooked_unit": "g"}`, `{"cooked_amount": 2, "cooked_unit": "kg"}`} {
		h.refused("PATCH", path, h.ana, body, 400, "invalid_request")
	}
	is("still", "2500", `"ml"`)
	h.want("PATCH", path, h.ana, `{"cooked_amount": null}`, 200)
	is("taken away", "null", "null")

	servings := func(what, planned, cooked string) {
		t.Helper()
		h.is(what+": planned", at(h.dinner(h.ana), 0, "servings"), planned)
		h.is(what+": cooked", at(h.dinner(h.ana), 0, "cooked_servings"), cooked)
		h.is(what+": the other dish", at(h.dinner(h.ana), 1, "cooked_servings"), "null")
	}
	h.exec(`update public.meal_plan_entry set servings = 4 where planned_on = '2026-11-01'`)
	servings("nobody said", "4", "null")
	h.want("PATCH", path, h.ana, `{"cooked": true, "cooked_servings": 6, "cooked_amount": 2400, "cooked_unit": "g"}`, 200)
	servings("more than planned", "4", "6")
	for _, body := range []string{`{"cooked_servings": 0}`, `{"cooked_servings": 101}`, `{"cooked_servings": 1.5}`} {
		h.refused("PATCH", path, h.ana, body, 400, "invalid_request")
	}
	h.want("PATCH", path, h.ana, `{"cooked": false}`, 200)
	is("not cooked after all, so it came to nothing", "null", "null")
	servings("not cooked after all", "4", "null")
	h.want("PATCH", path, h.ana, `{"cooked": false, "cooked_servings": 5, "cooked_amount": 900, "cooked_unit": "g"}`, 200)
	is("sent along, it stays", "900", `"g"`)
	servings("sent along", "4", "5")
	h.want("PATCH", path, h.ana, `{"cooked_servings": null}`, 200)
	servings("taken away", "4", "null")
}

func TestPantry(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	week := h.sql(`select (now() at time zone 'UTC')::date + 7`)
	milkRow := func(quantity string) string {
		return `{"id": "` + anasMilk + `", "product_id": "` + milk + `", "name": "Lapte", "category": "dairy_fresh",
			"quantity": ` + quantity + `, "unit": "l", "level": null, "expires_on": "` + week + `", "expiry_estimated": true, "allergens": ["milk"]}`
	}
	saltRow := `{"id": "` + anasSalt + `", "product_id": "` + salt + `", "name": "Sare", "category": "spices",
		"quantity": null, "unit": null, "level": "low", "expires_on": "` + h.sql(`select (now() at time zone 'UTC')::date + 730`) + `", "expiry_estimated": true, "allergens": []}`
	h.is("pantry", h.want("GET", "/v1/pantry", h.ioana, "", 200), `{"items": [`+milkRow("2")+`, `+saltRow+`]}`)

	// Editing: null and missing differ.
	item := "/v1/pantry/" + anasMilk
	h.is("amount", h.want("PATCH", item, h.ioana, `{"quantity": 0.125}`, 200), milkRow("0.125"))
	h.is("date", at(h.want("PATCH", item, h.ioana, `{"expires_on": "2027-02-28"}`, 200), "expiry_estimated"), "false")
	h.is("the date stays", at(h.want("PATCH", item, h.ioana, `{"quantity": 1, "unit": "l"}`, 200), "expires_on"), `"2027-02-28"`)
	h.is("back to the estimate", h.want("PATCH", item, h.ioana, `{"expires_on": null}`, 200), milkRow("1"))
	h.is("level", at(h.want("PATCH", item, h.ioana, `{"level": "low"}`, 200), "quantity"), "null")
	h.want("PATCH", item, h.ioana, `{"quantity": 2, "unit": "l"}`, 200)
	for _, body := range []string{`{}`, `{"name": "x"}`, `{"quantity": null}`, `{"quantity": "2"}`, `{"quantity": -1}`, `{"quantity": 1e30}`,
		`{"unit": "cup"}`, `{"level": "some"}`, `{"level": "low", "quantity": 1}`, `{"expires_on": "today"}`, `{"expires_on": "infinity"}`,
		`{"expires_on": "2027-02-30"}`, `{"expires_on": ""}`} {
		h.refused("PATCH", item, h.ioana, body, 400, "invalid_request")
	}
	h.refused("PATCH", "/v1/pantry/"+nowhere, h.ioana, `{"quantity": 1}`, 404, "gone")

	// History, the latest first
	events := h.want("GET", item+"/events", h.ana, "", 200)
	last := at(events, "events", 0)
	if at(last, "reason") != "corrected" || at(last, "user_id") != h.ioanaID || at(last, "level_before") != "low" || at(last, "from_list") != false {
		t.Errorf("events: %v", events)
	}
	if n := len(at(h.want("GET", item+"/events?limit=2", h.ana, "", 200), "events").([]any)); n != 2 {
		t.Errorf("%d events, want 2", n)
	}
	for _, limit := range []string{"0", "101", "x"} {
		h.refused("GET", item+"/events?limit="+limit, h.ana, "", 400, "invalid_request")
	}

	// A batch, twice, and back
	batch := "/v1/pantry/batches/12345678-0000-0000-0000-00000000ABCD"
	body := `{"changes": [
		{"action": "used", "item_id": "` + strings.ToUpper(anasMilk) + `", "quantity": 500, "unit": "ml"},
		{"action": "set", "item_id": "` + anasSalt + `", "level": "have"},
		{"action": "add", "name": "Ouă", "quantity": 6, "unit": "pc", "expires_on": "2027-01-20", "expiry_estimated": true}]}`
	for range 2 {
		if items := at(h.want("PUT", batch, h.ana, body, 200), "items").([]any); len(items) != 3 {
			t.Errorf("batch: %v", items)
		}
	}
	h.is("used once", at(h.want("GET", "/v1/pantry", h.ana, "", 200), "items", 0, "quantity"), "1.5")
	h.is("undo", h.want("DELETE", batch, h.ioana, "", 200), `{"undone": 3}`)
	h.is("undo again", h.want("DELETE", batch, h.ioana, "", 200), `{"undone": 0}`)
	h.is("as before", h.want("GET", "/v1/pantry", h.ana, "", 200), `{"items": [`+milkRow("2")+`, `+saltRow+`]}`)
	h.refused("PUT", batch, h.ana, `{"changes": [{"action": "used", "item_id": "`+anasMilk+`"}, {"action": "used", "item_id": "`+nowhere+`"}]}`, 404, "gone")
	for _, body := range []string{`{}`, `{"changes": []}`, `{"changes": [{"action": "eat"}]}`, `{"changes": [{"action": "add"}]}`,
		`{"changes": [{"action": "used"}, 3]}`, `{"changes": [{"action": "used", "item_id": "x"}]}`,
		`{"changes": [` + strings.Repeat(`{"action": "add", "name": "x"},`, 60) + `{"action": "add", "name": "x"}]}`,
		`{"changes": [{"action": "add", "name": "x\u0000"}]}`} {
		status := 400
		code := "invalid_request"
		if strings.Contains(body, `"used"}`) && !strings.Contains(body, "3]") { // no item at all
			status, code = 404, "gone"
		}
		h.refused("PUT", batch, h.ana, body, status, code)
	}
	h.is("all or nothing", at(h.want("GET", "/v1/pantry", h.ana, "", 200), "items", 0, "quantity"), "2")

	h.want("DELETE", item, h.ana, "", 204)
	h.want("DELETE", item, h.ana, "", 204)
	h.refused("GET", item+"/events", h.ana, "", 404, "gone")
}

// Food that ran out stays in the table for its history. The list must not grow by it for ever.
func TestPantryShowsFoodThatRanOutOnce(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	_, err := h.d.Owner.Exec(t.Context(), `
		insert into public.pantry_item (household_id, product_id, quantity, unit)
		select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', $1, 0, 'l' from generate_series(1, 5)`, testdb.UUID(t, milk))
	if err != nil {
		t.Fatal(err)
	}
	count := func(want int) {
		t.Helper()
		if n := len(at(h.want("GET", "/v1/pantry", h.ana, "", 200), "items").([]any)); n != want {
			t.Errorf("%d items, want %d", n, want)
		}
	}
	count(2) // there is milk, so none that ran out
	h.want("PATCH", "/v1/pantry/"+anasMilk, h.ana, `{"quantity": 0}`, 200)
	count(2)
	h.is("the one that ran out last", at(h.want("GET", "/v1/pantry", h.ana, "", 200), "items", 0, "id"), `"`+anasMilk+`"`)
}

func TestRecipes(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	answer := h.want("GET", "/v1/recipes", h.ioana, "", 200)
	if len(at(answer, "recipes").([]any)) != 1 || len(at(answer, "recipes", 0, "variants").([]any)) != 2 {
		t.Fatalf("recipes: %v", answer)
	}
	h.is("title", at(answer, "recipes", 0, "title"), `"Supa"`)
	h.is("cover", at(answer, "recipes", 0, "cover_colour"), `3`)
	h.is("the newest version", at(answer, "recipes", 0, "variants", 0, "current", "number"), "2")
	h.is("the other variant", at(answer, "recipes", 0, "variants", 1, "name"), `"No eggs"`)

	versions := "/v1/variants/" + original + "/versions"
	h.refused("POST", versions, h.ioana, `{"restore": "`+version1+`", "current": "`+version1+`"}`, 409, "changed") // there is a second
	restored := h.want("POST", versions, h.ioana, `{"restore": "`+version1+`", "current": "`+version2+`"}`, 200)
	h.refused("POST", versions, h.ioana, `{"restore": "`+version1+`", "current": "`+version2+`"}`, 409, "changed") // sent twice
	third := at(restored, "id").(string)
	h.is("number", at(restored, "number"), "3")
	h.is("note", at(restored, "change_note"), `"Restored version 1"`)
	h.is("by", at(restored, "created_by"), `"`+h.ioanaID+`"`)
	h.is("nothing is lost, not even what we don't know", at(restored, "content"), `{"servings": 2, "newerApp": {"x": [1.50, "<ă>"]}}`)
	list := h.want("GET", versions, h.ana, "", 200)
	h.is("newest first", at(list, "versions", 0), h.json(restored))
	h.is("history only grows", at(list, "versions", 2, "id"), `"`+version1+`"`)
	h.refused("POST", versions, h.ana, `{"restore": "`+nowhere+`", "current": "`+third+`"}`, 404, "gone")
	h.refused("POST", "/v1/variants/"+noEggs+"/versions", h.ana, `{"restore": "`+version1+`", "current": "`+version1b+`"}`, 404, "gone")
	for _, body := range []string{`{}`, `{"restore": "` + version1 + `"}`, `{"current": "` + third + `"}`} {
		h.refused("POST", versions, h.ana, body, 400, "invalid_request")
	}

	variant := "/v1/variants/" + noEggs
	h.is("favourite", h.want("PATCH", variant, h.ana, `{"is_favourite": true}`, 200), `{"id": "`+noEggs+`", "name": "No eggs", "is_favourite": true, "cover_photo_id": null}`)
	h.is("rename", h.want("PATCH", variant, h.ana, `{"name": " Fără ouă "}`, 200), `{"id": "`+noEggs+`", "name": "Fără ouă", "is_favourite": true, "cover_photo_id": null}`)
	for _, body := range []string{`{}`, `{"name": " "}`, `{"name": null}`, `{"is_favourite": "yes"}`} {
		h.refused("PATCH", variant, h.ana, body, 400, "invalid_request")
	}
	h.want("DELETE", variant, h.ana, "", 204)
	h.want("DELETE", variant, h.ana, "", 204)
	h.refused("PATCH", variant, h.ana, `{"name": "x"}`, 404, "gone")
	h.refused("GET", variant+"/versions", h.ana, "", 404, "gone")
	h.refused("DELETE", "/v1/variants/"+original, h.ana, "", 409, "last_variant")
	h.want("DELETE", "/v1/recipes/"+anasSoup, h.ana, "", 204)
	h.is("no recipes", h.want("GET", "/v1/recipes", h.ana, "", 200), `{"recipes": []}`)
	h.is("the meal stays, without a recipe", at(h.want("GET", "/v1/plan?from=2026-10-30", h.ana, "", 200), "meals", 0, "variant_id"), "null")
}

func TestPlan(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	lunch := `{"id": "` + anasLunch + `", "planned_on": "2026-10-30", "meal": "lunch", "dish": 0, "variant_id": "` + original + `", "servings": 2, "left_out": [], "for_people": null, "eaters": null, "cooked_at": null,
		"ready_at": null, "no_ready_time": false, "cook_id": null, "cooked_amount": null, "cooked_unit": null, "cooked_servings": null,
		"parts": [{"user_id": "` + h.anaID + `", "part": 1}, {"user_id": "` + h.ioanaID + `", "part": 1}], "to_cook": 2}`
	h.is("plan", h.want("GET", "/v1/plan?from=2026-10-30", h.ioana, "", 200), `{"meals": [`+lunch+`]}`)
	h.is("later", h.want("GET", "/v1/plan?from=2026-10-31", h.ioana, "", 200), `{"meals": []}`)
	for _, from := range []string{"", "?from=", "?from=today", "?from=2026-13-01", "?from=2026-10-30T00:00:00Z"} {
		h.refused("GET", "/v1/plan"+from, h.ioana, "", 400, "invalid_request")
	}

	meal := func(meal, replaces, rest string) string {
		return `{"planned_on": "2026-10-30", "meal": "` + meal + `", "variant_id": "` + noEggs + `", "replaces": ` + replaces + rest + `}`
	}
	answer := h.want("POST", "/v1/plan", h.ioana, `{"meals": [`+meal("lunch", "null", "")+`, `+
		meal("breakfast", "null", `, "servings": 1, "eaters": ["`+h.anaID+`"]`)+`]}`, 200)
	h.is("someone else's lunch stays", at(answer, "meals", 0),
		`{"planned_on": "2026-10-30", "meal": "lunch", "dish": 0, "planned": false, "kept": "changed", "id": null, "variant_id": null}`)
	h.is("breakfast is planned", at(answer, "meals", 1, "planned"), "true")
	breakfast := at(answer, "meals", 1, "id").(string)
	again := h.want("POST", "/v1/plan", h.ioana, `{"meals": [`+meal("breakfast", "null", `, "servings": 1, "eaters": ["`+h.anaID+`"]`)+`]}`, 200)
	h.is("sent again after a lost answer", at(again, "meals", 0), h.json(at(answer, "meals", 1)))
	again = h.want("POST", "/v1/plan", h.ioana, `{"meals": [`+meal("breakfast", "null", `, "servings": 2, "eaters": ["`+h.anaID+`"]`)+`]}`, 200)
	h.is("but not with other servings", at(again, "meals", 0, "kept"), `"changed"`)
	meals := h.want("GET", "/v1/plan?from=2026-10-30", h.ana, "", 200)
	h.is("in the order of the day", at(meals, "meals", 0),
		`{"id": "`+breakfast+`", "planned_on": "2026-10-30", "meal": "breakfast", "dish": 0, "variant_id": "`+noEggs+`", "servings": 1, "left_out": ["`+h.ioanaID+`"], "for_people": null, "eaters": ["`+h.anaID+`"], "cooked_at": null,
			"ready_at": null, "no_ready_time": false, "cook_id": "`+h.ioanaID+`", "cooked_amount": null, "cooked_unit": null, "cooked_servings": null,
			"parts": [{"user_id": "`+h.anaID+`", "part": 1}], "to_cook": 1}`)

	cooked := h.want("PATCH", "/v1/plan/"+anasLunch, h.ana, `{"cooked": true}`, 200)
	h.is("cooked twice is the same", h.want("PATCH", "/v1/plan/"+anasLunch, h.ioana, `{"cooked": true}`, 200), h.json(cooked))
	h.is("a cooked meal stays", at(h.want("POST", "/v1/plan", h.ioana, `{"meals": [`+meal("lunch", `"`+anasLunch+`"`, "")+`]}`, 200), "meals", 0, "kept"), `"cooked"`)
	h.is("not cooked after all", h.want("PATCH", "/v1/plan/"+anasLunch, h.ana, `{"cooked": false}`, 200), lunch)

	for _, body := range []string{`{}`, `{"meals": []}`, `{"meals": [{"planned_on": "2026-10-30", "meal": "dinner", "variant_id": "` + noEggs + `"}]}`,
		`{"meals": [` + meal("brunch", "null", "") + `]}`, `{"meals": [` + meal("dinner", `"x"`, "") + `]}`, `{"meals": [` + meal("dinner", "null", `, "servings": 0`) + `]}`,
		`{"meals": [` + meal("dinner", "null", `, "eaters": []`) + `]}`, `{"meals": [` + meal("dinner", "null", `, "eaters": ["`+h.bogdanID+`"]`) + `]}`,
		`{"meals": [` + meal("dinner", "null", `, "eaters": ["`+h.anaID+`"], "left_out": []`) + `]}`,
		`{"meals": [` + meal("dinner", "null", `, "left_out": [null]`) + `]}`, `{"meals": [` + meal("dinner", "null", `, "left_out": "all"`) + `]}`,
		`{"meals": [` + strings.Repeat(meal("dinner", "null", "")+",", 28) + meal("dinner", "null", "") + `]}`} {
		h.refused("POST", "/v1/plan", h.ana, body, 400, "invalid_request")
	}
	for _, body := range []string{`{}`, `{"cooked": null}`, `{"cooked": "2026-10-30"}`} {
		h.refused("PATCH", "/v1/plan/"+anasLunch, h.ana, body, 400, "invalid_request")
	}
	h.want("POST", "/v1/plan/remove", h.ana, `{"ids": ["`+anasLunch+`", "`+breakfast+`", "`+nowhere+`"]}`, 204)
	h.is("removed", h.want("GET", "/v1/plan?from=2026-10-01", h.ana, "", 200), `{"meals": []}`)
	h.refused("PATCH", "/v1/plan/"+anasLunch, h.ana, `{"cooked": true}`, 404, "gone")
	h.refused("POST", "/v1/plan/remove", h.ana, `{}`, 400, "invalid_request")
}

// When a meal should be ready, and who cooks it (#111).
func TestReadyBy(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	path := "/v1/plan/" + anasLunch
	is := func(name string, meal any, readyAt, none, cook string) {
		t.Helper()
		h.is(name+": ready at", at(meal, "ready_at"), readyAt)
		h.is(name+": no time", at(meal, "no_ready_time"), none)
		h.is(name+": cook", at(meal, "cook_id"), cook)
	}
	ana, ioana := `"`+h.anaID+`"`, `"`+h.ioanaID+`"`
	is("whoever sets the time cooks", h.want("PATCH", path, h.ioana, `{"ready_at": "19:00"}`, 200), `"19:00"`, "false", ioana)
	is("unless someone does already", h.want("PATCH", path, h.ana, `{"ready_at": "18:30"}`, 200), `"18:30"`, "false", ioana)
	is("only the cook", h.want("PATCH", path, h.ioana, `{"cook_id": `+ana+`}`, 200), `"18:30"`, "false", ana)
	is("only whether it is cooked", h.want("PATCH", path, h.ioana, `{"cooked": true}`, 200), `"18:30"`, "false", ana)
	h.want("PATCH", path, h.ioana, `{"cooked": false}`, 200)
	is("no time", h.want("PATCH", path, h.ioana, `{"no_ready_time": true}`, 200), "null", "true", ana)
	is("a time clears that", h.want("PATCH", path, h.ioana, `{"ready_at": "00:05"}`, 200), `"00:05"`, "false", ana)
	h.want("PATCH", path, h.ioana, `{"no_ready_time": true}`, 200)
	is("the usual time", h.want("PATCH", path, h.ioana, `{"ready_at": null}`, 200), "null", "false", ana)
	is("everything at once", h.want("PATCH", path, h.ana, `{"ready_at": "20:15", "no_ready_time": false, "cook_id": `+ioana+`}`, 200), `"20:15"`, "false", ioana)
	is("nobody in particular", h.want("PATCH", path, h.ana, `{"cook_id": null}`, 200), `"20:15"`, "false", "null")
	for _, body := range []string{`{"ready_at": "8:00"}`, `{"ready_at": "19:00:00"}`, `{"ready_at": "24:00"}`, `{"ready_at": 19}`, `{"cook_id": "Ana"}`,
		`{"cook_id": "` + h.bogdanID + `"}`, `{"ready_at": "19:00", "no_ready_time": true}`} {
		h.refused("PATCH", path, h.ana, body, 400, "invalid_request")
	}
	h.refused("PATCH", path, h.bogdan, `{"ready_at": "19:00"}`, 404, "gone")

	plan := func(replaces, rest string) any {
		t.Helper()
		answer := h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "variant_id": "`+noEggs+`", "replaces": `+replaces+rest+`}]}`, 200)
		h.is("planned", at(answer, "meals", 0, "planned"), "true")
		return at(h.want("GET", "/v1/plan?from=2026-10-30", h.ana, "", 200), "meals", 0)
	}
	h.want("PATCH", path, h.ana, `{"cook_id": `+ioana+`}`, 200)
	meal := plan(`"`+anasLunch+`"`, "")
	is("another variant", meal, `"20:15"`, "false", ioana)
	h.want("POST", "/v1/plan/remove", h.ana, `{"ids": ["`+at(meal, "id").(string)+`"]}`, 204)
	meal = plan("null", `, "ready_at": "20:15", "no_ready_time": false, "cook_id": `+ioana)
	is("put back", meal, `"20:15"`, "false", ioana)
	h.refused("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-10-30", "meal": "dinner", "variant_id": "`+noEggs+`", "replaces": null,
		"ready_at": "20:15", "no_ready_time": true}]}`, 400, "invalid_request")

	if _, err := h.d.Owner.Exec(t.Context(), `delete from public.member where user_id = $1`, h.ioanaID); err != nil {
		t.Fatal(err)
	}
	is("the cook left", at(h.want("GET", "/v1/plan?from=2026-10-30", h.ana, "", 200), "meals", 0), `"20:15"`, "false", "null")
	h.want("POST", "/v1/plan/remove", h.ana, `{"ids": ["`+at(meal, "id").(string)+`"]}`, 204)
	is("put back after that", plan("null", `, "ready_at": "20:15", "cook_id": `+ioana), `"20:15"`, "false", "null")
}

// Whoever joins after a meal was planned eats it too, unless it is cooked by then (#128).
func TestWhoEatsAPlannedMeal(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	ids := func(list ...string) string { return mustJSON(append([]string{}, list...)) }
	plan := func(meal, who string) any {
		t.Helper()
		answer := h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-10-31", "meal": "`+meal+`", "variant_id": "`+noEggs+`", "servings": 1, "replaces": null, `+who+`}]}`, 200)
		return at(answer, "meals", 0)
	}
	who := func(name, meal, leftOut, eaters string) {
		t.Helper()
		for _, one := range h.want("GET", "/v1/plan?from=2026-10-31", h.ana, "", 200)["meals"].([]any) {
			if at(one, "meal") == meal {
				h.is(name+": left out", at(one, "left_out"), leftOut)
				h.is(name+": eaters", at(one, "eaters"), eaters)
				return
			}
		}
		t.Errorf("%s: no %s", name, meal)
	}
	first := plan("lunch", `"left_out": ["`+h.ioanaID+`", "`+nowhere+`", "`+h.bogdanID+`"]`)
	older := plan("dinner", `"eaters": ["`+h.anaID+`"]`)
	plan("breakfast", `"left_out": []`)
	plan("snack", `"left_out": ["`+h.anaID+`", "`+h.ioanaID+`"]`)
	who("by name", "lunch", ids(h.ioanaID), ids(h.anaID))
	who("as an older app says it", "dinner", ids(h.ioanaID), ids(h.anaID))
	who("nobody", "breakfast", ids(), "null")
	who("all of them is nobody", "snack", ids(), "null")
	h.want("PATCH", "/v1/plan/"+at(older, "id").(string), h.ana, `{"cooked": true}`, 200)

	h.exec(`insert into public.member (household_id, user_id, role) values ('` + acasa + `', '` + h.danID + `', 'member')`)
	who("Dan joined", "lunch", ids(h.ioanaID), ids(h.anaID, h.danID))
	who("Dan joined", "breakfast", ids(), "null")
	who("cooked before", "dinner", ids(h.ioanaID), ids(h.anaID))
	h.is("sent again after a lost answer", plan("lunch", `"left_out": ["`+h.ioanaID+`"]`), mustJSON(first))
	h.is("also by an older app", plan("lunch", `"eaters": ["`+h.anaID+`"]`), mustJSON(first))
	h.is("for other people", at(plan("lunch", `"left_out": []`), "kept"), `"changed"`)

	h.exec(`delete from public.member where user_id = '` + h.ioanaID + `'`)
	who("Ioana left", "lunch", ids(), "null")
	h.exec(`insert into public.member (household_id, user_id, role) values ('` + acasa + `', '` + h.ioanaID + `', 'member')`)
	who("and came back", "lunch", ids(), "null")

	h.exec(`update public.member set joined_at = '2026-01-01' where user_id = '` + h.ioanaID + `'`)
	who("she was there all along", "lunch", ids(h.ioanaID), ids(h.anaID, h.danID))
	h.exec(`delete from public.member where user_id in ('` + h.anaID + `', '` + h.danID + `')`)
	h.ana = h.ioana // who asks
	who("the only eater left", "lunch", ids(), "null")
	h.exec(`insert into public.member (household_id, user_id, role) values ('` + acasa + `', '` + h.danID + `', 'member')`)
	who("then someone joined", "lunch", ids(), "null")
}

func TestShoppingList(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	butter := `{"id": "` + anasButter + `", "product_id": null, "name": "Unt", "quantity": null, "unit": null, "category": "butter", "is_food": null,
		"checked": false, "checked_by": null, "checked_at": null, "created_by": null}`
	items := h.want("GET", "/v1/list", h.ioana, "", 200)
	h.is("oldest first", at(items, "items", 0, "name"), `"Paine"`)
	h.is("butter", at(items, "items", 1), butter)

	// Adding raises, and Undo knows by how much.
	add := func(body string) map[string]any {
		return h.want("POST", "/v1/list", h.ana, `{"items": [`+body+`]}`, 200)
	}
	first := add(`{"name": "Lapte", "product_id": "` + milk + `", "quantity": 1, "unit": "l"}, {"name": "Scutece", "is_food": false}, {"name": "unt"}`)
	if len(at(first, "additions").([]any)) != 2 { // butter is there, as "some"
		t.Fatalf("additions: %v", first)
	}
	lapte := at(first, "additions", 0, "id").(string)
	h.is("added", at(first, "additions", 0), `{"id": "`+lapte+`", "added": true, "quantity": 1, "previous_quantity": null}`)
	h.isText("not food", h.sql(`select category || ' ' || is_food from public.shopping_list_item where name = 'Scutece'`), "non_food false")
	second := add(`{"name": "Lapte", "quantity": 1333.3333, "unit": "ml"}`)
	h.is("raised", at(second, "additions"), `[{"id": "`+lapte+`", "added": false, "quantity": 1.333, "previous_quantity": 1}]`)
	h.is("the same need again", at(add(`{"name": "Lapte", "quantity": 1333.3333, "unit": "ml"}`), "additions"), "[]")
	h.is("never lowered, never added up", at(add(`{"name": "Lapte", "quantity": 1, "unit": "l"}`), "additions"), "[]")
	h.want("POST", "/v1/list/undo", h.ana, h.json(first), 204)
	h.isText("someone needs more by now, so it stays", h.sql(`select quantity from public.shopping_list_item where id = $1`, testdb.UUID(t, lapte)), "1.333")
	h.want("POST", "/v1/list/undo", h.ana, h.json(second), 204)
	h.isText("the old amount", h.sql(`select quantity from public.shopping_list_item where id = $1`, testdb.UUID(t, lapte)), "1.000")
	h.want("POST", "/v1/list/undo", h.ana, h.json(first), 204)
	h.isText("and gone", h.sql(`select count(*) from public.shopping_list_item where id = $1`, testdb.UUID(t, lapte)), "0")
	for _, body := range []string{`{}`, `{"items": []}`, `{"items": [{}]}`, `{"items": [{"name": "x", "unit": "cup", "quantity": 1}]}`} {
		h.refused("POST", "/v1/list", h.ana, body, 400, "invalid_request")
	}
	h.refused("POST", "/v1/list", h.ana, `{"items": [{"name": "x", "product_id": "`+nowhere+`"}]}`, 404, "gone")
	h.refused("POST", "/v1/list/undo", h.ana, `{"additions": [{"id": "`+anasButter+`", "added": false, "quantity": 1}]}`, 400, "invalid_request")

	// The amount
	path := "/v1/list/" + anasButter
	h.is("amount", at(h.want("PATCH", path, h.ioana, `{"quantity": 250, "unit": "g"}`, 200), "quantity"), "250")
	h.is("some", h.want("PATCH", path, h.ioana, `{"quantity": null, "unit": null}`, 200), butter)
	h.is("pieces", at(h.want("PATCH", path, h.ioana, `{"quantity": 2}`, 200), "unit"), `"pc"`)
	h.want("PATCH", path, h.ioana, `{"quantity": null}`, 200)
	for _, body := range []string{`{}`, `{"unit": "g"}`, `{"quantity": 0}`, `{"quantity": -1}`, `{"quantity": 1, "unit": "x"}`} {
		h.refused("PATCH", path, h.ioana, body, 400, "invalid_request")
	}

	// Deleting, and putting back under the same id
	h.want("DELETE", path, h.ana, "", 204)
	h.want("DELETE", path, h.ana, "", 204)
	h.refused("PATCH", path, h.ana, `{"quantity": 1}`, 404, "gone")
	back := h.want("PUT", path, h.ioana, `{"name": "Unt", "quantity": null, "unit": null, "product_id": null, "is_food": null}`, 200)
	h.is("back", back, strings.Replace(butter, `"created_by": null`, `"created_by": "`+h.ioanaID+`"`, 1))
	h.is("twice", h.want("PUT", path, h.ana, `{"name": "Something else"}`, 200), h.json(back))
	h.refused("PUT", "/v1/list/"+nowhere, h.ana, `{"name": "x", "product_id": "`+nowhere+`"}`, 404, "gone")
	h.refused("PUT", "/v1/list/"+nowhere, h.ana, `{}`, 400, "invalid_request")

	// Clearing takes only what is still ticked.
	h.want("POST", "/v1/list/clear", h.ana, `{"ids": ["`+anasBread+`", "`+anasButter+`"]}`, 204)
	h.isText("butter stays", h.sql(`select string_agg(name, ' ' order by name) from public.shopping_list_item`), "Unt")
}

func (s *server) isText(what, got, want string) {
	s.t.Helper()
	if got != want {
		s.t.Errorf("%s: got %q, want %q", what, got, want)
	}
}

func TestTicksAreAnsweredOneByOne(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	tick := func(item, checked, at string) string {
		return `{"item_id": ` + item + `, "checked": ` + checked + `, "at": ` + at + `}`
	}
	butter, ten := `"`+strings.ToUpper(anasButter)+`"`, `"2026-12-28T10:00:00.123Z"`
	answer := h.want("POST", "/v1/list/ticks", h.ioana, `{"sent_at": "2026-12-28T12:05:00.5+02:00", "ticks": [`+strings.Join([]string{
		tick(`"x"`, "true", ten),
		tick(butter, "true", ten),
		tick(butter, "true", `null`),
		tick(butter, `"yes"`, ten),
		tick(butter, "true", `"yesterday"`),
		tick(butter, "true", `"0000-01-01T00:00:00Z"`),
		tick(butter, "false", `"2026-12-28T09:00:00Z"`),
		`null`, `7`,
		tick(`"`+nowhere+`"`, "true", ten),
		tick(`"`+anasBread+`"`, "false", ten),
	}, ",")+`]}`, 200)
	results := ""
	for _, one := range at(answer, "ticks").([]any) {
		results += " " + at(one, "result").(string)
	}
	h.isText("results", results, " refused saved refused refused refused refused saved refused refused gone saved")
	h.is("the last tap won", at(h.want("GET", "/v1/list", h.ana, "", 200), "items", 1, "checked"), "true")
	h.isText("and the butter is in the pantry", h.sql(`select count(*) from public.pantry_item i join public.product p on p.id = i.product_id where p.canonical_name = 'Unt'`), "1")
	h.isText("ticked five minutes ago", h.sql(`select round(extract(epoch from now() - checked_at) / 60) from public.shopping_list_item where name = 'Unt'`), "5")

	h.is("nothing to tick", h.want("POST", "/v1/list/ticks", h.ana, `{"sent_at": `+ten+`, "ticks": []}`, 200), `{"ticks": []}`)
	for _, body := range []string{`{}`, `{"ticks": []}`, `{"sent_at": null, "ticks": []}`, `{"sent_at": "0000-01-01T00:00:00Z", "ticks": []}`} {
		h.refused("POST", "/v1/list/ticks", h.ana, body, 400, "invalid_request")
	}
	many := strings.Repeat(tick(butter, "true", ten)+",", 199) + tick(butter, "true", ten)
	h.want("POST", "/v1/list/ticks", h.ana, `{"sent_at": `+ten+`, "ticks": [`+many+`]}`, 200)
	h.refused("POST", "/v1/list/ticks", h.ana, `{"sent_at": `+ten+`, "ticks": [`+many+`,`+tick(butter, "true", ten)+`]}`, 413, "too_large")
}

// The app drops its unsent ticks only when they are refused, so nothing temporary may look like that.
func TestTemporaryFaultsArentRefusals(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	// Someone else holds the list for longer than a request may wait.
	tx, err := h.d.Owner.Begin(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(t.Context())
	if _, err := tx.Exec(t.Context(), `select from public.shopping_list_item for update`); err != nil {
		t.Fatal(err)
	}
	_, err = h.d.Owner.Exec(t.Context(), `alter function public.tick_shopping_items(uuid, jsonb, timestamptz, uuid) set lock_timeout = '100ms'`)
	if err != nil {
		t.Fatal(err)
	}
	h.refused("POST", "/v1/list/ticks", h.ana, anasTick, 503, "unavailable")
	tx.Rollback(t.Context())
	// A mistake of ours isn't one either.
	if _, err := h.d.Owner.Exec(t.Context(), `revoke execute on function public.tick_shopping_items(uuid, jsonb, timestamptz, uuid) from authenticated`); err != nil {
		t.Fatal(err)
	}
	h.refused("POST", "/v1/list/ticks", h.ana, anasTick, 500, "internal")
	h.d.DB.Close()
	if status, answer, _ := h.do("POST", "/v1/list/ticks", h.ana, anasTick); status < 500 {
		t.Errorf("without the database: %d %v", status, answer)
	}
}

// together runs the functions at the same moment.
func together(functions ...func()) {
	var ready, done sync.WaitGroup
	start := make(chan struct{})
	for _, f := range functions {
		ready.Add(1)
		done.Go(func() { ready.Done(); <-start; f() })
	}
	ready.Wait()
	close(start)
	done.Wait()
}

func TestThreePhonesTickTheSameItems(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	_, err := h.d.Owner.Exec(t.Context(), `
		insert into public.shopping_list_item (household_id, name, quantity, unit)
		select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'food ' || n, 1, 'pc' from generate_series(1, 20) n`)
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, item := range at(h.want("GET", "/v1/list", h.ana, "", 200), "items").([]any) {
		if strings.HasPrefix(at(item, "name").(string), "food") {
			ids = append(ids, at(item, "id").(string))
		}
	}
	body := func(ids []string) string {
		ticks := make([]string, len(ids))
		for i, id := range ids {
			ticks[i] = fmt.Sprintf(`{"item_id": "%s", "checked": true, "at": "2026-12-28T10:00:00.%03dZ"}`, id, i)
		}
		return `{"sent_at": "2026-12-28T10:00:10Z", "ticks": [` + strings.Join(ticks, ",") + `]}`
	}
	forwards := body(ids)
	slices.Reverse(ids)
	backwards := body(ids)
	tick := func(token, body string) func() {
		return func() {
			for _, one := range at(h.want("POST", "/v1/list/ticks", token, body, 200), "ticks").([]any) {
				if at(one, "result") != "saved" {
					t.Errorf("tick: %v", one)
				}
			}
		}
	}
	together(tick(h.ana, forwards), tick(h.ioana, backwards), tick(h.ana, forwards))
	h.isText("pantry", h.sql(`select count(*) || ' items, ' || sum(quantity)::int || ' pieces' from public.pantry_item where unit = 'pc'`), "20 items, 20 pieces")
	h.isText("events", h.sql(`select count(*) from public.pantry_event where reason = 'bought'`), "20")
}

func TestTwoMembersPlanTheSameMeals(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	body := func(variant string, backwards bool) string {
		var meals []string
		for day := range 7 {
			for _, meal := range []string{"lunch", "dinner"} {
				meals = append(meals, fmt.Sprintf(`{"planned_on": "2026-11-%02d", "meal": "%s", "replaces": null, "variant_id": "%s"}`, day+1, meal, variant))
			}
		}
		if backwards {
			slices.Reverse(meals)
		}
		return `{"meals": [` + strings.Join(meals, ",") + `]}`
	}
	var mu sync.Mutex
	planned, kept := 0, 0
	plan := func(token, body string) func() {
		return func() {
			answer := h.want("POST", "/v1/plan", token, body, 200)
			mu.Lock()
			defer mu.Unlock()
			for _, one := range at(answer, "meals").([]any) {
				if at(one, "planned") == true {
					planned++
				} else if at(one, "kept") == "changed" {
					kept++
				}
			}
		}
	}
	together(plan(h.ana, body(original, false)), plan(h.ioana, body(noEggs, true)))
	if planned != 14 || kept != 14 {
		t.Errorf("%d planned and %d kept, want 14 and 14", planned, kept)
	}
	h.isText("entries", h.sql(`select count(*) || ' of ' || count(distinct recipe_variant_id) from public.meal_plan_entry where planned_on >= '2026-11-01'`), "14 of 1")
}

func TestRecipeRaces(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	var saved atomic.Int32
	restore := func() {
		status, answer, _ := h.do("POST", "/v1/variants/"+original+"/versions", h.ana, `{"restore": "`+version1+`", "current": "`+version2+`"}`)
		if status == 200 {
			saved.Add(1)
		} else if at(answer, "error", "code") != "changed" {
			t.Errorf("restore: %d %v", status, answer)
		}
	}
	together(restore, restore, restore, restore)
	if saved.Load() != 1 {
		t.Errorf("%d saved, want 1", saved.Load())
	}
	h.isText("versions", h.sql(`select string_agg(version::text, ' ' order by version) from public.recipe_version where recipe_variant_id = $1`, testdb.UUID(t, original)), "1 2 3")

	remove := func(token, id string) func() { return func() { h.do("DELETE", "/v1/variants/"+id, token, "") } }
	together(remove(h.ana, original), remove(h.ioana, noEggs))
	h.isText("one variant is left", h.sql(`select count(*) from public.recipe_variant`), "1")
}

// A household's own products are private, and a foreign key alone would take any id.
func TestAnotherHouseholdsProduct(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	batch := "/v1/pantry/batches/" + nowhere
	added := h.want("PUT", batch, h.bogdan, `{"changes": [{"action": "add", "name": "Zacusca lui Bogdan"}]}`, 200)
	his := at(added, "items", 0, "product_id").(string)
	h.refused("PUT", "/v1/list/"+nowhere, h.ana, `{"name": "x", "product_id": "`+his+`"}`, 404, "gone")
	h.refused("POST", "/v1/list", h.ana, `{"items": [{"name": "x", "product_id": "`+his+`"}]}`, 404, "gone")
	h.refused("PUT", "/v1/pantry/batches/"+anasSoup, h.ana, `{"changes": [{"action": "add", "product_id": "`+his+`"}]}`, 404, "gone")
	// Nor does a batch id that someone else used say anything, or keep Ana from using it.
	answer := h.want("PUT", batch, h.ana, `{"changes": [{"action": "add", "name": "Ulei"}]}`, 200)
	h.is("her own", at(answer, "items", 0, "name"), `"Ulei"`)
	h.want("DELETE", batch, h.ana, "", 200)
	h.isText("his stays", h.sql(`select count(*) from public.pantry_item i join public.product p on p.id = i.product_id where p.canonical_name = 'Zacusca lui Bogdan'`), "1")
}

// Two requests rarely take equally long. A tap and its correction from one phone must still count in the order they
// were made.
func TestOwnCorrectionWins(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	tick := func(token string, checked bool, made, sent string) string {
		t.Helper()
		answer := h.want("POST", "/v1/list/ticks", token, fmt.Sprintf(
			`{"sent_at": "2026-12-28T%s", "ticks": [{"item_id": "%s", "checked": %t, "at": "2026-12-28T%s"}]}`, sent, anasButter, checked, made), 200)
		return h.json(at(answer, "ticks", 0, "result"))
	}
	// As if the first had taken half a minute longer to get here than the others, made 1.5 s after it.
	h.isText("tick", tick(h.ana, true, "10:00:00Z", "10:00:00Z"), `"saved"`)
	h.isText("another phone's, by when it got here", tick(h.ioana, false, "10:00:01.5Z", "10:00:31.5Z"), `"outdated"`)
	h.isText("her own correction", tick(h.ana, false, "10:00:01.5Z", "10:00:31.5Z"), `"saved"`)
	h.isText("nothing in the pantry", h.sql(`select count(*) from public.pantry_item i join public.product p on p.id = i.product_id where p.canonical_name = 'Unt'`), "0")
	h.isText("the first one again, faster", tick(h.ana, true, "10:00:00Z", "10:00:00.1Z"), `"outdated"`)
	// Her phone's clock was an hour ahead and is right now: its times say nothing about the order any more.
	h.isText("after the clock was set", tick(h.ana, true, "09:00:40Z", "09:00:40Z"), `"saved"`)
}

// Setting an amount and deleting don't take the list's lock. Adding must work with what they leave.
func TestAddingWhileSomeoneChangesTheRow(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		meanwhile string
		additions int
		list      string
	}{
		"raised": {`update public.shopping_list_item set quantity = 5 where name = 'Unt'`, 0, "5.000"},
		"gone":   {`delete from public.shopping_list_item where name = 'Unt'`, 1, "4.000"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := newHomes(t)
			h.want("PATCH", "/v1/list/"+anasButter, h.ana, `{"quantity": 3, "unit": "pc"}`, 200)
			tx, err := h.d.Owner.Begin(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			defer tx.Rollback(context.Background())
			if _, err := tx.Exec(t.Context(), test.meanwhile); err != nil {
				t.Fatal(err)
			}
			var answer map[string]any
			var adding sync.WaitGroup
			adding.Go(func() {
				_, answer, _ = h.do("POST", "/v1/list", h.ana, `{"items": [{"name": "Unt", "quantity": 4, "unit": "pc"}]}`)
			})
			h.until("it waits for the row", func() bool {
				return h.sql(`select count(*) from pg_locks l join pg_stat_activity a using (pid) where not l.granted and a.datname = current_database()`) != "0"
			})
			if err := tx.Commit(t.Context()); err != nil {
				t.Fatal(err)
			}
			adding.Wait()
			if additions, _ := at(answer, "additions").([]any); len(additions) != test.additions {
				t.Errorf("got %v, want %d additions", answer, test.additions)
			}
			h.isText("on the list", h.sql(`select string_agg(quantity::text, ' ') from public.shopping_list_item where name = 'Unt'`), test.list)
		})
	}
}
