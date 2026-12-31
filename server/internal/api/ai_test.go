package api

import (
	"context"
	"encoding/json"
	"fmt"
	"maps"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// cooks is homes with a made-up AI provider behind it, and someone who can't have nuts or lactose: Ioana, who has no
// name, so she is "Member 2".
type cooks struct {
	*homes
	fake   *aitest.Fake
	inside *api
	ids    int
}

func newCooks(t *testing.T, replies ...aitest.Reply) *cooks {
	t.Helper()
	c := &cooks{fake: aitest.New(replies...)}
	c.homes = furnish(newServerWith(t, func(a *api, _ *http.Server) {
		a.gateway = c.fake.Gateway(aitest.Spark)
		c.inside = a
	}))
	c.exec(`update public.member set allergies = '{nuts, lactose}', diets = '{vegetarian}' where user_id = '` + c.ioanaID + `'`)
	return c
}

// id makes the id a phone would.
func (c *cooks) id() string {
	c.ids++
	return fmt.Sprintf("dddddddd-0000-0000-0000-%012d", c.ids)
}

// body is a request with a new id, unless rest has one.
func (c *cooks) body(rest string) string {
	if strings.Contains(rest, `"request_id"`) {
		return `{"today": "2026-10-28", "locale": "ro", ` + rest + `}`
	}
	return `{"request_id": "` + c.id() + `", "today": "2026-10-28", "locale": "ro", ` + rest + `}`
}

func (c *cooks) ask(path, rest string, status int) map[string]any {
	c.t.Helper()
	return c.want("POST", "/v1/ai/"+path, c.ana, c.body(rest), status)
}

// asked is what the provider got, the last time.
func (c *cooks) asked() string {
	c.t.Helper()
	all := c.fake.Requests()
	if len(all) == 0 {
		c.t.Fatal("the AI wasn't asked")
	}
	text, _ := at(all[len(all)-1].Body, "messages", 1, "content").(string)
	return text
}

func (c *cooks) has(what, text string, parts ...string) {
	c.t.Helper()
	for _, part := range parts {
		if !strings.Contains(text, part) {
			c.t.Errorf("%s: no %q in %s", what, part, text)
		}
	}
}

func ingredient(name string, allergens ...string) map[string]any {
	if allergens == nil {
		allergens = []string{}
	}
	return map[string]any{"name": name, "quantity": 100, "unit": "g", "pantry_ref": nil, "allergens": allergens}
}

// timed are steps as the model gives them: 10 minutes of work for the first, and the others 20 minutes on their own.
func timed(texts ...string) []map[string]any {
	steps := make([]map[string]any, len(texts))
	for i, text := range texts {
		steps[i] = map[string]any{"text": text, "name": "Pas " + strconv.Itoa(i+1), "minutes": 20, "hands_off": true, "during": nil, "uses": []int{1}, "cook_through": false}
	}
	steps[0]["minutes"], steps[0]["hands_off"] = 10, false
	return steps
}

func dish(extra map[string]any, ingredients ...map[string]any) map[string]any {
	d := map[string]any{"servings": 4, "ingredients": ingredients, "steps": timed("Amestecă.", "Coace.")}
	if _, next := extra["change_note"]; next { // of an edit or a variant
		d["removed"] = []string{}
		list := make([]map[string]any, len(ingredients))
		for i, in := range ingredients {
			list[i] = map[string]any{"from_ref": nil}
			maps.Copy(list[i], in)
		}
		d["ingredients"] = list
	}
	maps.Copy(d, extra)
	if _, variant := extra["variant_name"]; d["removed"] != nil && !variant { // an edit says what each step was
		steps := make([]map[string]any, 0)
		for _, step := range d["steps"].([]map[string]any) {
			with := map[string]any{"from_step": nil}
			maps.Copy(with, step)
			steps = append(steps, with)
		}
		d["steps"] = steps
	}
	return d
}

func answers(d map[string]any) aitest.Reply {
	raw, err := json.Marshal(d)
	if err != nil {
		panic(err)
	}
	return aitest.Chat(string(raw))
}

var (
	spinach = ingredient("Spanac")
	pie     = dish(map[string]any{"title": "Plăcintă", "cover": 2}, spinach, ingredient("Făină", "gluten"))
	walnuts = dish(map[string]any{"title": "Prăjitură", "cover": 3}, ingredient("Nucă", "nuts"))
	edited  = dish(map[string]any{"change_note": "Mai puțină sare"}, spinach)
	varied  = dish(map[string]any{"variant_name": "No eggs", "change_note": "Fără ouă"}, spinach)
)

// slowly answers when it may.
func slowly(started chan<- struct{}, may <-chan struct{}, then aitest.Reply) aitest.Reply {
	return func(ctx context.Context, r aitest.Request) (*http.Response, error) {
		started <- struct{}{}
		select {
		case <-may:
			return then(ctx, r)
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(patience): // a failing test must not hang
			return nil, context.DeadlineExceeded
		}
	}
}

func TestMakeRecipe(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie))
	c.exec(`insert into public.product (id, canonical_name) values ('00000000-0000-0000-0000-0000000000d9', 'Ouă');
		insert into public.pantry_item (household_id, product_id, quantity, unit) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000d9', 0, 'pc')`)
	got := c.ask("recipes", `"request": "  plăcintă cu spanac "`, 200)
	c.is("saved", at(got, "saved"), `true`)
	c.is("draft", at(got, "draft"), `null`)
	c.is("title", at(got, "recipe", "title"), `"Plăcintă"`)
	version := at(got, "recipe", "variants", 0, "current")
	c.is("name", at(got, "recipe", "variants", 0, "name"), `"Original"`)
	c.is("number", at(version, "number"), `1`)
	c.is("note", at(version, "change_note"), `"Written from \"plăcintă cu spanac\""`)
	c.is("by", at(version, "created_by"), `"`+c.anaID+`"`)
	c.is("allergens", at(version, "content", "ingredients", 1, "allergens"), `["gluten"]`)
	c.is("eaters", at(got, "eaters"), `["`+c.anaID+`", "`+c.ioanaID+`"]`)
	c.is("checks", at(got, "checks"), `[{"user_id": "`+c.ioanaID+`", "conflicts": [], "unchecked": []}]`) // Ana has no allergies

	// Everyone has it, the same way.
	list := c.want("GET", "/v1/recipes", c.ioana, "", 200)
	raw, _ := json.Marshal(at(got, "recipe"))
	c.is("the list", at(list, "recipes", 1), string(raw))

	// Four servings unless the phone says so, the pantry, and who eats what.
	c.has("prompt", c.asked(), "Servings: 4", "plăcintă cu spanac", "Lapte", "Sare", "vegetarian", "nuts")
	if strings.Contains(c.asked(), "Ouă") {
		t.Error("eggs that are used up were offered")
	}
	raw, _ = json.Marshal(got)
	for _, secret := range []string{"meta", "muse", "spark", "provider", "model"} {
		if strings.Contains(strings.ToLower(string(raw)), secret) {
			t.Errorf("the answer names %q", secret)
		}
	}
	if rows := c.fake.Rows(); len(rows) != 1 || rows[0].Household != "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa" || !rows[0].OK {
		t.Errorf("usage: %+v", rows)
	}
	if strings.Contains(c.log.String(), "spanac") {
		t.Error("the log has the request")
	}
}

// The prompt takes 500 kinds of food. What expires soon must be among them, however much else there is or was.
func TestAFullPantryKeepsWhatExpires(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie))
	c.exec(`with p as (insert into public.product (canonical_name) select 'Conserva ' || n from generate_series(1, 600) n returning id)
		insert into public.pantry_item (household_id, product_id, level) select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, 'have' from p`)
	c.exec(`with p as (insert into public.product (canonical_name) select 'Terminat ' || n from generate_series(1, 600) n returning id)
		insert into public.pantry_item (household_id, product_id, quantity, unit, expires_on) select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, 0, 'kg', '2026-10-28' from p`)
	c.exec(`with p as (insert into public.product (canonical_name) select 'Expirat ' || n from generate_series(1, 600) n returning id)
		insert into public.pantry_item (household_id, product_id, quantity, unit, expires_on) select 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, 1, 'kg', '2026-10-27' from p`)
	c.exec(`with p as (insert into public.product (canonical_name) values ('Zmeura') returning id)
		insert into public.pantry_item (id, household_id, product_id, quantity, unit, expires_on)
		select '` + nowhere + `', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', id, 1, 'kg', '2026-10-29' from p`)
	c.ask("recipes", `"request": "x"`, 200)
	c.has("prompt", c.asked(), "Zmeura")
}

func TestPantryAndEatersAreChoices(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie), answers(walnuts))
	c.ask("recipes", `"request": "x", "use_pantry": false, "servings": 2`, 200)
	c.has("prompt", c.asked(), "Servings: 2")
	if strings.Contains(c.asked(), "Lapte") {
		t.Error("the pantry was sent though it is switched off")
	}
	// Ioana isn't eating, so her nuts don't matter for saving. The saved recipe says they do for the household.
	got := c.ask("recipes", `"request": "x", "eaters": ["`+c.anaID+`"]`, 200)
	c.is("saved", at(got, "saved"), `true`)
	c.is("eaters", at(got, "eaters"), `["`+c.anaID+`"]`)
	c.is("checked for who eats", at(got, "checks"), `[]`)
	c.is("and for the household", at(got, "recipe", "variants", 0, "current", "checks"), `[{"user_id": "`+c.ioanaID+`", "unchecked": [],
		"conflicts": [{"allergy": "nuts", "allergen": "nuts", "ingredient": 0, "step": null, "text": "Nucă"}]}]`)
	if strings.Contains(c.asked(), "Member 2") {
		t.Error("someone who isn't eating is in the prompt")
	}
}

func TestARecipeAgainstAnAllergyIsNotSaved(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(walnuts))
	before := c.everythingBut("ai_request")
	id := `"request_id": "` + c.id() + `", "request": "ceva dulce"`
	got := c.ask("recipes", id, 200)
	c.is("saved", at(got, "saved"), `false`)
	c.is("recipe", at(got, "recipe"), `null`)
	c.is("draft", at(got, "draft", "title"), `"Prăjitură"`)
	c.is("checks", at(got, "checks"), `[{"user_id": "`+c.ioanaID+`", "unchecked": [],
		"conflicts": [{"allergy": "nuts", "allergen": "nuts", "ingredient": 0, "step": null, "text": "Nucă"}]}]`)
	if after := c.everythingBut("ai_request"); after != before {
		t.Error("something was saved")
	}
	c.is("the same answer again", c.ask("recipes", id, 200), mustJSON(got))
}

func mustJSON(v any) string { raw, _ := json.Marshal(v); return string(raw) }

// everythingBut is everything in Ana's household without the lines of one table.
func (c *cooks) everythingBut(table string) string {
	var keep []string
	for line := range strings.Lines(c.everything()) {
		if !strings.HasPrefix(line, table) {
			keep = append(keep, line)
		}
	}
	return strings.Join(keep, "")
}

// Someone adds an allergy while the model writes.
func TestAllergiesAreReadAgainBeforeSaving(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 3), make(chan struct{})
	addition := func(name string, d map[string]any) {
		t.Run(name, func(t *testing.T) {
			c := newCooks(t, slowly(started, may, answers(d)))
			before := c.everythingBut("ai_request")
			got := make(chan map[string]any)
			go func() {
				switch name {
				case "recipes":
					got <- c.ask(name, `"request": "x"`, 200)
				case "plan":
					got <- c.ask(name, `"meals": [{"planned_on": "2026-10-31", "meal": "lunch", "replaces": null}]`, 200)
				default:
					got <- c.ask(name, `"variant_id": "`+original+`", "version": 2, "change": "x", "request": "x"`, 200)
				}
			}()
			<-started
			c.exec(`update public.member set allergies = '{celery}' where user_id = '` + c.anaID + `'`)
			may <- struct{}{}
			answer := <-got
			c.exec(`update public.member set allergies = '{}' where user_id = '` + c.anaID + `'`)
			whose := at(answer, "checks", 0, "user_id")
			if name == "plan" {
				whose = at(answer, "meals", 0, "checks", 0, "user_id")
				c.is("kept", at(answer, "meals", 0, "kept"), `"allergy"`)
			} else {
				c.is("saved", at(answer, "saved"), `false`)
			}
			c.is("whose", whose, `"`+c.anaID+`"`)
			if c.everythingBut("ai_request") != before {
				t.Error("it was saved all the same")
			}
		})
	}
	celery := ingredient("Țelină", "celery")
	addition("recipes", dish(map[string]any{"title": "Supă", "cover": 1}, celery))
	addition("edits", dish(map[string]any{"change_note": "x"}, celery))
	addition("variants", dish(map[string]any{"variant_name": "x", "change_note": "x"}, celery))
	addition("plan", map[string]any{"missing": []any{}, "days": []any{map[string]any{"date": "2026-10-31", "meals": []any{
		map[string]any{"meal": "lunch", "uses_pantry": []any{}, "recipe": dish(map[string]any{"title": "Supă", "cover": 1}, celery)}}}}})
}

func TestTheSameIDIsPaidForOnce(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie))
	id := c.id()
	first := c.ask("recipes", `"request_id": "`+id+`", "request": "plăcintă"`, 200)
	c.is("the second time", c.ask("recipes", `"request_id": "`+id+`", "request": "plăcintă"`, 200), mustJSON(first))
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
	if got := c.sql(`select count(*)::text from public.recipe where title = 'Plăcintă'`); got != "1" {
		t.Errorf("%s recipes", got)
	}
	// The id stands for this request only: not for another text, nor at another address.
	c.refused("POST", "/v1/ai/recipes", c.ana, c.body(`"request_id": "`+id+`", "request": "tort"`), 400, "invalid_request")
	c.refused("POST", "/v1/ai/list", c.ana, c.body(`"request_id": "`+id+`", "text": "plăcintă"`), 400, "invalid_request")
	// And for Ana only: Ioana's phone gets nothing of it.
	c.refused("POST", "/v1/ai/recipes", c.ioana, c.body(`"request_id": "`+id+`", "request": "plăcintă"`), 503, "ai_unavailable")
}

func TestAskingTwiceAtOnceWaitsForTheFirst(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newCooks(t, slowly(started, may, answers(pie)))
	body := c.body(`"request_id": "` + c.id() + `", "request": "plăcintă"`)
	got := make([]string, 3)
	var all sync.WaitGroup
	all.Go(func() { got[0] = mustJSON(c.want("POST", "/v1/ai/recipes", c.ana, body, 200)) })
	<-started
	for i := range 2 {
		all.Go(func() { got[i+1] = mustJSON(c.want("POST", "/v1/ai/recipes", c.ana, body, 200)) })
	}
	c.refused("POST", "/v1/ai/recipes", c.ana, strings.Replace(body, "plăcintă", "tort", 1), 400, "invalid_request")
	time.Sleep(100 * time.Millisecond)

	// Meanwhile nothing holds a connection to the database.
	if n := c.sql(`select count(*)::text from pg_stat_activity where datname = current_database() and state like 'idle in transaction%'`); n != "0" {
		t.Errorf("%s transactions are open while the AI works", n)
	}
	close(may)
	all.Wait()
	if got[0] != got[1] || got[1] != got[2] || !strings.Contains(got[0], "Plăcintă") {
		t.Errorf("different answers: %q", got)
	}
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
}

func TestAPhoneThatHangsUpLosesNothing(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newCooks(t, slowly(started, may, answers(pie)))
	body := c.body(`"request_id": "` + c.id() + `", "request": "plăcintă"`)
	ctx, hangUp := context.WithCancel(t.Context())
	gone := make(chan error)
	go func() {
		r, _ := http.NewRequestWithContext(ctx, "POST", c.URL+"/v1/ai/recipes", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+c.ana)
		_, err := http.DefaultClient.Do(r)
		gone <- err
	}()
	<-started
	hangUp()
	<-gone
	close(may)
	c.until("the answer is stored", func() bool { return c.sql(`select count(answer)::text from public.ai_request`) == "1" })
	got := c.want("POST", "/v1/ai/recipes", c.ana, body, 200)
	c.is("saved", at(got, "saved"), `true`)
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
}

func TestAFailedRequestCanBeTriedAgain(t *testing.T) {
	t.Parallel()
	bad := aitest.Chat(`{"nonsense": true}`)
	c := newCooks(t, bad, bad, answers(pie))
	body := `"request_id": "` + c.id() + `", "request": "plăcintă"`
	c.is("code", at(c.ask("recipes", body, 502), "error", "code"), `"invalid_output"`)
	if n := c.sql(`select count(*)::text from public.ai_request`); n != "0" {
		t.Errorf("%s requests are left", n)
	}
	c.is("then", at(c.ask("recipes", body, 200), "saved"), `true`)
}

func TestStoppingARequest(t *testing.T) {
	t.Parallel()
	started := make(chan struct{}, 1)
	may := make(chan struct{})
	c := newCooks(t, slowly(started, may, answers(pie)), slowly(started, nil, nil))
	stop := func(token, id string) any {
		t.Helper()
		return at(c.want("DELETE", "/v1/ai/requests/"+id, token, "", 200), "stopped")
	}

	// Ioana can't stop Ana's: with her token the same id is another request.
	id := c.id()
	body := c.body(`"request_id": "` + id + `", "request": "x"`)
	anas := make(chan map[string]any)
	go func() { anas <- c.want("POST", "/v1/ai/recipes", c.ana, body, 200) }()
	<-started
	c.is("only her own", stop(c.ioana, id), `true`)
	close(may)
	c.is("Ana's goes on", at(<-anas, "saved"), `true`)
	before := c.everythingBut("ai_request")

	id = c.id()
	body = c.body(`"request_id": "` + id + `", "request": "x"`)
	waiting := make(chan http.Header)
	go func() { waiting <- c.refused("POST", "/v1/ai/recipes", c.ana, body, 409, "stopped") }()
	<-started
	c.is("stopped", stop(c.ana, id), `true`)
	<-waiting
	if rows := c.fake.Rows(); len(rows) != 2 || !rows[0].OK || rows[1].OK {
		t.Errorf("usage: %+v, want the call that was cut off", rows)
	}
	c.refused("POST", "/v1/ai/recipes", c.ana, body, 409, "stopped") // the phone's own second try
	c.is("twice", stop(c.ana, id), `true`)

	// Stop can overtake the request it is for.
	id = c.id()
	c.is("before it came", stop(c.ana, id), `true`)
	c.refused("POST", "/v1/ai/recipes", c.ana, c.body(`"request_id": "`+id+`", "request": "x"`), 409, "stopped")
	if n := len(c.fake.Requests()); n != 2 {
		t.Errorf("%d requests to the AI, want 2", n)
	}
	if c.everythingBut("ai_request") != before {
		t.Error("something was saved")
	}
	if strings.Contains(c.log.String(), "AI request failed") {
		t.Error("the log has it as a failure")
	}

	// Too late: it is saved, and the phone gets it like any other answer.
	c.fake.Add(answers(pie))
	id = c.id()
	body = `"request_id": "` + id + `", "request": "x"`
	got := c.ask("recipes", body, 200)
	c.is("too late", stop(c.ana, id), `false`)
	c.is("the answer", c.ask("recipes", body, 200), mustJSON(got))
	c.refused("DELETE", "/v1/ai/requests/x", c.ana, "", 400, "invalid_request")
}

// A provider may answer all the same. That is counted, and thrown away.
func TestAnAnswerAfterStop(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newCooks(t, func(_ context.Context, r aitest.Request) (*http.Response, error) {
		started <- struct{}{}
		<-may
		return answers(pie)(context.Background(), r)
	})
	before := c.everythingBut("ai_request")
	id := c.id()
	body := c.body(`"request_id": "` + id + `", "request": "x"`)
	waiting := make(chan http.Header)
	go func() { waiting <- c.refused("POST", "/v1/ai/recipes", c.ana, body, 409, "stopped") }()
	<-started
	c.want("DELETE", "/v1/ai/requests/"+id, c.ana, "", 200)
	close(may)
	<-waiting
	if n := len(c.fake.Rows()); n != 1 {
		t.Errorf("%d usage records, want 1", n)
	}
	if c.everythingBut("ai_request") != before {
		t.Error("it was saved")
	}
}

func TestWhatACrashLeftBehind(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie))
	body := `"request_id": "` + c.id() + `", "request": "plăcintă"`
	c.ask("recipes", body, 200)
	c.exec(`update public.ai_request set answer = null, running_until = now() + interval '1 minute'`)
	c.is("may still run", at(c.ask("recipes", body, 503), "error", "code"), `"unavailable"`)
	c.fake.Add(answers(pie))
	c.exec(`update public.ai_request set running_until = now() - interval '1 second'`)
	c.is("is over", at(c.ask("recipes", body, 200), "saved"), `true`)
	if n := len(c.fake.Requests()); n != 2 {
		t.Errorf("%d requests to the AI", n)
	}
}

func TestOldAnswersAreForgotten(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie), answers(pie))
	c.ask("recipes", `"request": "x"`, 200)
	c.exec(`update public.ai_request set created_at = now() - interval '25 hours'`)
	c.ask("recipes", `"request": "x"`, 200)
	if err := c.inside.cleanAIRequests(t.Context()); err != nil {
		t.Fatal(err)
	}
	if n := c.sql(`select count(*)::text from public.ai_request`); n != "1" {
		t.Errorf("%s answers are left, want the new one", n)
	}
}

func TestHowManyAtOnce(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 3), make(chan struct{})
	wait := slowly(started, may, answers(pie))
	c := newCooks(t, wait, wait, wait)
	c.inside.jobs.total = 3
	var all sync.WaitGroup
	for range 2 {
		body := c.body(`"request": "x"`)
		all.Go(func() { c.want("POST", "/v1/ai/recipes", c.ana, body, 200) })
	}
	<-started
	<-started
	header := c.refused("POST", "/v1/ai/recipes", c.ioana, c.body(`"request": "x"`), 429, "ai_busy")
	if header.Get("Retry-After") == "" {
		t.Error("no Retry-After")
	}
	body := c.body(`"request": "x"`)
	all.Go(func() { c.want("POST", "/v1/ai/recipes", c.bogdan, body, 200) })
	<-started
	c.refused("POST", "/v1/ai/recipes", c.bogdan, c.body(`"request": "x"`), 503, "unavailable")
	close(may)
	all.Wait()
	// And room again.
	c.fake.Add(answers(pie))
	c.ask("recipes", `"request": "x"`, 200)
}

func TestStoppingTheServer(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 2), make(chan struct{})
	c := newCooks(t, slowly(started, may, answers(pie)), slowly(started, nil, nil))
	body := c.body(`"request": "x"`)
	var all sync.WaitGroup
	all.Go(func() { c.want("POST", "/v1/ai/recipes", c.ana, body, 200) })
	<-started
	all.Go(func() {
		time.Sleep(50 * time.Millisecond)
		c.refused("POST", "/v1/ai/recipes", c.ana, c.body(`"request": "x"`), 503, "unavailable")
		close(may)
	})
	if err := c.inside.jobs.finish(t.Context()); err != nil {
		t.Errorf("one that ends in time: %v", err)
	}
	all.Wait()

	// One that doesn't end is cut off, and its id is free for the next try.
	c.inside.jobs.closing = false
	other := c.body(`"request": "x"`)
	all.Go(func() { c.want("POST", "/v1/ai/recipes", c.ana, other, 503) })
	<-started
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()
	if err := c.inside.jobs.finish(ctx); err == nil {
		t.Error("cut off, but it doesn't say so")
	}
	all.Wait()
	if n := c.sql(`select count(*)::text from public.ai_request where answer is null`); n != "0" {
		t.Errorf("%s requests are left running", n)
	}
}

func TestAIProblems(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	for _, one := range []struct {
		name   string
		reply  aitest.Reply
		times  int
		status int
		code   string
	}{
		{"an answer that doesn't fit", aitest.Chat(`{"title": "secret detail"}`), 2, 502, "invalid_output"},
		{"a text the AI refuses", aitest.ChatEnding("", "content_filter"), 2, 400, "ai_refused"},
		{"a key that is refused", aitest.Status(401, `{"error": {"message": "secret detail"}}`), 1, 503, "ai_unavailable"},
		{"a broken provider", aitest.Status(400, `{"error": {"message": "secret detail"}}`), 1, 503, "ai_unavailable"},
	} {
		for range one.times {
			c.fake.Add(one.reply)
		}
		got := c.ask("recipes", `"request": "o rețetă secretă"`, one.status)
		c.is(one.name, at(got, "error", "code"), `"`+one.code+`"`)
		if text := strings.ToLower(mustJSON(got)); strings.Contains(text, "secret") || strings.Contains(text, "meta") {
			t.Errorf("%s: the answer says too much: %s", one.name, text)
		}
	}
	c.inside.gateway.Time = 100 * time.Millisecond
	c.fake.Add(aitest.Hang)
	c.is("too slow", at(c.ask("recipes", `"request": "x"`, 504), "error", "code"), `"timeout"`)
	if log := c.log.String(); strings.Contains(log, "secret") || strings.Contains(log, "test-key") {
		t.Errorf("the log says too much: %s", log)
	}
	if n := c.sql(`select count(*)::text from public.recipe where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'`); n != "1" {
		t.Error("something was saved")
	}
}

// The schema lets these through and the database doesn't. The request was fine, so it is worth another try.
func TestAnAnswerTheDatabaseRefuses(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	for name, d := range map[string]map[string]any{
		"a title of spaces": dish(map[string]any{"title": "  ", "cover": 2}, ingredient("Hidden")),
		"a zero character":  dish(map[string]any{"title": "Hidden", "cover": 2, "steps": timed("Hidden\x00")}, spinach),
	} {
		c.fake.Add(answers(d))
		body := `"request_id": "` + c.id() + `", "request": "x"`
		c.is(name, at(c.ask("recipes", body, 502), "error", "code"), `"invalid_output"`)
		c.fake.Add(answers(pie))
		c.is("again", at(c.ask("recipes", body, 200), "saved"), `true`)
	}
	log := c.log.String()
	if strings.Count(log, "the database refused an AI answer") != 2 || strings.Count(log, "postgres error 2") < 2 || strings.Contains(log, "Hidden") {
		t.Errorf("log: %s", log)
	}
}

func TestAIRequestsThatCantBe(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	long := strings.Repeat("x", 501)
	slot := `{"planned_on": "2026-10-31", "meal": "lunch", "replaces": null}`
	from := `"variant_id": "` + original + `", "version": 2`
	for _, one := range []struct{ path, rest string }{
		{"recipes", `"request": ""`},
		{"recipes", `"request": 7`},
		{"recipes", `"request": "x", "servings": 0`},
		{"recipes", `"request": "x", "servings": 21`},
		{"recipes", `"request": "x", "servings": 2.5`},
		{"recipes", `"request": "x", "eaters": []`},
		{"recipes", `"request": "x", "eaters": "all"`},
		{"recipes", `"request": "x", "eaters": [null]`},
		{"recipes", `"request": "x", "eaters": ["` + c.bogdanID + `"]`}, // not in the household
		{"recipes", `"request": "x", "eaters": ["` + c.anaID + `", "` + c.anaID + `"]`},
		{"recipes", `"request": "x", "use_pantry": "yes"`},
		{"recipes", `"request": "x", "request_id": "1"`},
		{"recipes", `"request": "x", "today": "28.10.2026"`},
		{"edits", from + `, "change": ""`},
		{"edits", `"variant_id": "x", "version": 2, "change": "x"`},
		{"edits", `"variant_id": "` + original + `", "change": "x"`},
		{"edits", `"variant_id": "` + original + `", "version": 0, "change": "x"`},
		{"edits", `"variant_id": "` + original + `", "version": "2", "change": "x"`},
		{"variants", from + `, "request": " "`},
		{"variants", `"version": 2, "request": "x"`},
		{"plan", `"meals": []`},
		{"plan", `"request": "x"`},
		{"plan", `"meals": [null]`},
		{"plan", `"meals": [` + strings.Replace(slot, "2026-10-31", "31.10.2026", 1) + `]`},
		{"plan", `"meals": [` + strings.Replace(slot, "lunch", "brunch", 1) + `]`},
		{"plan", `"meals": [` + strings.Replace(slot, "null", `"x"`, 1) + `]`},
		{"plan", `"meals": [{"planned_on": "2026-10-31", "meal": "lunch"}]`},
		{"plan", `"meals": [` + slot + `, ` + slot + `]`},
		{"plan", `"meals": [` + slot + `], "prefer_favourites": "yes"`},
		{"list", `"text": ""`},
		{"list", `"text": ["x"]`},
		{"list", `"text": "x", "shopping": "yes"`},
	} {
		c.refused("POST", "/v1/ai/"+one.path, c.ana, c.body(one.rest), 400, "invalid_request")
	}
	for _, body := range []string{``, `[]`, `{`, `{"request": "x", "today": "2026-10-28"}`, `{"request": "x", "request_id": "` + c.id() + `"}`} {
		c.refused("POST", "/v1/ai/recipes", c.ana, body, 400, "invalid_request")
	}
	// Not a mistake of the app, so it has a code of its own.
	for _, one := range []struct{ path, rest string }{
		{"recipes", `"request": "` + long + `"`},
		{"edits", from + `, "change": "` + long + `"`},
		{"variants", from + `, "request": "` + long + `"`},
		{"plan", `"meals": [` + slot + `], "request": "` + long + `"`},
		{"list", `"text": "` + strings.Repeat("ș", 4001) + `"`},
	} {
		c.refused("POST", "/v1/ai/"+one.path, c.ana, c.body(one.rest), 400, "text_too_long")
	}
	if n := len(c.fake.Requests()); n != 0 {
		t.Errorf("%d requests were paid for", n)
	}
}

func TestALongRequestIsCutBetweenCharacters(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie))
	got := c.ask("recipes", `"request": "a`+strings.Repeat("🥘", 300)+`"`, 200)
	c.is("note", at(got, "recipe", "variants", 0, "current", "change_note"), `"Written from \"a`+strings.Repeat("🥘", 279)+`…\""`)
}

const soup = `{"servings": 4, "total_minutes": 40, "steps": ["Fierbe morcovii.", "Adaugă smântână."], "ingredients": [
	{"name": "Morcovi", "quantity": 500, "unit": "g", "allergens": [], "product_id": null},
	{"name": "Cremă", "quantity": 200, "unit": "g", "allergens": ["nuts"], "product_id": null}]}`

// The model forgets the tag of the walnut cream. Only the stored one says what it is.
func TestEditAndVariantKeepStoredTags(t *testing.T) {
	t.Parallel()
	forgets := []map[string]any{ingredient("Morcovi"), ingredient("Cremă")}
	c := newCooks(t, answers(dish(map[string]any{"change_note": "x"}, forgets...)), answers(dish(map[string]any{"variant_name": "x", "change_note": "x"}, forgets...)))
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '` + soup + `')`)
	for _, path := range []string{"edits", "variants"} {
		got := c.ask(path, `"variant_id": "`+original+`", "version": 3, "change": "x", "request": "x"`, 200)
		c.is(path+" saved", at(got, "saved"), `false`)
		// Though nothing was saved, and with the name, because the recipe it is a place in isn't here.
		c.is(path+" checks", at(got, "checks"), `[{"user_id": "`+c.ioanaID+`", "unchecked": [],
			"conflicts": [{"allergy": "nuts", "allergen": "nuts", "ingredient": 1, "step": null, "text": "Cremă"}]}]`)
	}
}

// The model gives the walnut cream another name and says nothing about it. Whoever can't have nuts is told so, now and
// in every version made from that one, and the plan doesn't offer them the recipe.
func TestALostTagIsNeverSilent(t *testing.T) {
	t.Parallel()
	blend := ingredient("Blend")
	c := newCooks(t,
		answers(dish(map[string]any{"change_note": "x"}, ingredient("Morcovi"), blend)),
		answers(dish(map[string]any{"change_note": "y"}, ingredient("Morcovi"), blend)),
		answers(dish(map[string]any{"variant_name": "z", "change_note": "z"}, ingredient("Morcovi"))))
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '` + soup + `')`)
	unsure := `[{"user_id": "` + c.ioanaID + `", "conflicts": [], "unchecked": ["nuts"]}]`
	for _, version := range []string{"3", "4"} {
		got := c.ask("edits", `"variant_id": "`+original+`", "version": `+version+`, "change": "x"`, 200)
		c.is("saved", at(got, "saved"), `true`)
		c.is("checks of the answer", at(got, "checks"), unsure)
		c.is("content", at(got, "version", "content", "unsure_allergens"), `["nuts"]`)
	}
	c.has("prompt", c.asked(), `"ref":"i2","name":"Blend"`)
	got := c.ask("variants", `"variant_id": "`+original+`", "version": 5, "request": "x"`, 200)
	c.is("the variant", at(got, "checks"), unsure)
	list := c.want("GET", "/v1/recipes", c.ana, "", 200)
	c.is("the list", at(list, "recipes", 0, "variants", 0, "current", "checks"), unsure)

	// Ioana's allergy is one that is always unchecked too, so that alone doesn't tell the recipe apart.
	c.exec(`update public.member set allergies = '{🌰}' where user_id = '` + c.ioanaID + `'`)
	for day, eater := range map[string]string{"2026-10-31": c.anaID, "2026-11-01": c.ioanaID} {
		c.fake.Add(planOf(day, newMeal("dinner", "Orez", spinach), newMeal("lunch", "Piure", spinach)))
		c.ask("plan", strings.ReplaceAll(twoMeal, "2026-10-31", day)+`, "eaters": ["`+eater+`"]`, 200)
		if got := strings.Contains(c.asked(), "Supa (z)"); got != (eater == c.anaID) {
			t.Errorf("offered: %v in %s", got, c.asked())
		}
	}
}

// The pantry knows that the "pudră" has milk; its name and the model don't say it. And what is past its date isn't food.
func TestPantryTagsAndDates(t *testing.T) {
	t.Parallel()
	powder := ingredient("Pudră")
	powder["pantry_ref"] = "p1"
	made := answers(dish(map[string]any{"title": "Desert", "cover": 1}, powder))
	c := newCooks(t, made, made)
	c.exec(`delete from public.pantry_item;
		insert into public.product (id, canonical_name, allergens) values
			('00000000-0000-0000-0000-0000000000e1', 'Pudră', '{en:milk}'), ('00000000-0000-0000-0000-0000000000e2', 'Iaurt vechi', '{}');
		insert into public.pantry_item (household_id, product_id, quantity, unit, expires_on) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000e1', 1, 'pc', '2026-10-28'),
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '00000000-0000-0000-0000-0000000000e2', 1, 'pc', '2026-10-27')`)
	got := c.ask("recipes", `"request": "x"`, 200)
	c.is("not for Ioana", at(got, "saved"), `false`)
	c.has("prompt", c.asked(), "Pudră", "contains milk")
	if strings.Contains(c.asked(), "Iaurt vechi") {
		t.Error("food past its date was offered")
	}
	got = c.ask("recipes", `"request": "x", "eaters": ["`+c.anaID+`"]`, 200)
	c.is("stored", at(got, "recipe", "variants", 0, "current", "content", "ingredients", 0, "allergens"), `["milk"]`)
}

func TestEditRecipe(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.exec(`update public.member set allergies = '{nuts}' where user_id = '` + c.ioanaID + `'`)
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '` + soup + `')`)
	less := dish(map[string]any{"change_note": "Fără cremă", "steps": timed("Adaugă smântână.", "Sărează.")},
		ingredient("Pătrunjel"), map[string]any{"name": "morcovi", "quantity": 500, "unit": "g", "pantry_ref": nil, "allergens": []string{}})
	c.fake.Add(answers(less))
	from := `"variant_id": "` + original + `", "version": 3, "change": "fără cremă"`
	id := `"request_id": "` + c.id() + `", `
	got := c.ask("edits", id+from, 200)
	c.is("saved", at(got, "saved"), `true`)
	c.is("number", at(got, "version", "number"), `4`)
	c.is("note", at(got, "version", "change_note"), `"Fără cremă"`)
	// A line that only moved, or is spelled with another case, isn't a change.
	c.is("changes", at(got, "changes"), `{"ingredients": [0], "steps": [1]}`)
	c.has("prompt", c.asked(), "Supa", "Morcovi", "fără cremă", "Lapte")

	// The answer came late, and the phone asks again: the same version, not another one.
	c.is("again", c.ask("edits", id+from, 200), mustJSON(got))
	if n := c.sql(`select max(version)::text from public.recipe_version where recipe_variant_id = '` + original + `'`); n != "4" {
		t.Errorf("version %s", n)
	}

	// With a new id, version 3 isn't the newest: nothing is paid for.
	asked := len(c.fake.Requests())
	c.is("old version", at(c.ask("edits", from, 409), "error", "code"), `"changed"`)
	c.is("a version that isn't there", at(c.ask("edits", strings.Replace(from, "3", "9", 1), 409), "error", "code"), `"changed"`)
	c.is("no variant", at(c.ask("edits", `"variant_id": "`+nowhere+`", "version": 1, "change": "x"`, 404), "error", "code"), `"gone"`)
	if n := len(c.fake.Requests()); n != asked {
		t.Error("the AI was asked for nothing")
	}

	// Ioana can't eat nuts, but she isn't eating.
	nuts := answers(dish(map[string]any{"change_note": "Cu nuci"}, ingredient("Nuci")))
	c.fake.Add(nuts, nuts)
	from = strings.Replace(from, `"version": 3`, `"version": 4`, 1)
	got = c.ask("edits", from, 200)
	c.is("with nuts", at(got, "saved"), `false`)
	c.is("no version", at(got, "version"), `null`)
	c.is("only Ana eats", at(c.ask("edits", from+`, "eaters": ["`+c.anaID+`"]`, 200), "saved"), `true`)
}

func TestTwoEditsAtOnce(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 2), make(chan struct{})
	wait := slowly(started, may, answers(edited))
	c := newCooks(t, wait, wait)
	statuses := make(chan int, 2)
	for _, token := range []string{c.ana, c.ioana} {
		body := c.body(`"variant_id": "` + original + `", "version": 2, "change": "x"`)
		go func() { status, _, _ := c.do("POST", "/v1/ai/edits", token, body); statuses <- status }()
	}
	<-started
	<-started
	close(may)
	if a, b := <-statuses, <-statuses; a+b != 200+409 {
		t.Errorf("got %d and %d, want one saved and one changed", a, b)
	}
}

func TestMakeVariant(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(varied))
	from := `"variant_id": "` + original + `", "version": 2, "request": "fără ouă"`
	id := `"request_id": "` + c.id() + `", `
	got := c.ask("variants", id+from, 200)
	c.is("saved", at(got, "saved"), `true`)
	c.is("name", at(got, "variant", "name"), `"No eggs 2"`) // there is one with this name
	c.is("number", at(got, "variant", "current", "number"), `1`)
	c.is("note", at(got, "variant", "current", "change_note"), `"Fără ouă"`)
	c.is("again", c.ask("variants", id+from, 200), mustJSON(got))
	list := c.want("GET", "/v1/recipes", c.ana, "", 200)
	c.is("in the recipe", at(list, "recipes", 0, "variants", 2), mustJSON(at(got, "variant")))
	c.is("the source", at(list, "recipes", 0, "variants", 0, "current", "number"), `2`)

	asked := len(c.fake.Requests())
	c.is("old version", at(c.ask("variants", strings.Replace(from, `"version": 2`, `"version": 1`, 1), 409), "error", "code"), `"changed"`)
	c.is("no variant", at(c.ask("variants", strings.Replace(from, original, nowhere, 1), 404), "error", "code"), `"gone"`)
	if n := len(c.fake.Requests()); n != asked {
		t.Error("the AI was asked for nothing")
	}

	nuts := answers(dish(map[string]any{"variant_name": "Cu nuci", "change_note": "x"}, ingredient("Nuci")))
	c.fake.Add(nuts, nuts)
	c.is("with nuts", at(c.ask("variants", from, 200), "variant"), `null`)
	c.is("only Ana eats", at(c.ask("variants", from+`, "eaters": ["`+c.anaID+`"]`, 200), "variant", "name"), `"Cu nuci"`)
}

// The app has no rules of its own: this is what it shows with every saved recipe.
func TestSavedRecipesComeWithTheirCheck(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.exec(`update public.member set allergies = '{lactate, grâu}' where user_id = '` + c.anaID + `';
		update public.member set allergies = '{kiwi și nuci}' where user_id = '` + c.ioanaID + `'`)
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '` + soup + `'),
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 4, '{"ingredients": [{"name": "Făină de grâu"}], "steps": []}'),
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + noEggs + `', 2, '{"ingredients": "from a newer app"}')`)
	of := func(ana, ioana string) string {
		return `[{"user_id": "` + c.anaID + `", ` + ana + `}, {"user_id": "` + c.ioanaID + `", ` + ioana + `}]`
	}

	list := at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants")
	c.is("the newest version", at(list, 0, "current", "checks"), of(
		`"unchecked": [], "conflicts": [{"allergy": "grâu", "allergen": "gluten", "ingredient": 0, "step": null, "text": "Făină de grâu"}]`,
		`"unchecked": ["kiwi"], "conflicts": []`))
	c.is("one this program can't read", at(list, 1, "current", "checks"), of(
		`"unchecked": ["lactate", "grâu"], "conflicts": []`, `"unchecked": ["kiwi și nuci"], "conflicts": []`))

	versions := c.want("GET", "/v1/variants/"+original+"/versions", c.ana, "", 200)
	old := of(
		`"unchecked": [], "conflicts": [{"allergy": "lactate", "allergen": "milk", "ingredient": null, "step": 1, "text": "Adaugă smântână."}]`,
		`"unchecked": ["kiwi"], "conflicts": [{"allergy": "kiwi și nuci", "allergen": "nuts", "ingredient": 1, "step": null, "text": "Cremă"}]`)
	c.is("an older version", at(versions, "versions", 1, "checks"), old)
	restored := c.want("POST", "/v1/variants/"+original+"/versions", c.ana, `{"restore": "`+at(versions, "versions", 1, "id").(string)+`", "current": "`+at(versions, "versions", 0, "id").(string)+`"}`, 200)
	c.is("brought back", at(restored, "checks"), old)

	// Never stored: another allergy, another result.
	c.exec(`update public.member set allergies = '{}'`)
	c.is("without allergies", at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants", 0, "current", "checks"), `[]`)
}

func planOf(date string, meals ...map[string]any) aitest.Reply {
	return answers(map[string]any{"missing": []any{}, "days": []any{map[string]any{"date": date, "meals": meals}}})
}

func newMeal(meal, title string, ingredients ...map[string]any) map[string]any {
	return map[string]any{"meal": meal, "uses_pantry": []string{}, "recipe": dish(map[string]any{"title": title, "cover": 2}, ingredients...)}
}

func oldMeal(meal, ref string) map[string]any {
	return map[string]any{"meal": meal, "uses_pantry": []string{}, "saved_recipe_ref": ref}
}

const (
	stew    = "aaaaaaaa-0000-0000-0000-0000000000f7" // a variant "Fără ouă" of Ciorbă, a favourite
	cake    = "aaaaaaaa-0000-0000-0000-0000000000f8" // has nuts
	dinner  = "aaaaaaaa-0000-0000-0000-0000000000b2" // on 2026-10-30, cooked
	twoMeal = `"meals": [{"planned_on": "2026-10-31", "meal": "dinner", "replaces": null}, {"planned_on": "2026-10-31", "meal": "lunch", "replaces": null}]`
)

func newPlanners(t *testing.T, replies ...aitest.Reply) *cooks {
	c := newCooks(t, replies...)
	c.exec(`
		insert into public.recipe (id, household_id, title, cover_colour) values
			('aaaaaaaa-0000-0000-0000-0000000000f5', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Ciorbă', 1),
			('aaaaaaaa-0000-0000-0000-0000000000f6', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'Tort', 1);
		insert into public.recipe_variant (id, household_id, recipe_id, name, is_favourite) values
			('` + stew + `', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-0000000000f5', 'Fără ouă', true),
			('` + cake + `', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'aaaaaaaa-0000-0000-0000-0000000000f6', 'Original', false);
		insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '{"ingredients": [{"name": "Orez"}], "steps": []}'),
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + stew + `', 1, '{"ingredients": [{"name": "Morcovi"}], "steps": []}'),
			('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + cake + `', 1, '{"ingredients": [{"name": "Nuci"}], "steps": []}');
		insert into public.meal_plan_entry (id, household_id, planned_on, meal, recipe_variant_id, servings, cooked_at) values
			('` + dinner + `', 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '2026-10-30', 'dinner', '` + noEggs + `', 2, now())`)
	return c
}

func (c *cooks) entry(date, meal string) string {
	return c.sql(`select concat_ws(' ', recipe_variant_id, servings, nullif(left_out, '{}')) from public.meal_plan_entry
		where household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' and planned_on = '` + date + `' and meal = '` + meal + `'`)
}

func TestPlanWithAI(t *testing.T) {
	t.Parallel()
	c := newPlanners(t, planOf("2026-10-31", oldMeal("lunch", "r1"), newMeal("dinner", "Omletă", spinach)))
	id := `"request_id": "` + c.id() + `", "prefer_favourites": true, `
	got := c.ask("plan", id+twoMeal, 200)
	c.is("eaters", at(got, "eaters"), `["`+c.anaID+`", "`+c.ioanaID+`"]`)
	c.is("the order they were asked in", at(got, "meals", 0, "meal"), `"dinner"`)
	for i := range 2 {
		c.is("planned", at(got, "meals", i, "planned"), `true`)
		c.is("kept", at(got, "meals", i, "kept"), `null`)
		c.is("checks", at(got, "meals", i, "checks"), `[{"user_id": "`+c.ioanaID+`", "conflicts": [], "unchecked": []}]`)
	}
	c.is("lunch", at(got, "meals", 1, "variant_id"), `"`+stew+`"`)
	if e := c.entry("2026-10-31", "lunch"); e != stew {
		t.Errorf("lunch: %s", e)
	}
	if e := c.entry("2026-10-31", "dinner"); e != at(got, "meals", 0, "variant_id").(string) {
		t.Errorf("dinner: %s", e)
	}
	c.has("prompt", c.asked(), "- Saturday 2026-10-31: lunch, dinner", "Servings per meal: 2",
		"[r1] Ciorbă (Fără ouă), favourite: Morcovi", "Friday 2026-10-30 lunch: Supa (Orez)",
		"2026-10-30 dinner: Supa\n") // cooked, so it needs nothing
	if strings.Contains(c.asked(), "Tort") {
		t.Error("a cake with nuts was offered to someone who can't have any")
	}
	c.is("again", c.ask("plan", id+twoMeal, 200), mustJSON(got))
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
}

// The servings follow how much everyone eats. Those who are there when it is saved count: TestWhoJoinsDuringPlanningIsChecked.
func TestPlanCountsPortions(t *testing.T) {
	t.Parallel()
	c := newPlanners(t, planOf("2026-10-31", oldMeal("lunch", "r1"), newMeal("dinner", "Omletă", spinach)),
		planOf("2026-11-01", grouped("dinner", "g1", freshDish("Tocană", spinach)), grouped("dinner", "g2", freshDish("Orez", spinach))))
	c.exec(`update public.member set portion = 2 where user_id = '` + c.anaID + `'; update public.member set portion = 0.75 where user_id = '` + c.ioanaID + `'`)
	c.ask("plan", `"request_id": "`+c.id()+`", `+twoMeal, 200)
	c.has("prompt", c.asked(), "Servings per meal: 3")
	c.is("to cook", at(c.want("GET", "/v1/plan?from=2026-10-31", c.ana, "", 200), "meals", 0, "to_cook"), "3")
	c.is("planned", at(c.ask("plan", `"request_id": "`+c.id()+`", `+c.ioanaApart(), 200), "meals", 0, "kept"), "null")
	c.has("prompt for separate food", c.asked(), "[g1] Servings: 2.", "[g2] Servings: 1.")
	for i, want := range []string{"2", "1"} {
		c.is("nobody chose servings", at(c.dinner(c.ana), i, "servings"), "null")
		c.is("to cook of each dish", at(c.dinner(c.ana), i, "to_cook"), want)
	}
}

func TestPlanOneMealAgain(t *testing.T) {
	t.Parallel()
	c := newPlanners(t, planOf("2026-10-30", newMeal("lunch", "Omletă", spinach)))
	c.exec(`update public.meal_plan_entry set ready_at = '13:30', cook_id = '` + c.ioanaID + `' where id = '` + anasLunch + `'`)
	got := c.ask("plan", `"eaters": ["`+c.anaID+`"], "meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "`+anasLunch+`"}]`, 200)
	c.is("planned", at(got, "meals", 0, "planned"), `true`)
	c.has("prompt", c.asked(), "Not wanted: Supa", "2026-10-30 dinner: Supa")
	if e := c.entry("2026-10-30", "lunch"); !strings.HasSuffix(e, " {"+c.ioanaID+"}") {
		t.Errorf("lunch: %s", e)
	}
	if e := c.sql(`select ready_at || ' ' || cook_id from public.meal_plan_entry where planned_on = '2026-10-30' and meal = 'lunch'
		and household_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'`); e != "13:30:00 "+c.ioanaID {
		t.Errorf("its time and cook: %s", e)
	}
	if e := c.entry("2026-10-30", "dinner"); e != noEggs+" 2" {
		t.Errorf("dinner changed: %s", e)
	}
}

// Planned again in several requests (#147): the dishes that the first ones replaced aren't in the plan any more.
func TestReplacedDishesDontComeBack(t *testing.T) {
	t.Parallel()
	saturday := planOf("2026-10-31", newMeal("lunch", "Omletă", spinach), newMeal("dinner", "Pilaf", spinach))
	c := newPlanners(t, saturday, planOf("2026-11-01", newMeal("lunch", "Omletă", spinach), newMeal("dinner", "Pilaf", spinach)))
	const ofOthers = "bbbbbbbb-0000-0000-0000-0000000000f8"
	c.exec(`
		insert into public.recipe (id, household_id, title, cover_colour) values
			('bbbbbbbb-0000-0000-0000-0000000000f7', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'Sarmale', 1);
		insert into public.recipe_variant (id, household_id, recipe_id, name) values
			('` + ofOthers + `', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-0000-0000-0000-0000000000f7', 'Original')`)
	// Supa is still in the plan, on Friday. The last ids are another household's and nobody's.
	got := c.ask("plan", `"replaced_variants": ["`+stew+`", "`+stew+`", "`+noEggs+`", "`+ofOthers+`", "`+nowhere+`"], `+twoMeal, 200)
	c.is("planned", at(got, "meals", 0, "planned"), `true`)
	c.has("prompt", c.asked(), "Not wanted: Ciorbă\n", "2026-10-30 dinner: Supa")
	if strings.Contains(c.asked(), "Ciorbă (") {
		t.Errorf("offered again:\n%s", c.asked())
	}
	c.ask("plan", strings.ReplaceAll(twoMeal, "2026-10-31", "2026-11-01"), 200)
	c.has("without them it is offered", c.asked(), "Ciorbă (")
	for name, ids := range map[string]string{"too many": strings.Repeat(`"`+stew+`", `, 100) + `"` + stew + `"`, "null": "null"} {
		if code := at(c.ask("plan", `"replaced_variants": [`+ids+`], `+twoMeal, 400), "error", "code"); code != "invalid_request" {
			t.Errorf("%s: %v", name, code)
		}
	}
}

// Dan, who can't have nuts, joins while the model works, and Ioana was left out by name (#128).
func TestWhoJoinsDuringPlanningIsChecked(t *testing.T) {
	t.Parallel()
	nuts := ingredient("Migdale", "nuts")
	for name, who := range map[string]string{"left out": `"left_out": ["%[2]s"]`, "eaters": `"eaters": ["%[1]s"]`} {
		started, may := make(chan struct{}, 1), make(chan struct{})
		c := newPlanners(t, slowly(started, may, planOf("2026-10-31", newMeal("lunch", "Omletă", spinach), newMeal("dinner", "Prăjitură", nuts))),
			planOf("2026-11-01", newMeal("lunch", "Prăjitură", nuts), newMeal("dinner", "Orez", spinach)))
		who = fmt.Sprintf(who, c.anaID, c.ioanaID)
		answer := make(chan map[string]any)
		go func() { answer <- c.ask("plan", who+", "+twoMeal, 200) }()
		<-started
		c.has(name, c.asked(), "Servings per meal: 1")
		c.exec(`insert into public.member (household_id, user_id, role, allergies, portion) values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + c.danID + `', 'member', '{nuts}', 1.25)`)
		close(may)
		got := <-answer
		c.is(name+": eaters", at(got, "eaters"), `["`+c.anaID+`", "`+c.danID+`"]`)
		c.is(name+": dinner", at(got, "meals", 0, "kept"), `"allergy"`)
		c.is(name+": why", at(got, "meals", 0, "checks", 0, "user_id"), `"`+c.danID+`"`)
		c.is(name+": lunch", at(got, "meals", 1, "planned"), `true`)
		if e := c.entry("2026-10-31", "lunch"); !strings.HasSuffix(e, " {"+c.ioanaID+"}") {
			t.Errorf("%s: %s", name, e)
		}
		c.is(name+": to cook", at(c.want("GET", "/v1/plan?from=2026-10-31", c.ana, "", 200), "meals", 0, "to_cook"), "3")
		// He counts from the start in the next one. Ioana's allergies still don't.
		got = c.ask("plan", `"left_out": ["`+c.ioanaID+`"], `+strings.ReplaceAll(twoMeal, "2026-10-31", "2026-11-01"), 200)
		c.has(name, c.asked(), "Servings per meal: 3") // 2¼
		c.is(name+": again", at(got, "meals", 1, "kept"), `"allergy"`)
	}
}

func TestPlanLeavesOutWhatBreaksAnAllergy(t *testing.T) {
	t.Parallel()
	nuts := ingredient("Migdale", "nuts")
	c := newPlanners(t, planOf("2026-10-31", newMeal("lunch", "Omletă", spinach), newMeal("dinner", "Prăjitură", nuts)),
		planOf("2026-11-01", newMeal("lunch", "Prăjitură", nuts)))
	got := c.ask("plan", twoMeal, 200)
	c.is("lunch", at(got, "meals", 1, "planned"), `true`)
	c.is("dinner", at(got, "meals", 0, "kept"), `"allergy"`)
	c.is("title", at(got, "meals", 0, "title"), `"Prăjitură"`)
	c.is("why", at(got, "meals", 0, "checks"), `[{"user_id": "`+c.ioanaID+`", "unchecked": [],
		"conflicts": [{"allergy": "nuts", "allergen": "nuts", "ingredient": 0, "step": null, "text": "Migdale"}]}]`)
	if e := c.entry("2026-10-31", "dinner"); e != "null" {
		t.Errorf("dinner: %s", e)
	}
	got = c.ask("plan", `"meals": [{"planned_on": "2026-11-01", "meal": "lunch", "replaces": null}]`, 200)
	c.is("nothing is left", at(got, "meals", 0, "kept"), `"allergy"`)
	if n := c.sql(`select count(*)::text from public.recipe where title = 'Prăjitură'`); n != "0" {
		t.Error("its recipe was saved")
	}
}

// The AI leaves out Friday's lunch twice. The other one is saved, and the lunch that was there stays (#152).
func TestPlanSavesTheRestWhenAMealIsLeftOut(t *testing.T) {
	t.Parallel()
	c := newPlanners(t, planOf("2026-10-31", newMeal("lunch", "Omletă", spinach)), planOf("2026-10-31", newMeal("lunch", "Pilaf", spinach)))
	before := c.entry("2026-10-30", "lunch")
	got := c.ask("plan", `"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "`+anasLunch+`"},
		{"planned_on": "2026-10-31", "meal": "lunch", "replaces": null}]`, 200)
	c.is("Friday", at(got, "meals", 0, "planned"), `false`)
	c.is("why", at(got, "meals", 0, "kept"), `"failed"`)
	c.is("Saturday", at(got, "meals", 1, "planned"), `true`)
	if e := c.entry("2026-10-30", "lunch"); e != before || e == "null" {
		t.Errorf("Friday: %s, was %s", e, before)
	}
	if title := c.sql(`select r.title from public.meal_plan_entry e join public.recipe_variant v on v.id = e.recipe_variant_id
		join public.recipe r on r.id = v.recipe_id where e.planned_on = '2026-10-31'`); title != "Omletă" {
		t.Errorf("planned %s, want only the first lunch", title)
	}
	c.has("the second request", c.asked(), "- Friday 2026-10-30: lunch\n", "2026-10-31 lunch: Omletă\n")
	if n := len(c.fake.Requests()); n != 2 {
		t.Errorf("%d requests to the AI", n)
	}
}

// While the AI plans, the stew gets a version in which nobody knows what became of the nuts. It is planned, with a warning.
func TestPlanWarnsOfWhatMayBreakAnAllergy(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newPlanners(t, slowly(started, may, planOf("2026-10-31", oldMeal("lunch", "r1"), newMeal("dinner", "Omletă", spinach))))
	answer := make(chan map[string]any)
	go func() { answer <- c.ask("plan", twoMeal, 200) }()
	<-started
	c.exec(`update public.recipe_version set content = content || '{"unsure_allergens": ["nuts"]}' where recipe_variant_id = '` + stew + `'`)
	close(may)
	got := <-answer
	c.is("dinner", at(got, "meals", 0, "planned"), "true")
	c.is("lunch", at(got, "meals", 1, "planned"), "true")
	c.has("the warning", mustJSON(at(got, "meals", 1, "checks")), `"unchecked":["nuts"]`)
	if e := c.entry("2026-10-31", "lunch"); !strings.HasPrefix(e, stew) {
		t.Errorf("lunch: %s", e)
	}
}

func TestPlanKeepsWhatOthersChanged(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newPlanners(t, slowly(started, may, planOf("2026-10-31", oldMeal("lunch", "r1"), newMeal("dinner", "Omletă", spinach))))
	// Before: another entry than the phone shows, an entry it doesn't know of, and one that is cooked. None is paid for.
	got := c.ask("plan", `"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "`+nowhere+`"},
		{"planned_on": "2026-10-30", "meal": "dinner", "replaces": "`+dinner+`"}, {"planned_on": "2026-10-30", "meal": "snack", "replaces": "`+nowhere+`"}]`, 200)
	c.is("another entry", at(got, "meals", 0, "kept"), `"changed"`)
	c.is("cooked", at(got, "meals", 1, "kept"), `"cooked"`)
	c.is("deleted", at(got, "meals", 2, "kept"), `"changed"`)
	if n := len(c.fake.Requests()); n != 0 {
		t.Error("the AI was asked for meals that stay")
	}

	// During: someone plans dinner, and deletes the recipe for lunch.
	answer := make(chan map[string]any)
	go func() { answer <- c.ask("plan", twoMeal, 200) }()
	<-started
	c.want("POST", "/v1/plan", c.ioana, `{"meals": [{"planned_on": "2026-10-31", "meal": "dinner", "replaces": null, "variant_id": "`+cake+`"}]}`, 200)
	c.want("DELETE", "/v1/recipes/aaaaaaaa-0000-0000-0000-0000000000f5", c.ioana, "", 204)
	close(may)
	got = <-answer
	c.is("dinner", at(got, "meals", 0, "kept"), `"changed"`)
	c.is("lunch", at(got, "meals", 1, "kept"), `"changed"`)
	c.is("no checks of what stayed", at(got, "meals", 0, "checks"), `[]`)
	if e := c.entry("2026-10-31", "dinner"); e != cake {
		t.Errorf("dinner: %q", e)
	}
}

func TestReadList(t *testing.T) {
	t.Parallel()
	item := func(name string, isFood bool, rest map[string]any) map[string]any {
		one := map[string]any{"name": name, "is_food": isFood, "action": "add", "quantity": 2, "unit": "l", "level": nil, "expires_on": nil, "expiry_estimated": false}
		for k, v := range rest {
			one[k] = v
		}
		return one
	}
	list := func(items ...map[string]any) aitest.Reply {
		items = append([]map[string]any{}, items...) // [], not null
		return answers(map[string]any{"items": items})
	}
	c := newCooks(t, list(item("lapte", true, nil), item("Detergent", false, nil)), list(), list(item("lapte", true, nil)))
	got := c.ask("list", `"text": "2 l lapte si detergent", "shopping": true`, 200)
	c.is("matched", at(got, "items", 0, "product"), `{"id": "`+milk+`", "name": "Lapte", "default_unit": "l", "score": 1}`)
	c.is("food", at(got, "items", 0, "is_food"), `true`)
	c.is("not food", at(got, "items", 1, "is_food"), `false`)
	c.is("not in the catalogue", at(got, "items", 1, "product"), `null`)
	c.has("prompt", c.asked(), "2 l lapte si detergent")
	if text := strings.ToLower(mustJSON(got)); strings.Contains(text, "meta") || strings.Contains(text, "model") {
		t.Error("the answer names the provider")
	}
	c.is("nothing in it", c.ask("list", `"text": "`+strings.Repeat("ș", 4000)+`"`, 200), `{"items": []}`)

	c.exec(`alter function public.match_products(text[]) rename to match_products_away`)
	got = c.ask("list", `"text": "lapte"`, 200)
	c.is("without the catalogue", at(got, "items", 0, "product"), `null`)
}

// patient is a recorder that takes a deadline.
type patient struct{ *httptest.ResponseRecorder }

func (patient) SetWriteDeadline(time.Time) error { return nil }

// A save that the database refuses for a moment isn't a reason to pay again.
func TestSavingIsTriedAgain(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	tries := 0
	work := func(context.Context, member) (save, error) {
		return func(context.Context, db.Tx, member) (any, error) {
			if tries++; tries == 1 {
				return nil, unavailable
			}
			return "done", nil
		}, nil
	}
	mux := http.NewServeMux()
	mux.Handle("POST /", c.inside.answer(c.inside.needsUser(func(w http.ResponseWriter, r *http.Request, s auth.Session) error {
		return c.inside.askAI(w, r, s, testdb.UUID(t, c.id()), "x", work)
	}), aiWait))
	r := httptest.NewRequest("POST", "/", nil)
	r.Header.Set("Authorization", "Bearer "+c.ana)
	w := &patient{httptest.NewRecorder()}
	mux.ServeHTTP(w, r)
	if w.Code != 200 || strings.TrimSpace(w.Body.String()) != `"done"` || tries != 2 {
		t.Errorf("%d %s after %d tries", w.Code, w.Body, tries)
	}
}
