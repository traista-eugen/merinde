package api

import (
	"encoding/json"
	"strings"
	"sync"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
)

// twoSteps are the times of dish(): 10 minutes of work, then 20 on its own.
const twoSteps = `{"total_minutes": 30, "hands_on_minutes": 10, "steps": [
	{"name": "Pas 1", "minutes": 10, "hands_off": false, "during": null, "uses": [1], "cook_through": false},
	{"name": "Pas 2", "minutes": 20, "hands_off": true, "during": null, "uses": [1], "cook_through": false}]}`

// onlyTimes is the answer to "Add step times" for two steps.
func onlyTimes(name string) aitest.Reply {
	one := func(name string, minutes int, handsOff bool) map[string]any {
		return map[string]any{"name": name, "minutes": minutes, "hands_off": handsOff, "during": nil, "uses": []int{2, 9}, "cook_through": handsOff}
	}
	return answers(map[string]any{"steps": []any{one(name, 15, false), one("Fierbere", 25, true)}})
}

func withSoup(t *testing.T, replies ...aitest.Reply) *cooks {
	c := newCooks(t, replies...)
	c.addSoup()
	return c
}

// addSoup gives Ana's recipe a version 3 from before there were step times.
func (c *cooks) addSoup() {
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content, created_by) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 3, '` + soup + `', '` + c.anaID + `')`)
}

const soupNow = `"variant_id": "` + original + `", "version": 3`

// Whatever saves a version saves its times, and the texts of the steps stay what they were.
func TestEverySaveKeepsTheTimes(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(pie), answers(edited), answers(varied), planOf("2026-10-31", newMeal("lunch", "Omletă", spinach)))
	check := func(what string, version any) {
		t.Helper()
		c.is(what, at(version, "times"), twoSteps)
		c.is(what+": the steps", at(version, "content", "steps"), `["Amestecă.", "Coace."]`)
		c.is(what+": the total for older apps", at(version, "content", "total_minutes"), `30`)
	}
	made := c.ask("recipes", `"request": "x"`, 200)
	check("a new recipe", at(made, "recipe", "variants", 0, "current"))
	variant := at(made, "recipe", "variants", 0, "id").(string)
	first := at(made, "recipe", "variants", 0, "current", "id").(string)
	check("a change", at(c.ask("edits", `"variant_id": "`+variant+`", "version": 1, "change": "x"`, 200), "version"))
	c.has("the prompt", c.asked(), `"name":"Pas 2","minutes":20,"hands_off":true`)
	check("a variant", at(c.ask("variants", `"variant_id": "`+variant+`", "version": 2, "request": "x"`, 200), "variant", "current"))

	versions := c.want("GET", "/v1/variants/"+variant+"/versions", c.ioana, "", 200)
	check("the history", at(versions, "versions", 1))
	undone := c.want("POST", "/v1/variants/"+variant+"/versions", c.ioana, `{"restore": "`+first+`", "current": "`+at(versions, "versions", 0, "id").(string)+`"}`, 200)
	c.is("undo makes a version", at(undone, "number"), `3`)
	check("undo", undone)

	planned := c.ask("plan", `"meals": [{"planned_on": "2026-10-31", "meal": "lunch", "replaces": null}]`, 200)
	list := c.want("GET", "/v1/recipes", c.ana, "", 200)
	found := false
	for _, r := range at(list, "recipes").([]any) {
		if at(r, "variants", 0, "id") == at(planned, "meals", 0, "variant_id") {
			found = true
			check("a new recipe in a plan", at(r, "variants", 0, "current"))
		}
	}
	if !found {
		t.Error("the planned recipe isn't in the list")
	}
	c.is("an older recipe has none", at(list, "recipes", 0, "variants", 0, "current", "times"), `null`)
}

// The draft of a recipe that isn't saved shows them too. The allergen is only in a step, where the check finds it.
func TestADraftHasTimes(t *testing.T) {
	t.Parallel()
	c := newCooks(t, answers(dish(map[string]any{"title": "Salată", "cover": 2, "steps": timed("Taie spanacul.", "Presară nuci.")}, spinach)))
	got := c.ask("recipes", `"request": "x"`, 200)
	c.is("saved", at(got, "saved"), `false`)
	c.is("times", at(got, "draft", "times"), twoSteps)
	c.is("the check", at(got, "checks", 0, "conflicts"), `[{"allergy": "nuts", "allergen": "nuts", "ingredient": null, "step": 1, "text": "Presară nuci."}]`)
}

func TestAddStepTimes(t *testing.T) {
	t.Parallel()
	c := withSoup(t, onlyTimes("Tăiere"))
	c.exec(`update public.member set allergies = '{lactate}' where user_id = '` + c.ioanaID + `'`)
	before := at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants", 0, "current").(map[string]any)
	c.is("at first", before["times"], `null`)
	stored := c.sql(`select to_jsonb(v) - 'step_times' from public.recipe_version v where version = 3`)

	// Ioana asks, for a version that Ana made.
	id := `"request_id": "` + c.id() + `", `
	body := c.body(id + soupNow)
	got := c.want("POST", "/v1/ai/step-times", c.ioana, body, 200)
	times := `{"total_minutes": 40, "hands_on_minutes": 15, "steps": [
		{"name": "Tăiere", "minutes": 15, "hands_off": false, "during": null, "uses": [2], "cook_through": false},
		{"name": "Fierbere", "minutes": 25, "hands_off": true, "during": null, "uses": [2], "cook_through": true}]}`
	c.is("times", at(got, "version", "times"), times)
	// It is the same version in everything else, its allergy check too: that reads the steps as before.
	before["times"] = at(got, "version", "times")
	c.is("the version", at(got, "version"), mustJSON(before))
	c.is("the check", at(got, "version", "checks", 0, "conflicts", 0, "step"), `1`)
	c.is("in the list", at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants", 0, "current"), mustJSON(at(got, "version")))
	if now := c.sql(`select to_jsonb(v) - 'step_times' from public.recipe_version v where version = 3`); now != stored {
		t.Errorf("the version changed:\n%s\n%s", stored, now)
	}
	if n := c.sql(`select max(version)::text from public.recipe_version where recipe_variant_id = '` + original + `'`); n != "3" {
		t.Errorf("version %s was made", n)
	}
	c.has("prompt", c.asked(), "Fierbe morcovii.", "Morcovi", "Servings: 4")
	for _, private := range []string{"lactate", "Ana", "Lapte"} {
		if strings.Contains(c.asked(), private) {
			t.Errorf("the AI was told %q, which it doesn't need", private)
		}
	}

	// The answer got lost, and later someone taps on a phone that hasn't heard: neither is paid for.
	c.is("again", c.want("POST", "/v1/ai/step-times", c.ioana, body, 200), mustJSON(got))
	c.is("another tap", c.ask("step-times", soupNow, 200), mustJSON(got))
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
}

func TestTwoPeopleAddStepTimes(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 2), make(chan struct{})
	c := withSoup(t, slowly(started, may, onlyTimes("Una")), slowly(started, may, onlyTimes("Alta")))
	got := make([]string, 2)
	var all sync.WaitGroup
	for i, token := range []string{c.ana, c.ioana} {
		body := c.body(soupNow)
		all.Go(func() { got[i] = mustJSON(c.want("POST", "/v1/ai/step-times", token, body, 200)) })
	}
	<-started
	<-started
	close(may)
	all.Wait()
	if got[0] != got[1] || !strings.Contains(got[0], `"minutes":15`) {
		t.Errorf("different answers:\n%s\n%s", got[0], got[1])
	}
	c.is("what is saved", at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants", 0, "current"), string(partOf(got[0], "version")))
}

func partOf(answer, key string) json.RawMessage {
	var parts map[string]json.RawMessage
	_ = json.Unmarshal([]byte(answer), &parts)
	return parts[key]
}

// Someone changes the recipe while the AI thinks about its times. They belong to the version they were asked for.
func TestStepTimesForAVersionThatIsOldByNow(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := withSoup(t, slowly(started, may, onlyTimes("Tăiere")))
	answer := make(chan map[string]any)
	go func() { answer <- c.ask("step-times", soupNow, 200) }()
	<-started
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content) values
		('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', '` + original + `', 4, '{"servings": 2, "steps": ["Gata."]}')`)
	close(may)
	c.is("the version", at(<-answer, "version", "number"), `3`)
	if got := c.sql(`select string_agg((step_times is not null)::text, ' ' order by version) from public.recipe_version where recipe_variant_id = '` + original + `'`); got != "false false true false" {
		t.Errorf("times: %s", got)
	}
}

func TestStepTimesThatCantBeAdded(t *testing.T) {
	t.Parallel()
	c := withSoup(t)
	before := c.everythingBut("ai_request")
	c.refused("POST", "/v1/ai/step-times", c.bogdan, c.body(soupNow), 404, "gone")
	c.is("not the newest", at(c.ask("step-times", strings.Replace(soupNow, "3", "2", 1), 409), "error", "code"), `"changed"`)
	c.is("no variant", at(c.ask("step-times", strings.Replace(soupNow, original, nowhere, 1), 404), "error", "code"), `"gone"`)
	for _, bad := range []string{`"version": 3`, `"variant_id": "` + original + `"`, soupNow + `, "request_id": "1"`} {
		c.is(bad, at(c.ask("step-times", bad, 400), "error", "code"), `"invalid_request"`)
	}
	c.is("a recipe without steps", at(c.ask("step-times", `"variant_id": "`+noEggs+`", "version": 1`, 400), "error", "code"), `"invalid_request"`)
	if n := len(c.fake.Requests()); n != 0 {
		t.Errorf("%d requests were paid for", n)
	}

	// Times that can't be: the recipe stays without, and the same tap can be tried again.
	short := answers(map[string]any{"steps": timed("x")})
	c.fake.Add(short, short)
	body := `"request_id": "` + c.id() + `", ` + soupNow
	c.is("nonsense", at(c.ask("step-times", body, 502), "error", "code"), `"invalid_output"`)
	if c.everythingBut("ai_request") != before {
		t.Error("something was saved")
	}
	c.fake.Add(onlyTimes("Tăiere"))
	c.is("then", at(c.ask("step-times", body, 200), "version", "times", "total_minutes"), `40`)
}

// A time that this program can't read is no time, not an error.
func TestStoredTimesFromElsewhere(t *testing.T) {
	t.Parallel()
	c := withSoup(t)
	c.exec(`update public.recipe_version set step_times = '["5", "6"]' where version = 3`)
	c.is("times", at(c.want("GET", "/v1/recipes", c.ana, "", 200), "recipes", 0, "variants", 0, "current", "times"), `null`)
}
