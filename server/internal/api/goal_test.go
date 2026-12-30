package api

import (
	"fmt"
	"strings"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
)

const myGoal = "/v1/me/calorie-goal"

// aims sets someone's goal, with the usual shares.
func (h *homes) aims(token string, kcal int) {
	h.t.Helper()
	h.want("PUT", myGoal, token, fmt.Sprintf(`{"kcal": %d, "consent_version": "1"}`, kcal), 200)
}

// serves makes the original recipe one with this many calories per serving, and the other one twice that.
func (c *cooks) serves(kcal int) {
	c.exec(fmt.Sprintf(`
		delete from public.food_estimate; -- what is known isn't written over
		insert into public.food_estimate (household_id, food, kcal, protein, carbs, fat, saturated_fat, edible_percent)
			values ('%[1]s', 'mancare', %[4]d, 10, 40, 10, 1, 100);
		update public.recipe_version set content = '{"servings": 2, "ingredients": [{"name": "Mâncare", "quantity": 200, "unit": "g", "allergens": []}]}'
			where recipe_variant_id = '%[2]s';
		update public.recipe_version set content = '{"servings": 1, "ingredients": [{"name": "Mâncare", "quantity": 200, "unit": "g", "allergens": []}]}'
			where recipe_variant_id = '%[3]s'`, wholeHouse, original, noEggs, kcal))
}

// puts plans the original recipe for dinner on 2026-11-01 and gives the dish's id.
func (h *homes) puts(rest string) string {
	h.t.Helper()
	answer := h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`"`+rest+`}]}`, 200)
	return at(answer, "meals", 0, "id").(string)
}

// shares compares who takes how much of a dish, and what to cook.
func (h *homes) shares(what string, dish any, toCook int, parts ...any) {
	h.t.Helper()
	list := []string{}
	for i := 0; i < len(parts); i += 2 {
		list = append(list, fmt.Sprintf(`{"user_id": "%s", "part": %v}`, parts[i], parts[i+1]))
	}
	h.is(what+": parts", at(dish, "parts"), "["+strings.Join(list, ", ")+"]")
	h.is(what+": to cook", at(dish, "to_cook"), fmt.Sprint(toCook))
}

func TestCalorieGoal(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	none := `{"goal": null}`
	h.is("none yet", h.want("GET", myGoal, h.dan, "", 200), none)
	for _, body := range []string{
		`{}`, `{"kcal": 2000}`, `{"consent_version": "1"}`, `{"kcal": 2000, "consent_version": " "}`, `{"kcal": 2000, "consent_version": null}`,
		`{"kcal": 2000, "consent_version": "` + strings.Repeat("1", 41) + `"}`,
		`{"kcal": 4501, "consent_version": "1"}`, `{"kcal": 2000.5, "consent_version": "1"}`, `{"kcal": "2000", "consent_version": "1"}`,
		`{"kcal": 2000, "consent_version": "1", "shares": {"breakfast": 25, "lunch": 35, "dinner": 30}}`,
		`{"kcal": 2000, "consent_version": "1", "shares": {"breakfast": 25, "lunch": 35, "dinner": 30, "snack": 11}}`,
		`{"kcal": 2000, "consent_version": "1", "shares": {"breakfast": 25.5, "lunch": 34.5, "dinner": 30, "snack": 10}}`,
		`{"kcal": 2000, "consent_version": "1", "shares": {"breakfast": -10, "lunch": 50, "dinner": 50, "snack": 10}}`,
	} {
		h.refused("PUT", myGoal, h.dan, body, 400, "invalid_request")
	}
	h.refused("PUT", myGoal, h.dan, `{"kcal": 1199, "consent_version": "1"}`, 400, "goal_too_low")
	h.is("nothing was saved", h.want("GET", myGoal, h.dan, "", 200), none)

	// Dan has no household, and needs none.
	made := h.want("PUT", myGoal, h.dan, `{"kcal": 1200, "consent_version": "2026-12"}`, 200)
	agreed := at(made, "goal", "consented_at")
	h.is("made", made, `{"goal": {"kcal": 1200, "shares": {"breakfast": 25, "lunch": 35, "dinner": 30, "snack": 10}, "consent_version": "2026-12", "consented_at": `+mustJSON(agreed)+`}}`)
	h.is("read", h.want("GET", myGoal, h.dan, "", 200), mustJSON(made))
	changed := h.want("PUT", myGoal, h.dan, `{"kcal": 4500, "consent_version": "2026-12", "shares": {"breakfast": 0, "lunch": 50, "dinner": 50, "snack": 0}}`, 200)
	h.is("changed", changed, `{"goal": {"kcal": 4500, "shares": {"breakfast": 0, "lunch": 50, "dinner": 50, "snack": 0}, "consent_version": "2026-12", "consented_at": `+mustJSON(agreed)+`}}`)
	if again := at(h.want("PUT", myGoal, h.dan, `{"kcal": 4500, "consent_version": "2027-01"}`, 200), "goal", "consented_at"); again == agreed {
		t.Error("another text was agreed to, at the old time")
	}

	// It is theirs alone, and goes when they say so, or with the account.
	h.is("the owner of a household", h.want("GET", myGoal, h.ana, "", 200), none)
	h.aims(h.ana, 2000)
	h.want("DELETE", myGoal, h.dan, "", 204)
	h.want("DELETE", myGoal, h.dan, "", 204)
	h.is("deleted", h.want("GET", myGoal, h.dan, "", 200), none)
	h.is("Ana's stays", at(h.want("GET", myGoal, h.ana, "", 200), "goal", "kcal"), "2000")
	h.exec(`delete from public.member where user_id = '` + h.anaID + `'`)
	h.is("also without the household", at(h.want("GET", myGoal, h.ana, "", 200), "goal", "kcal"), "2000")
	h.exec(`delete from auth.users where id = '` + h.anaID + `'`)
	if n := h.sql(`select count(*) from public.calorie_goal`); n != "0" {
		t.Errorf("%s goals are left", n)
	}
	if strings.Contains(h.log.String(), "4500") || strings.Contains(h.log.String(), "kcal") {
		t.Error("the log has a goal")
	}
}

// The example in docs/portions.md, and what counts before what.
func TestWhoTakesHowMuch(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.serves(480)
	id := c.puts("")
	dish := func() any { c.t.Helper(); return c.dinner(c.ioana)[0] }
	c.shares("nobody said anything", dish(), 2, c.anaID, 1, c.ioanaID, 1)
	c.aims(c.ana, 2000)
	c.shares("2,000 kcal, 30%, 480 kcal", dish(), 3, c.anaID, 1.25, c.ioanaID, 1)
	c.is("nobody chose it", at(dish(), "servings"), "null")
	c.exec(`update public.member set portion = 0.5 where household_id = '` + wholeHouse + `'`)
	c.shares("a portion set by hand counts without a goal", dish(), 2, c.anaID, 1.25, c.ioanaID, 0.5)
	c.aims(c.ioana, 1600)
	c.shares("two goals", dish(), 3, c.anaID, 1.25, c.ioanaID, 1)
	c.want("PUT", myGoal, c.ioana, `{"kcal": 1600, "consent_version": "1", "shares": {"breakfast": 25, "lunch": 20, "dinner": 45, "snack": 10}}`, 200)
	c.shares("her own shares", dish(), 3, c.anaID, 1.25, c.ioanaID, 1.5)

	c.serves(90)
	c.shares("a very light dish", dish(), 4, c.anaID, 2, c.ioanaID, 2)
	c.serves(900)
	c.shares("a rich one", dish(), 2, c.anaID, 0.75, c.ioanaID, 0.75)
	c.want("PUT", myGoal, c.ioana, `{"kcal": 1600, "consent_version": "1", "shares": {"breakfast": 100, "lunch": 0, "dinner": 0, "snack": 0}}`, 200)
	c.shares("no dinner in the goal", dish(), 2, c.anaID, 0.75, c.ioanaID, 0.5)
	c.exec(`delete from public.food_estimate; update public.member set portion = 1.75 where user_id = '` + c.anaID + `'`)
	c.shares("no calories, so no goal", dish(), 3, c.anaID, 1.75, c.ioanaID, 0.5)
	c.serves(0)
	c.shares("nothing with calories", dish(), 3, c.anaID, 1.75, c.ioanaID, 0.5)

	// Her own change beats all of it, and only for this meal.
	c.serves(480)
	c.aims(c.ioana, 1600)
	path := "/v1/plan/" + id + "/part"
	c.shares("the answer", c.want("PUT", path, c.ioana, `{"part": 1.75}`, 200), 3, c.anaID, 1.25, c.ioanaID, 1.75)
	c.shares("changed", dish(), 3, c.anaID, 1.25, c.ioanaID, 1.75)
	c.want("PUT", path, c.ioana, `{"part": 2}`, 200)
	c.shares("again", dish(), 4, c.anaID, 1.25, c.ioanaID, 2)
	for _, body := range []string{`{}`, `{"part": 0.25}`, `{"part": 2.25}`, `{"part": 1.1}`, `{"part": "1"}`, `{"part": 0}`} {
		c.refused("PUT", path, c.ioana, body, 400, "invalid_request")
	}
	c.want("PUT", path, c.ioana, `{"part": null}`, 200)
	c.want("PUT", path, c.ioana, `{"part": null}`, 200)
	c.shares("taken back", dish(), 3, c.anaID, 1.25, c.ioanaID, 1)
	c.refused("PUT", "/v1/plan/"+nowhere+"/part", c.ioana, `{"part": 1}`, 404, "gone")

	// The newest version of the recipe counts.
	c.exec(`insert into public.recipe_version (household_id, recipe_variant_id, version, content)
		select household_id, recipe_variant_id, 9, jsonb_set(content, '{servings}', '4') from public.recipe_version where id = '` + version2 + `'`)
	c.shares("240 kcal", dish(), 4, c.anaID, 2, c.ioanaID, 2)
}

func TestServingsSomeoneChose(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.serves(480)
	c.puts("")
	seen := c.dinner(c.ana)[0]
	send := func(replaces any, rest string) map[string]any {
		t.Helper()
		return at(c.want("POST", "/v1/plan", c.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": `+mustJSON(replaces)+rest+`}]}`, 200), "meals", 0).(map[string]any)
	}
	recipe := `, "variant_id": "` + original + `"`
	c.is("null is the same meal", at(send(nil, recipe+`, "servings": null`), "id"), mustJSON(at(seen, "id")))
	c.is("a number isn't", at(send(nil, recipe+`, "servings": 2`), "kept"), `"changed"`)

	// What Ioana takes is of the recipe at that meal, not of the row, which is another one now.
	c.want("PUT", "/v1/plan/"+at(seen, "id").(string)+"/part", c.ioana, `{"part": 1.5}`, 200)
	c.is("chosen", at(send(at(seen, "id"), recipe+`, "servings": 6`), "planned"), "true")
	dish := c.dinner(c.ana)[0]
	c.is("chosen", at(dish, "servings"), "6")
	c.shares("chosen", dish, 6, c.anaID, 1, c.ioanaID, 1.5)
	c.aims(c.ana, 4500)
	c.shares("a goal doesn't change it", c.dinner(c.ana)[0], 6, c.anaID, 2, c.ioanaID, 1.5)
	c.is("kept by id", at(send(at(dish, "id"), `, "id": "`+at(dish, "id").(string)+`"`), "planned"), "true")
	c.is("with its servings", at(c.dinner(c.ana)[0], "servings"), "6")

	other := send(at(c.dinner(c.ana)[0], "id"), `, "variant_id": "`+noEggs+`"`)
	c.shares("another recipe, 960 kcal", c.dinner(c.ana)[0], 3, c.anaID, 1.5, c.ioanaID, 1)
	send(at(other, "id"), recipe)
	c.shares("Undo", c.dinner(c.ana)[0], 4, c.anaID, 2, c.ioanaID, 1.5)
}

// Ana, Ioana and Dan, whose dishes and people change.
func TestPartsFollowWhoEats(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.serves(480)
	c.exec(`insert into public.member (household_id, user_id, joined_at) values ('` + wholeHouse + `', '` + c.danID + `', now() - interval '1 hour')`)
	id := c.puts(`, "left_out": ["` + c.danID + `"]`)
	c.aims(c.dan, 3200) // 960 for dinner
	c.shares("left out", c.dinner(c.ana)[0], 2, c.anaID, 1, c.ioanaID, 1)
	c.refused("PUT", "/v1/plan/"+id+"/part", c.dan, `{"part": 2}`, 409, "changed")
	c.want("PUT", "/v1/plan/"+id+"/part", c.ioana, `{"part": 0.5}`, 200)

	send := func(rest string) {
		t.Helper()
		answer := c.want("POST", "/v1/plan", c.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": `+mustJSON(idsIn(c.dinner(c.ana)))+`, "variant_id": "`+original+`"`+rest+`}]}`, 200)
		c.is("planned", at(answer, "meals", 0, "planned"), "true")
	}
	send(`, "left_out": [], "own_dishes": [{"variant_id": "` + noEggs + `", "for_people": ["` + c.ioanaID + `"]}]`)
	dishes := c.dinner(c.ana)
	c.shares("shared", dishes[0], 3, c.anaID, 1, c.danID, 2)
	c.shares("her own, another recipe", dishes[1], 1, c.ioanaID, 1)
	c.refused("PUT", "/v1/plan/"+at(dishes[0], "id").(string)+"/part", c.ioana, `{"part": 2}`, 409, "changed")
	c.want("PUT", "/v1/plan/"+at(dishes[1], "id").(string)+"/part", c.ioana, `{"part": 1.25}`, 200)
	c.shares("changed", c.dinner(c.ana)[1], 2, c.ioanaID, 1.25)

	// Ana leaves, and what she took is gone when she comes back.
	c.want("PUT", "/v1/plan/"+at(dishes[0], "id").(string)+"/part", c.ana, `{"part": 1.75}`, 200)
	c.exec(`delete from public.member where user_id = '` + c.anaID + `'`)
	c.shares("without Ana", c.dinner(c.dan)[0], 2, c.danID, 2)
	c.exec(`insert into public.member (household_id, user_id, joined_at) values ('` + wholeHouse + `', '` + c.anaID + `', now() + interval '2 seconds')`)
	c.shares("back again", c.dinner(c.dan)[0], 3, c.danID, 2, c.anaID, 1)

	// With the recipe go its calories.
	c.exec(`delete from public.recipe where id = '` + anasSoup + `'`)
	c.shares("no recipe", c.dinner(c.dan)[0], 2, c.danID, 1, c.anaID, 1)
}

// A cooked dish stays as it was on that day.
func TestPartsOfACookedDish(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	c.serves(480)
	c.aims(c.ana, 2000)
	id := c.puts("")
	path := "/v1/plan/" + id
	c.want("PUT", path+"/part", c.ioana, `{"part": 1.75}`, 200)
	c.shares("cooked", c.want("PATCH", path, c.ana, `{"cooked": true}`, 200), 3, c.anaID, 1.25, c.ioanaID, 1.75)
	c.aims(c.ana, 4500)
	c.exec(`update public.member set portion = 0.5 where user_id = '` + c.ioanaID + `'`)
	c.serves(900)
	c.shares("whatever changes later", c.dinner(c.ana)[0], 3, c.anaID, 1.25, c.ioanaID, 1.75)
	c.shares("cooked again", c.want("PATCH", path, c.ioana, `{"cooked": true, "cooked_servings": 4}`, 200), 3, c.anaID, 1.25, c.ioanaID, 1.75)
	c.shares("at the table", c.want("PUT", path+"/part", c.ana, `{"part": 0.75}`, 200), 3, c.anaID, 0.75, c.ioanaID, 1.75)
	c.want("PUT", path+"/part", c.ana, `{"part": null}`, 200)
	c.shares("back to what it was", c.want("PUT", path+"/part", c.ioana, `{"part": null}`, 200), 3, c.anaID, 1.25, c.ioanaID, 1)

	// Whoever joins later wasn't there. Whoever turns the goal off has nothing left of it.
	c.exec(`insert into public.member (household_id, user_id, joined_at) values ('` + wholeHouse + `', '` + c.danID + `', now() + interval '1 hour')`)
	c.shares("Dan is new", c.dinner(c.dan)[0], 3, c.anaID, 1.25, c.ioanaID, 1)
	c.want("DELETE", myGoal, c.ana, "", 204)
	c.shares("no goal", c.dinner(c.ana)[0], 3, c.anaID, 1, c.ioanaID, 1)
	c.aims(c.ana, 4500)
	c.shares("a new goal is for what comes", c.dinner(c.ana)[0], 3, c.anaID, 1, c.ioanaID, 1)

	c.exec(`delete from public.member where user_id = '` + c.danID + `'`)
	c.shares("not cooked after all", c.want("PATCH", path, c.ana, `{"cooked": false}`, 200), 2, c.anaID, 1.5, c.ioanaID, 0.5)
	c.want("PATCH", path, c.ana, `{"cooked": true}`, 200)
	c.exec(`delete from public.member where user_id = '` + c.anaID + `'`)
	c.shares("without Ana", c.dinner(c.ioana)[0], 2, c.ioanaID, 0.5)
	if kept := c.sql(`select cooked_parts from public.meal_plan_entry where id = '` + id + `'`); strings.Contains(kept, c.anaID) {
		t.Errorf("Ana left, but the dish has %s", kept)
	}
}

func TestLiveSaysThePlanChangedNotWhose(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	ioana, bogdan := h.follow(h.ioana), h.follow(h.bogdan)
	plan := changedEvent("meal_plan_entry")
	h.aims(h.ana, 2000)
	ioana.next(plan)
	h.aims(h.ana, 2000)
	ioana.quiet() // the same goal
	h.aims(h.ana, 2100)
	ioana.next(plan)
	h.want("DELETE", myGoal, h.ana, "", 204)
	ioana.next(plan)
	h.want("DELETE", myGoal, h.ana, "", 204)
	ioana.quiet()
	path := "/v1/plan/" + anasLunch + "/part"
	h.want("PUT", path, h.ana, `{"part": 1.5}`, 200)
	ioana.next(plan)
	h.want("PUT", path, h.ana, `{"part": 1.5}`, 200)
	ioana.quiet()
	h.want("PUT", path, h.ana, `{"part": null}`, 200)
	ioana.next(plan)
	h.aims(h.dan, 2000) // in no household
	ioana.quiet()
	bogdan.quiet()
}

func sized(meals string) string { return `"left_out": [], "meals": [` + meals + `]` }

func emptyPlace(date, meal string) string {
	return `{"planned_on": "` + date + `", "meal": "` + meal + `", "replaces": null}`
}

// The AI gets a word, and only when it can't be about one person.
func TestTheAIGetsAWord(t *testing.T) {
	t.Parallel()
	egg := newMeal("lunch", "Omletă", spinach)
	c := newPlanners(t, planOf("2026-11-01", egg), planOf("2026-11-01", egg), planOf("2026-11-02", egg),
		planOf("2026-11-03", grouped("dinner", "g1", freshDish("Tocană", spinach)), grouped("dinner", "g2", freshDish("Orez", spinach))),
		planOf("2026-11-04", grouped("dinner", "g1", freshDish("Tocană", spinach)), grouped("dinner", "g2", freshDish("Orez", spinach))))
	secrets := func(what string) {
		t.Helper()
		for _, secret := range []string{"kcal", "alorie", "1900", "1,900", "goal", "665", "570"} {
			if strings.Contains(c.asked(), secret) {
				t.Errorf("%s: the AI got %q in %s", what, secret, c.asked())
			}
		}
	}
	words := func(what string, are bool) {
		t.Helper()
		if strings.Contains(c.asked(), "light, ") || strings.Contains(c.asked(), "Light, ") || strings.Contains(c.asked(), "hearty") || strings.Contains(c.asked(), "medium") {
			if !are {
				t.Errorf("%s: a word in %s", what, c.asked())
			}
		} else if are {
			t.Errorf("%s: no word in %s", what, c.asked())
		}
	}
	c.ask("plan", sized(emptyPlace("2026-11-01", "lunch")), 200)
	words("nobody has a goal", false)
	before := c.asked()

	c.aims(c.ana, 1900) // 665 for lunch, 570 for dinner, 190 for a snack
	c.exec(`delete from public.meal_plan_entry where planned_on = '2026-11-01'; delete from public.recipe where title = 'Omletă'`)
	c.ask("plan", sized(emptyPlace("2026-11-01", "lunch")), 200)
	secrets("a plan")
	c.has("a plan", c.asked(), "- Sunday 2026-11-01: lunch (hearty)\n", "Servings per meal: 2\n",
		"Allergies and diets come first, then what was asked for, and only then this.")
	// All that is new is the word and what it means.
	rest := strings.Replace(c.asked(), " (hearty)", "", 1)
	if from, to := strings.Index(rest, "Light, medium"), strings.Index(rest, "in your answer."); from > 0 && to > from {
		rest = rest[:from] + strings.TrimLeft(rest[to+len("in your answer."):], "\n")
	}
	if rest != before {
		t.Errorf("the rest is\n%s\nand was\n%s", rest, before)
	}

	c.ask("plan", `"left_out": ["`+c.ioanaID+`"], "meals": [`+emptyPlace("2026-11-02", "lunch")+`]`, 200)
	words("Ana alone", false)
	c.ask("plan", strings.Replace(c.ioanaApart(), "2026-11-01", "2026-11-03", 1), 200)
	words("each their own", false)
	c.exec(`insert into public.member (household_id, user_id) values ('` + wholeHouse + `', '` + c.danID + `')`)
	c.ask("plan", strings.Replace(c.ioanaApart(), "2026-11-01", "2026-11-04", 1), 200)
	c.has("two at the shared dish", c.asked(), "dinner: shared dish for g1 (medium); own dish for g2 (wish:")
	secrets("separate food")
	if text := c.log.String() + c.sql(`select jsonb_agg(to_jsonb(r)) from public.ai_request r`); strings.Contains(text, "hearty") || strings.Contains(text, "medium") {
		t.Error("the word was stored or logged")
	}
}

func TestTheAIGetsAWordForARecipe(t *testing.T) {
	t.Parallel()
	replies := []aitest.Reply{}
	for range 6 {
		replies = append(replies, answers(pie))
	}
	c := newCooks(t, replies...)
	c.aims(c.ana, 1200) // 420 for lunch
	c.aims(c.ioana, 2400)
	for request, word := range map[string]string{
		"ceva pentru prânz": "medium", "a quick dinner": "medium", "O GUSTARE dulce": "light", // on average 630, 540 and 180
		"plăcintă": "", "dinner, and lunch tomorrow": "",
	} {
		c.ask("recipes", `"request": "`+request+`"`, 200)
		has := strings.Contains(c.asked(), "How filling")
		if has != (word != "") || !strings.Contains(c.asked(), word) {
			t.Errorf("%q: want %q in %s", request, word, c.asked())
		}
	}
	c.ask("recipes", `"request": "a quick dinner", "left_out": ["`+c.anaID+`"], "eaters": ["`+c.ioanaID+`"]`, 200)
	if strings.Contains(c.asked(), "How filling") {
		t.Errorf("a word for one person: %s", c.asked())
	}
}

func TestMealIn(t *testing.T) {
	for request, want := range map[string]string{
		"Cină rapidă": "dinner", "micul dejun": "breakfast", "mic-dejun": "breakfast", "o gustare": "snack", "lunch!": "lunch",
		"ceva pentru cineva": "", "lunches": "", "": "", "cina sau prânzul": "", "mic dejun, breakfast": "breakfast",
	} {
		if got := mealIn(request); got != want {
			t.Errorf("%q: %q, want %q", request, got, want)
		}
	}
}
