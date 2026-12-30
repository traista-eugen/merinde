package api

import (
	"context"
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
)

// Separate food that the AI plans (#133). Ioana can't have nuts or lactose.

func grouped(meal, group string, kind map[string]any) map[string]any {
	d := map[string]any{"meal": meal, "group": group, "uses_pantry": []string{}}
	for key, value := range kind {
		d[key] = value
	}
	return d
}

func freshDish(title string, ingredients ...map[string]any) map[string]any {
	return map[string]any{"recipe": dish(map[string]any{"title": title, "cover": 2}, ingredients...)}
}

func reuse(ref string) map[string]any { return map[string]any{"saved_recipe_ref": ref} }

func toChange(what string) map[string]any { return map[string]any{"change_saved": what} }

// next is a dish made from another, whose ingredients say which of that one they are.
func next(name string, removed []string, ingredients ...map[string]any) map[string]any {
	return dish(map[string]any{"variant_name": name, "change_note": "Altfel", "removed": append([]string{}, removed...)}, ingredients...)
}

func from(ref string, in map[string]any) map[string]any {
	in["from_ref"] = ref
	return in
}

// counted are how many recipes, variants and dishes the household has.
func (c *cooks) counted() string {
	return c.sql(`select concat_ws(' ', (select count(*) from public.recipe where household_id = '` + acasa + `'),
		(select count(*) from public.recipe_variant where household_id = '` + acasa + `'),
		(select string_agg(id::text, ',' order by id) from public.meal_plan_entry where household_id = '` + acasa + `'))`)
}

// newBakers have a cake whose nuts have their tag, as in every recipe the server saves.
func newBakers(t *testing.T, replies ...aitest.Reply) *cooks {
	c := newPlanners(t, replies...)
	c.exec(`update public.recipe_version set content = '{"servings": 4, "ingredients": [{"name": "Nuci", "allergens": ["nuts"]}], "steps": []}'
		where recipe_variant_id = '` + cake + `'`)
	return c
}

const apart = `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": ["%s"], "request": "fără carne"}]}]`

func (c *cooks) ioanaApart() string { return fmt.Sprintf(apart, c.ioanaID) }

func TestPlanSeparateFoodWithAI(t *testing.T) {
	t.Parallel()
	c := newPlanners(t,
		// A new recipe and its change, in one answer.
		planOf("2026-11-01", grouped("dinner", "g1", freshDish("Tocană", ingredient("Nuci", "nuts"), spinach)),
			grouped("dinner", "g2", map[string]any{"shared_changed": next("Fără nuci", []string{"i1"}, from("i2", ingredient("Spanac")))})),
		// A saved one, and its change in a second.
		planOf("2026-11-01", grouped("dinner", "g1", reuse("r2")), grouped("dinner", "g2", toChange("Fără nuci"))),
		answers(next("Fără ouă", []string{"i1"}, ingredient("Semințe de floarea-soarelui"))),
	)
	first := `"request_id": "` + c.id() + `", ` + c.ioanaApart()
	got := c.ask("plan", first, 200)
	c.is("planned", at(got, "meals", 0, "planned"), "true")
	c.has("prompt", c.asked(), `dinner: shared dish for g1; own dish for g2 (wish: "fără carne")`)
	now := c.dinner(c.ana)
	c.is("two dishes", float64(len(now)), "2")
	for i, who := range []string{c.anaID, c.ioanaID} {
		c.is("eats", at(now, i, "eaters"), `["`+who+`"]`)
		c.is("nobody chose servings", at(now, i, "servings"), "null")
		c.is("to cook", at(now, i, "to_cook"), "1")
		for _, field := range []string{"id", "variant_id", "eaters", "dish"} {
			c.is("the answer's "+field, at(got, "meals", 0, "dishes", i, field), mustJSON(at(now, i, field)))
		}
	}
	c.is("the shared one", at(got, "meals", 0, "id"), mustJSON(at(now, 0, "id")))
	c.is("nobody to warn on it", at(got, "meals", 0, "checks"), "[]")
	c.is("title", at(got, "meals", 0, "dishes", 1, "title"), `"Tocană (Fără nuci)"`)
	c.is("checked for Ioana", at(got, "meals", 0, "dishes", 1, "checks"), `[{"user_id": "`+c.ioanaID+`", "conflicts": [], "unchecked": []}]`)
	if n := c.sql(`select count(*)::text || ' ' || count(distinct recipe_id) from public.recipe_variant v
		join public.meal_plan_entry e on e.recipe_variant_id = v.id where e.planned_on = '2026-11-01'`); n != "2 1" {
		t.Errorf("variants and recipes: %s", n)
	}

	second := `"request_id": "` + c.id() + `", ` + strings.Replace(c.ioanaApart(), `"replaces": null`, `"replaces": `+mustJSON(idsIn(now)), 1)
	got = c.ask("plan", second, 200)
	c.is("the cake", at(got, "meals", 0, "dishes", 0, "variant_id"), `"`+cake+`"`)
	c.is("a variant of it", at(got, "meals", 0, "dishes", 1, "title"), `"Tort (Fără ouă)"`)
	c.has("the second request", c.asked(), `Recipe: Tort (variant "Original")`, "Wanted: Fără nuci", "Their wish: fără carne", "Member 2: diets: vegetarian; allergic to: nuts")
	if name := c.sql(`select r.title from public.recipe r join public.recipe_variant v on v.recipe_id = r.id
		where v.id = '` + at(c.dinner(c.ana), 1, "variant_id").(string) + `'`); name != "Tort" {
		t.Errorf("a variant of %s", name)
	}
	// An answer that got lost is given again, and neither request is paid twice.
	c.is("again", c.ask("plan", second, 200), mustJSON(got))
	if n := len(c.fake.Requests()); n != 3 {
		t.Errorf("%d requests to the AI", n)
	}
}

// Nothing of a meal is saved when one of its dishes can't be. The other meals are, and nothing is paid twice.
func TestASeparateMealIsPlannedWholeOrNotAtAll(t *testing.T) {
	t.Parallel()
	good := answers(next("Fără nuci", []string{"i1"}, ingredient("Mere")))
	change := grouped("dinner", "g3", toChange("Fără nuci"))
	soup := grouped("dinner", "g2", freshDish("Supă", ingredient("Amestec de casă", "nuts"), spinach))
	for name, x := range map[string]struct {
		dinner   []map[string]any
		then     []aitest.Reply
		kept     string
		title    string // of the dish that is in the way
		requests int
	}{
		"the second request fails": {[]map[string]any{grouped("dinner", "g2", reuse("r2")), change}, []aitest.Reply{aitest.Status(500, "{}")}, "failed", "", 2},
		"a recipe it wasn't shown": {[]map[string]any{grouped("dinner", "g2", reuse("r9")), change}, nil, "failed", "", 1},
		"a dish is missing":        {[]map[string]any{grouped("dinner", "g2", reuse("r2"))}, nil, "failed", "", 1},
		"the second one breaks an allergy": {[]map[string]any{grouped("dinner", "g2", reuse("r2")), change},
			[]aitest.Reply{answers(next("Cu alune", []string{"i1"}, ingredient("Alune de pădure", "nuts")))}, "allergy", "Tort (Cu alune)", 2},
		"the second one leaves out a tag": {[]map[string]any{grouped("dinner", "g2", reuse("r2")), change},
			[]aitest.Reply{answers(next("La fel", nil, from("i1", ingredient("Miez"))))}, "allergy", "Tort (La fel)", 2},
		"a tag is left out":                      {[]map[string]any{soup, grouped("dinner", "g3", map[string]any{"shared_changed": next("Mai ușoară", nil, from("i1", ingredient("Condiment")))})}, nil, "allergy", "Supă (Mai ușoară)", 1},
		"an ingredient goes away without a word": {[]map[string]any{soup, grouped("dinner", "g3", map[string]any{"shared_changed": next("Simplă", nil, from("i2", ingredient("Spanac")))})}, nil, "allergy", "Supă (Simplă)", 1},
		"a new one breaks an allergy":            {[]map[string]any{soup, grouped("dinner", "g3", freshDish("Tartă", ingredient("Unt", "milk")))}, nil, "allergy", "Tartă", 1},
		"a title of spaces":                      {[]map[string]any{soup, grouped("dinner", "g3", freshDish("  ", spinach))}, nil, "failed", "", 1},
		"a variant's name of spaces":             {[]map[string]any{grouped("dinner", "g2", reuse("r2")), change}, []aitest.Reply{answers(next("  ", []string{"i1"}, ingredient("Mere")))}, "failed", "", 2},
		"all is well":                            {[]map[string]any{grouped("dinner", "g2", reuse("r2")), change}, []aitest.Reply{good}, "", "", 2},
	} {
		t.Run(name, func(t *testing.T) {
			c := newBakers(t, append([]aitest.Reply{planOf("2026-11-01", append(x.dinner, grouped("lunch", "g1", freshDish("Orez", spinach)))...)}, x.then...)...)
			before := c.counted()
			id := `"request_id": "` + c.id() + `", `
			asks := id + strings.TrimSuffix(c.ioanaApart(), "]") + `, {"planned_on": "2026-11-01", "meal": "lunch", "replaces": null}]`
			got := c.ask("plan", asks, 200)
			c.is(name+": lunch", at(got, "meals", 1, "planned"), "true")
			if x.kept == "" {
				c.is(name, at(got, "meals", 0, "planned"), "true")
				return
			}
			c.is(name, at(got, "meals", 0, "kept"), `"`+x.kept+`"`)
			c.is(name, at(got, "meals", 0, "planned"), "false")
			c.is(name, at(got, "meals", 0, "id"), "null")
			if x.title != "" {
				c.is(name+": title", at(got, "meals", 0, "title"), `"`+x.title+`"`)
				if !strings.Contains(mustJSON(at(got, "meals", 0, "checks")), "nuts") && !strings.Contains(mustJSON(at(got, "meals", 0, "checks")), "lactose") {
					t.Errorf("%s: it doesn't say why: %s", name, mustJSON(at(got, "meals", 0, "checks")))
				}
			}
			c.exec(`delete from public.recipe where title = 'Orez' and household_id = '` + acasa + `';
			delete from public.meal_plan_entry where planned_on = '2026-11-01' and meal = 'lunch' and household_id = '` + acasa + `'`)
			if now := c.counted(); now != before {
				t.Errorf("%s: something was saved: %s, before %s", name, now, before)
			}
			c.is(name+": again", c.ask("plan", asks, 200), mustJSON(got))
			if n := len(c.fake.Requests()); n != x.requests {
				t.Errorf("%s: %d requests to the AI, want %d", name, n, x.requests)
			}
		})
	}
}

// The lunch that everyone shares is in the same request as a dinner with separate food, and the model gets it wrong. It
// costs neither the dinner nor the answer.
func TestAnOrdinaryMealThatIsMissing(t *testing.T) {
	t.Parallel()
	for name, lunch := range map[string][]map[string]any{
		"for another group":         {grouped("lunch", "g2", freshDish("Orez", spinach))},
		"left out":                  nil,
		"a recipe it wasn't shown":  {grouped("lunch", "g1", reuse("r9"))},
		"a change of nothing":       {grouped("lunch", "g1", toChange("Altfel"))},
		"a shared one that changed": {grouped("lunch", "g1", map[string]any{"shared_changed": next("Altfel", nil, spinach)})},
	} {
		t.Run(name, func(t *testing.T) {
			c := newPlanners(t, planOf("2026-11-01", append(lunch, grouped("dinner", "g2", freshDish("Mere", ingredient("Mere"))),
				grouped("dinner", "g3", freshDish("Pere", ingredient("Pere"))))...))
			body := `"request_id": "` + c.id() + `", ` + strings.TrimSuffix(c.ioanaApart(), "]") + `, {"planned_on": "2026-11-01", "meal": "lunch", "replaces": null}]`
			got := c.ask("plan", body, 200)
			c.is(name+": dinner", at(got, "meals", 0, "planned"), "true")
			c.is(name+": dinner's dishes", float64(len(c.dinner(c.ana))), "2")
			c.is(name, at(got, "meals", 1), `{"planned_on": "2026-11-01", "meal": "lunch", "planned": false, "kept": "failed", "id": null, "variant_id": null, "title": null, "checks": []}`)
			c.is(name+": again", c.ask("plan", body, 200), mustJSON(got))
			if n := len(c.fake.Requests()); n != 1 {
				t.Errorf("%s: %d requests to the AI", name, n)
			}
			if n := c.sql(`select count(*)::text from public.recipe where title = 'Orez'`); n != "0" {
				t.Errorf("%s: its recipe was saved", name)
			}
		})
	}
}

// What someone else does while the model works.
func TestSeparateFoodWhileOthersAreBusy(t *testing.T) {
	t.Parallel()
	joins := func(c *cooks) {
		c.exec(`insert into public.member (household_id, user_id, role, allergies) values ('` + acasa + `', '` + c.danID + `', 'member', '{nuts}')`)
	}
	leaves := func(who func(*cooks) string) func(*cooks) {
		return func(c *cooks) { c.exec(`delete from public.member where user_id = '` + who(c) + `'`) }
	}
	for name, x := range map[string]struct {
		meanwhile func(*cooks)
		nuts      bool // in the shared dish
		kept      string
		eaters    func(*cooks) [][]string // of each dish that is planned
	}{
		"nothing": {func(*cooks) {}, true, "", func(c *cooks) [][]string { return [][]string{{c.anaID}, {c.ioanaID}} }},
		"Ana can't have nuts any more": {func(c *cooks) {
			c.exec(`update public.member set allergies = '{nuts}' where user_id = '` + c.anaID + `'`)
		}, true, "allergy", nil},
		"Ioana can't have apples any more": {func(c *cooks) {
			c.exec(`update public.member set allergies = '{nuts, mere}' where user_id = '` + c.ioanaID + `'`)
		}, true, "allergy", nil},
		"Dan joins, who can't have nuts": {joins, true, "allergy", nil},
		"Dan joins, and there are none":  {joins, false, "", func(c *cooks) [][]string { return [][]string{{c.anaID, c.danID}, {c.ioanaID}} }},
		"Ioana leaves":                   {leaves(func(c *cooks) string { return c.ioanaID }), true, "", func(c *cooks) [][]string { return [][]string{{c.anaID}} }},
		"someone plans that dinner": {func(c *cooks) {
			c.want("POST", "/v1/plan", c.ioana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+stew+`"}]}`, 200)
		}, true, "changed", nil},
		"the saved recipe is deleted": {func(c *cooks) {
			c.want("DELETE", "/v1/recipes/aaaaaaaa-0000-0000-0000-0000000000f6", c.ioana, "", 204)
		}, true, "changed", nil},
	} {
		t.Run(name, func(t *testing.T) {
			started, may := make(chan struct{}, 1), make(chan struct{})
			shared, change := grouped("dinner", "g1", reuse("r2")), toChange("Fără nuci")
			then := slowly(started, may, answers(next("Cu mere", []string{"i1"}, ingredient("Mere"))))
			replies := []aitest.Reply{planOf("2026-11-01", shared, grouped("dinner", "g2", change)), then}
			if !x.nuts {
				replies = []aitest.Reply{slowly(started, may, planOf("2026-11-01", grouped("dinner", "g1", freshDish("Orez", spinach)),
					grouped("dinner", "g2", map[string]any{"shared_changed": next("Cu mere", []string{"i1"}, ingredient("Mere"))})))}
			}
			c := newPlanners(t, replies...)
			answer := make(chan map[string]any)
			go func() { answer <- c.ask("plan", c.ioanaApart(), 200) }()
			<-started
			x.meanwhile(c)
			before := c.counted()
			close(may)
			got := <-answer
			if x.kept != "" {
				c.is(name, at(got, "meals", 0, "kept"), `"`+x.kept+`"`)
				if now := c.counted(); now != before {
					t.Errorf("%s: something was saved: %s, before %s", name, now, before)
				}
				return
			}
			c.is(name, at(got, "meals", 0, "planned"), "true")
			now := c.dinner(c.ana)
			for i, want := range x.eaters(c) {
				c.is(name+": the answer", at(got, "meals", 0, "dishes", i, "eaters"), mustJSON(want))
				if i < len(now) && at(now, i, "eaters") != nil && !slices.Equal(listOf(at(now, i, "eaters")), want) {
					t.Errorf("%s: dish %d is for %s", name, i, mustJSON(now))
				}
			}
			if len(now) != len(x.eaters(c)) {
				t.Errorf("%s: %s", name, mustJSON(now))
			}
			if n := c.sql(`select count(*)::text from public.recipe_version where change_note = 'Altfel'`); n != fmt.Sprint(len(now)-1) {
				t.Errorf("%s: %s changed dishes were saved", name, n)
			}
		})
	}

	// Ana, the only one on the shared dish, leaves: Ioana's is the shared one now, and still the change of a recipe that is there.
	started, may := make(chan struct{}, 1), make(chan struct{})
	c := newPlanners(t, planOf("2026-11-01", grouped("dinner", "g1", reuse("r2")), grouped("dinner", "g2", toChange("Fără nuci"))),
		slowly(started, may, answers(next("Cu mere", []string{"i1"}, ingredient("Mere")))))
	answer := make(chan map[string]any)
	go func() {
		answer <- c.want("POST", "/v1/ai/plan", c.ioana, c.body(strings.ReplaceAll(c.ioanaApart(), "2026-10-31", "2026-11-01")), 200)
	}()
	<-started
	c.exec(`delete from public.member where user_id = '` + c.anaID + `'`)
	close(may)
	got := <-answer
	c.is("one dish", float64(len(at(got, "meals", 0, "dishes").([]any))), "1")
	c.is("the shared one", at(got, "meals", 0, "dishes", 0, "dish"), "0")
	c.is("hers", at(got, "meals", 0, "dishes", 0, "title"), `"Tort (Cu mere)"`)

	// The same with new recipes: the one that was for Ana isn't kept for nobody, unless Ioana's is a change of it.
	for name, x := range map[string]struct {
		own    map[string]any
		titles string
	}{
		"her own":     {freshDish("Pere", ingredient("Pere")), "Pere"},
		"a change":    {map[string]any{"shared_changed": next("Cu mere", nil, from("i1", ingredient("Spanac")), ingredient("Mere"))}, "Orez"},
		"a saved one": {reuse("r1"), ""},
	} {
		t.Run(name, func(t *testing.T) {
			started, may := make(chan struct{}, 1), make(chan struct{})
			c := newPlanners(t, slowly(started, may, planOf("2026-11-01", grouped("dinner", "g1", freshDish("Orez", spinach)), grouped("dinner", "g2", x.own))))
			before := c.sql(`select string_agg(id::text, ',') from public.recipe`)
			answer := make(chan map[string]any)
			go func() { answer <- c.want("POST", "/v1/ai/plan", c.ioana, c.body(c.ioanaApart()), 200) }()
			<-started
			c.exec(`delete from public.member where user_id = '` + c.anaID + `'`)
			close(may)
			got := <-answer
			c.is(name, at(got, "meals", 0, "planned"), "true")
			c.is(name+": one dish", float64(len(at(got, "meals", 0, "dishes").([]any))), "1")
			c.is(name+": hers", at(got, "meals", 0, "dishes", 0, "eaters"), `["`+c.ioanaID+`"]`)
			if titles := c.sql(`select coalesce(string_agg(title, ','), '') from public.recipe where id <> all ('{` + before + `}')`); titles != x.titles {
				t.Errorf("%s: kept %q, want %q", name, titles, x.titles)
			}
		})
	}
}

// Someone else has a lock first, and then wants one that saving the plan needs too. Neither waits for the other for ever:
// Postgres would stop one of them, and the plan would be saved a second later or not at all.
func TestSavingAPlanTakesItsLocksInOrder(t *testing.T) {
	t.Parallel()
	for name, x := range map[string]struct{ first, then, kept string }{
		"deleting the recipe": {`select from public.recipe where id = 'aaaaaaaa-0000-0000-0000-0000000000f6' for update`,
			`delete from public.recipe where id = 'aaaaaaaa-0000-0000-0000-0000000000f6'`, `"changed"`},
		"another plan": {`select pg_advisory_xact_lock(hashtextextended('meal_plan ` + acasa + `', 0))`,
			`select from public.recipe where id = 'aaaaaaaa-0000-0000-0000-0000000000f6' for update`, "null"},
	} {
		t.Run(name, func(t *testing.T) {
			c := newPlanners(t, planOf("2026-11-01", grouped("dinner", "g1", reuse("r2")), grouped("dinner", "g2", toChange("Fără nuci"))),
				answers(next("Cu mere", []string{"i1"}, ingredient("Mere"))))
			other, err := c.d.Owner.Begin(t.Context())
			if err != nil {
				t.Fatal(err)
			}
			defer other.Rollback(t.Context())
			if _, err := other.Exec(t.Context(), x.first); err != nil {
				t.Fatal(err)
			}
			answer := make(chan map[string]any)
			go func() { answer <- c.ask("plan", c.ioanaApart(), 200) }()
			for i := 0; c.sql(`select count(*) from pg_locks l join pg_stat_activity a on a.pid = l.pid where a.datname = current_database() and not l.granted`) == "0"; i++ {
				if i == 1000 {
					t.Fatalf("%s: the plan never waited", name)
				}
				time.Sleep(5 * time.Millisecond)
			}
			if _, err := other.Exec(t.Context(), x.then); err != nil {
				t.Errorf("%s: %v", name, err)
			}
			if err := other.Commit(t.Context()); err != nil {
				t.Errorf("%s: %v", name, err)
			}
			c.is(name, at(<-answer, "meals", 0, "kept"), x.kept)
			if strings.Contains(c.log.String(), "couldn't store an AI answer yet") {
				t.Errorf("%s: it had to be saved again", name)
			}
		})
	}
}

func TestWhatSeparateFoodTheAIIsAsked(t *testing.T) {
	t.Parallel()
	// Everyone has an own dish, so nobody would eat the shared one: the first is that.
	c := newPlanners(t, planOf("2026-11-01", grouped("dinner", "g1", freshDish("Orez", spinach)), grouped("dinner", "g2", freshDish("Mere", ingredient("Mere")))))
	both := `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": ["` + c.ioanaID + `"], "request": "cu orez"}, {"for_people": ["` + c.anaID + `", "` + c.danID + `"]}]}]`
	got := c.ask("plan", both, 200)
	c.has("prompt", c.asked(), `shared dish for g1 (wish: "cu orez"); own dish for g2`+"\n", "[g1] Servings: 1. Who's eating (1):\n- Member 2", "[g2] Servings: 1. Who's eating (1):\n- Ana")
	c.is("the first", at(got, "meals", 0, "dishes", 0, "eaters"), `["`+c.ioanaID+`"]`)
	c.is("and the second", at(got, "meals", 0, "dishes", 1, "eaters"), `["`+c.anaID+`"]`)

	// A cooked dish keeps the whole meal as it is, and what the phone doesn't show too. Neither is paid for.
	ids := idsIn(c.dinner(c.ana))
	plan := func(replaces any) string {
		return strings.Replace(c.ioanaApart(), `"replaces": null`, `"replaces": `+mustJSON(replaces), 1)
	}
	for _, replaces := range []any{nil, ids[0], ids[:1], append(ids[:1:1], nowhere), append(ids[:2:2], nowhere)} {
		c.is("replaces "+mustJSON(replaces), at(c.ask("plan", plan(replaces), 200), "meals", 0, "kept"), `"changed"`)
	}
	c.want("PATCH", "/v1/plan/"+ids[1]+"?dishes=all", c.ana, `{"cooked": true}`, 200)
	c.is("cooked", at(c.ask("plan", plan(ids), 200), "meals", 0, "kept"), `"cooked"`)
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}

	// At most 28 dishes: whole days, the first ones.
	c = newPlanners(t, func(_ context.Context, r aitest.Request) (*http.Response, error) {
		var days []map[string]any
		for d := range 4 {
			var dishes []map[string]any
			for _, meal := range []string{"lunch", "dinner", "snack"} {
				dishes = append(dishes, grouped(meal, "g1", freshDish("Orez", spinach)), grouped(meal, "g2", freshDish("Mere", ingredient("Mere"))))
			}
			days = append(days, map[string]any{"date": fmt.Sprintf("2026-11-0%d", 7-d), "meals": dishes})
		}
		return answers(map[string]any{"missing": []any{}, "days": days})(context.Background(), r)
	})
	var meals []string
	for d := 7; d >= 1; d-- {
		for _, meal := range []string{"lunch", "dinner", "snack"} {
			meals = append(meals, fmt.Sprintf(`{"planned_on": "2026-11-0%d", "meal": %q, "replaces": null, "own_dishes": [{"for_people": [%q]}]}`, d, meal, c.ioanaID))
		}
	}
	// 21 meals of 2 dishes: 4 days are 24.
	got = c.ask("plan", `"meals": [`+strings.Join(meals, ",")+`]`, 200)
	for i, meal := range at(got, "meals").([]any) {
		if early := at(meal, "planned_on").(string) < "2026-11-05"; early == (at(meal, "kept") == "too_many") {
			t.Errorf("%d: %s", i, mustJSON(meal))
		}
	}
	if strings.Contains(c.asked(), "2026-11-05") {
		t.Error("asked for a day too many")
	}

	for name, body := range map[string]string{
		"three own dishes": `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": ["` + c.anaID + `"]}, {"for_people": ["` + c.ioanaID + `"]}, {"for_people": ["` + c.danID + `"]}]}]`,
		"for nobody":       `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": []}]}]`,
		"someone on two":   `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": ["` + c.anaID + `"]}, {"for_people": ["` + c.anaID + `"]}]}]`,
		"and left out":     `"left_out": ["` + c.ioanaID + `"], ` + c.ioanaApart(),
		"with eaters":      `"eaters": ["` + c.ioanaID + `"], ` + c.ioanaApart(),
		"no id":            `"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": [null]}]`,
	} {
		t.Run(name, func(t *testing.T) { c.refused("POST", "/v1/ai/plan", c.ana, c.body(body), 400, "invalid_request") })
	}
	long := strings.Replace(c.ioanaApart(), "fără carne", strings.Repeat("a", 501), 1)
	c.refused("POST", "/v1/ai/plan", c.ana, c.body(long), 400, "text_too_long")

	// Everyone at home is left out, and the own dish is for someone who isn't there any more: then everyone counts.
	c = newPlanners(t, planOf("2026-11-01", newMeal("dinner", "Orez", spinach)))
	gone := `"left_out": ["` + c.anaID + `", "` + c.ioanaID + `"], "meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [{"for_people": ["` + c.danID + `"]}]}]`
	c.is("for everyone after all", at(c.ask("plan", gone, 200), "meals", 0, "planned"), "true")
}

// Three meals, one of them the same for everyone. Whatever the model answers and whoever comes, goes or gets an allergy meanwhile: a planned meal has everyone on one
// dish at most, and nobody on one they can't have. One that isn't planned leaves nothing behind. The model often
// forgets tags, and the names say nothing: only the code can know.
func TestNoSeparateDishBreaksAnAllergy(t *testing.T) {
	t.Parallel()
	seed := rand.Uint64()
	random := rand.New(rand.NewPCG(seed, 0))
	allergens := []string{"nuts", "celery", "milk"}
	planned, stayed := 0, map[string]int{}
	c := newPlanners(t)
	c.exec(`delete from public.recipe where id = 'aaaaaaaa-0000-0000-0000-0000000000f6'`) // so that r1 is always the soup, if anything
	saved := c.sql(`select string_agg(id::text, ',') from public.recipe`)
	for round := range 100 {
		c.exec(`delete from public.meal_plan_entry where planned_on = '2026-11-01'; delete from public.recipe where id <> all ('{` + saved + `}');
			delete from public.recipe_variant v where exists (select 1 from public.recipe_version n where n.recipe_variant_id = v.id and n.change_note = 'Altfel')`)
		c.fake.Forget()
		people := []string{c.anaID, c.ioanaID, c.danID}
		allergies := func(who string) {
			var has []string
			for _, a := range allergens {
				if random.IntN(3) == 0 {
					has = append(has, a)
				}
			}
			c.exec(`update public.member set allergies = '{` + strings.Join(has, ",") + `}', diets = '{}' where user_id = '` + who + `'`)
		}
		join := func(who string) {
			c.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + who + `') on conflict do nothing`)
		}
		join(c.danID)
		join(c.ioanaID)
		for _, who := range people {
			allergies(who)
		}
		if random.IntN(3) == 0 {
			c.exec(`delete from public.member where user_id = '` + c.danID + `'`)
		}
		// The truth: what is in "Mix 1" and so on. A saved recipe has the right tags.
		truth := map[string]string{}
		for i := range 6 {
			truth[fmt.Sprintf("Mix %d", i)] = append(allergens, "", "")[random.IntN(5)]
		}
		mix := func(tagged bool) map[string]any {
			name := fmt.Sprintf("Mix %d", random.IntN(6))
			if a := truth[name]; a != "" && tagged {
				return ingredient(name, a)
			}
			return ingredient(name)
		}
		a, b := mix(true), mix(true)
		c.exec(`update public.recipe_version set content = '` + mustJSON(map[string]any{"servings": 2, "steps": []string{"Gătește."}, "ingredients": []any{a, b}}) + `'
			where recipe_variant_id = '` + stew + `'`)
		// Made from [x, y]: some stay under another name and without their tag, the others are removed, or just gone.
		changed := func(x, y map[string]any) map[string]any {
			removed, list := []string{}, []map[string]any{}
			for i, old := range []map[string]any{x, y} {
				ref := fmt.Sprintf("i%d", i+1)
				switch random.IntN(5) {
				case 0, 1:
					renamed := ingredient(fmt.Sprintf("Praf %d%s", i, at(old, "name").(string)[3:]))
					truth[renamed["name"].(string)] = truth[at(old, "name").(string)]
					list = append(list, from(ref, renamed))
				case 2, 3:
					removed = append(removed, ref)
				}
			}
			return next("Altfel", removed, append(list, ingredient("Apă"))...)
		}
		pickOwn := func() string {
			var own []string
			picked := random.Perm(3)[:1+random.IntN(3)]
			for i, p := range picked {
				if i < 2 {
					list := []string{people[p]}
					if i == 1 && len(picked) == 3 {
						list = append(list, people[picked[2]])
					}
					own = append(own, `{"for_people": `+mustJSON(list)+`}`)
				}
			}
			return strings.Join(own, ",")
		}
		meanwhile := func() {
			switch who := people[random.IntN(3)]; random.IntN(6) {
			case 0:
				allergies(who)
			case 1:
				join(c.danID)
			case 2:
				c.exec(`delete from public.member where user_id = '` + c.danID + `'`)
			case 3:
				c.exec(`delete from public.member where user_id = '` + c.ioanaID + `'`)
			}
		}
		made := map[string][2]map[string]any{"Ciorbă": {a, b}} // what is in each recipe that can be changed
		var one sync.Mutex                                     // some of these run at once
		second := func(ctx context.Context, r aitest.Request) (*http.Response, error) {
			one.Lock()
			defer one.Unlock()
			if random.IntN(6) == 0 {
				return aitest.Status(500, "{}")(ctx, r)
			}
			_, title, _ := strings.Cut(r.Body["messages"].([]any)[1].(map[string]any)["content"].(string), "Recipe: ")
			title, _, _ = strings.Cut(title, " (variant")
			return answers(changed(made[title][0], made[title][1]))(ctx, r)
		}
		c.fake.Add(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
			var dishes []map[string]any
			text := r.Body["messages"].([]any)[1].(map[string]any)["content"].(string)
			for _, name := range []string{"lunch", "dinner", "snack"} {
				x, y, title := mix(true), mix(true), "Nouă, "+name
				made[title] = [2]map[string]any{x, y}
				_, line, separate := strings.Cut(text, "2026-11-01 "+name+":")
				if !separate { // everyone eats the same at every meal after all
					dishes = append(dishes, newMeal(name, title, x, y))
					continue
				}
				line, _, _ = strings.Cut(line, "\n")
				groups := regexp.MustCompile(`for (g\d)`).FindAllStringSubmatch(line, -1)
				fresh := random.IntN(2) == 0
				for i, g := range groups {
					switch kind := random.IntN(9); {
					case kind == 8: // it is missing
					case kind == 7 && len(groups) == 1:
						dishes = append(dishes, grouped(name, "g9", freshDish(title, x, y)))
					case kind == 6 && len(groups) == 1:
						dishes = append(dishes, grouped(name, g[1], reuse("r9")))
					case kind == 5 && len(groups) == 1:
						dishes = append(dishes, grouped(name, g[1], toChange("Altfel")))
					case i == 0 && fresh:
						dishes = append(dishes, grouped(name, g[1], freshDish(title, x, y)))
					case i == 0:
						dishes = append(dishes, grouped(name, g[1], reuse("r1")))
					case kind < 5 && fresh:
						dishes = append(dishes, grouped(name, g[1], map[string]any{"shared_changed": changed(x, y)}))
					case kind < 6:
						dishes = append(dishes, grouped(name, g[1], toChange("Altfel")))
					default:
						dishes = append(dishes, grouped(name, g[1], freshDish("Alta", mix(true))))
					}
				}
			}
			if len(dishes) == 0 {
				dishes = append(dishes, grouped("dinner", "g9", freshDish("Alta", mix(true))))
			}
			meanwhile()
			return planOf("2026-11-01", dishes...)(ctx, r)
		}, second, second, second, second)

		status, got, _ := c.do("POST", "/v1/ai/plan", c.ana, c.body(`"meals": [{"planned_on": "2026-11-01", "meal": "lunch", "replaces": null},
			{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "own_dishes": [`+pickOwn()+`]},
			{"planned_on": "2026-11-01", "meal": "snack", "replaces": null, "own_dishes": [`+pickOwn()+`]}]`))
		fail := func(format string, args ...any) {
			t.Fatalf("seed %d, round %d: %s\nanswer %s\nplan %s\ntruth %v\nlog %s", seed, round, fmt.Sprintf(format, args...), mustJSON(got), mustJSON(c.dinner(c.ana)), truth, c.log)
		}
		if status != 200 {
			fail("status %d", status)
		}
		members := map[string][]string{}
		var list []struct {
			UserID    string   `json:"user_id"`
			Allergies []string `json:"allergies"`
		}
		if err := json.Unmarshal([]byte(c.sql(`select json_agg(m)::text from public.member m where household_id = '`+acasa+`'`)), &list); err != nil {
			t.Fatal(err)
		}
		for _, m := range list {
			members[m.UserID] = m.Allergies
		}
		entries := map[string][]any{}
		for _, entry := range c.dinner(c.ana) {
			name := at(entry, "meal").(string)
			entries[name] = append(entries[name], entry)
		}
		for i, name := range []string{"lunch", "dinner", "snack"} {
			meal := at(got, "meals", i)
			if at(meal, "planned") != true {
				stayed[at(meal, "kept").(string)]++
				if len(entries[name]) > 0 {
					fail("%s isn't planned, but is there", name)
				}
				continue
			}
			planned++
			seen := map[string]bool{}
			for _, entry := range entries[name] {
				eaters := listOf(at(entry, "eaters"))
				if at(entry, "eaters") == nil {
					for id := range members {
						eaters = append(eaters, id)
					}
				}
				names := strings.Split(c.sql(`select string_agg(i ->> 'name', ',') from public.recipe_version n, jsonb_array_elements(n.content -> 'ingredients') i
					where n.recipe_variant_id = '`+at(entry, "variant_id").(string)+`'`), ",")
				for _, who := range eaters {
					if seen[who] {
						fail("%s is on two dishes at %s", who, name)
					}
					seen[who] = true
					for _, food := range names {
						if a := truth[food]; a != "" && slices.Contains(members[who], a) {
							fail("%s gets %s at %s, with %s", who, food, name, a)
						}
					}
				}
			}
			if len(seen) != len(members) {
				fail("%d of %d people have a dish at %s", len(seen), len(members), name)
			}
		}
		// Nothing is there that nobody asked for: a new recipe is eaten, or a variant of it is, and so is every new variant.
		if n := c.sql(`select count(*)::text from public.recipe r where r.id <> all ('{` + saved + `}') and not exists (
			select 1 from public.recipe_variant v join public.meal_plan_entry e on e.recipe_variant_id = v.id where v.recipe_id = r.id)`); n != "0" {
			fail("%s recipes that nobody eats", n)
		}
		if n := c.sql(`select count(*)::text from public.recipe_version n where n.change_note = 'Altfel' and not exists (
			select 1 from public.meal_plan_entry e where e.recipe_variant_id = n.recipe_variant_id)`); n != "0" {
			fail("%s variants that nobody eats", n)
		}
	}
	if planned == 0 || stayed["allergy"] == 0 || stayed["failed"] == 0 {
		t.Errorf("seed %d shows little: %d planned, %v", seed, planned, stayed)
	}
	t.Logf("%d planned, %v", planned, stayed)
}
