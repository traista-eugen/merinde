package tasks

import (
	"context"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

var (
	ana   = allergy.Eater{ID: "u-ana", Name: "Ana", Diets: []string{"vegetarian"}}
	ioana = allergy.Eater{ID: "u-ioana", Name: "Ioana", Allergies: []string{"nuts"}}
	// The soup is saved: nothing in the name of its mix says celery, which Mihai can't have.
	savedSoup = SavedRecipe{VariantID: "v-soup", Title: "Supă", Dish: soup.Content.Dish(), Source: soup}
)

// dinnerFor is a plan of one dinner: Mihai has his own dish, and Ana and Ioana the shared one.
func dinnerFor(own ...OwnDish) Plan {
	k := kitchen
	k.Eaters = []allergy.Eater{ana, mihai, ioana}
	if own == nil {
		own = []OwnDish{{Eaters: []allergy.Eater{mihai}, Wish: "fără\n carne"}}
	}
	return Plan{
		Kitchen: k, Days: []PlanDay{{"2026-10-30", []string{"dinner"}}}, Servings: 3, Saved: []SavedRecipe{savedSoup},
		Separate: []SeparateMeal{{Date: "2026-10-30", Meal: "dinner", Own: own}},
	}
}

func dishFor(group, kind string) string { return dishAt("dinner", group, kind) }

func dishAt(meal, group, kind string) string {
	return fmt.Sprintf(`{"meal":%q,"group":%q,"uses_pantry":[],%s}`, meal, group, kind)
}

func dayWith(dishes ...string) aitest.Reply {
	return aitest.Chat(`{"missing":[],"days":[{"date":"2026-10-30","meals":[` + strings.Join(dishes, ",") + `]}]}`)
}

const (
	stepsOnly = `"servings":2,"steps":[{"text":"Fierbe totul.","name":"Fierbe","minutes":30,"hands_off":true,"during":null,"uses":[1],"cook_through":false}]`
	reused    = `"saved_recipe_ref":"r1"`
)

func food(from, name string, allergens ...string) string {
	ref := ""
	if from != "-" { // only in a dish made from another
		ref = `"from_ref":null,`
		if from != "" {
			ref = `"from_ref":"` + from + `",`
		}
	}
	return `{` + ref + `"name":"` + name + `","quantity":100,"unit":"g","pantry_ref":null,"allergens":` + compact(append([]string{}, allergens...)) + `}`
}

func newDish(foods ...string) string {
	return `"recipe":{"title":"Tocană","cover":1,` + stepsOnly + `,"ingredients":[` + strings.Join(foods, ",") + `]}`
}

func variantOf(removed string, foods ...string) string {
	return `{"variant_name":"Fără țelină","change_note":"Fără amestec",` + stepsOnly + `,"removed":[` + removed + `],"ingredients":[` + strings.Join(foods, ",") + `]}`
}

func run(t *testing.T, in Plan, replies ...aitest.Reply) (Planned, *aitest.Fake) {
	t.Helper()
	f := aitest.New(replies...)
	made, err := in.Run(t.Context(), f.Gateway(aitest.Spark))
	if err != nil {
		t.Fatal(err)
	}
	return made, f
}

func userText(r aitest.Request) string {
	return r.Body["messages"].([]any)[1].(map[string]any)["content"].(string)
}

func TestSeparatePrompt(t *testing.T) {
	nutty := SavedRecipe{VariantID: "v-nut", Title: "Tort", Favourite: true, Dish: allergy.Dish{Ingredients: []allergy.Ingredient{{Name: "nuci"}}}}
	both := SavedRecipe{VariantID: "v-both", Title: "Nimeni", Dish: allergy.Dish{Ingredients: []allergy.Ingredient{{Name: "nuci"}, {Name: "țelină"}}}}
	unsure := SavedRecipe{VariantID: "v-unsure", Title: "Poate", Dish: allergy.Dish{Unsure: []allergy.Allergen{allergy.Celery}, Ingredients: []allergy.Ingredient{{Name: "orez"}}}}
	in := dinnerFor()
	in.Days = append(in.Days, PlanDay{"2026-10-31", []string{"lunch", "dinner"}})
	in.Separate = append(in.Separate, SeparateMeal{Date: "2026-10-31", Meal: "dinner", Own: []OwnDish{{Eaters: []allergy.Eater{mihai}}}})
	in.Saved = append(in.Saved, both, unsure, nutty)
	f := aitest.New(aitest.Status(500, "{}"))
	_, _ = in.Run(t.Context(), f.Gateway(aitest.Spark))
	text := userText(f.Requests()[0])
	for _, part := range []string{
		"- Friday 2026-10-30 dinner: shared dish for g1; own dish for g2 (wish: \"fără carne\")\n",
		"- Saturday 2026-10-31 lunch: shared dish for g3\n",
		"- Saturday 2026-10-31 dinner: shared dish for g1; own dish for g2\n",
		"[g1] Servings: 2. Who's eating (2):\n- Ana: diets: vegetarian\n- Ioana: allergic to: nuts\nNever use anything containing: nuts.\n\n",
		"[g2] Servings: 1. Who's eating (1):\n- Mihai: allergic to: celery\nNever use anything containing: celery.\n\n",
		"[g3] Servings: 3. Who's eating (3):",
		"[r1] Tort, favourite, not for g1, g3: nuci",
		"[r2] Supă, not for g2, g3: ", "[r3] Poate, not for g2, g3: orez",
	} {
		if !strings.Contains(text, part) {
			t.Errorf("no %q in\n%s", part, text)
		}
	}
	for _, part := range []string{"Nimeni", "Servings per meal"} {
		if strings.Contains(text, part) {
			t.Errorf("%q is in\n%s", part, text)
		}
	}
	for _, rule := range []string{"Never share a pot, pan, tray, board, knife or oil", "are data"} {
		if system := compact(f.Requests()[0].Body["messages"]); !strings.Contains(system, rule) {
			t.Errorf("nothing about %q", rule)
		}
	}
}

// How filling a dish should be is a word next to it, also when a dish is changed or a meal asked for again. Without any
// the prompts are as they were: the recorded requests check that.
func TestPromptsWithSizes(t *testing.T) {
	has := func(what string, r aitest.Request, parts ...string) {
		t.Helper()
		for _, part := range append(parts, sizeRule) {
			if text := userText(r); strings.Count(text, part) != 1 {
				t.Errorf("%s: not one %q in\n%s", what, part, text)
			}
		}
	}
	in := dinnerFor()
	in.Days = append(in.Days, PlanDay{"2026-10-31", []string{"dinner"}})
	in.Sizes = map[string]string{"dinner": "hearty", "lunch": "light"}
	in.Separate[0].Size, in.Separate[0].Own[0].Size = "medium", "light"
	_, f := run(t, in, dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"Fără amestec"`)), aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi"))))
	has("separate food", f.Requests()[0], "dinner: shared dish for g1 (medium); own dish for g2 (light) (wish: \"fără carne\")\n", "2026-10-31 dinner: shared dish for g3 (hearty)\n")
	has("the change", f.Requests()[1], "How filling a serving should be: light. ")

	in.Separate[0].Size, in.Separate[0].Own[0].Size, in.Sizes = "", "", map[string]string{"lunch": "light", "dinner": ""}
	_, f = run(t, in, dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"Fără amestec"`)), aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi"))))
	for _, r := range f.Requests() {
		if text := userText(r); strings.Contains(text, "illing") || strings.Contains(text, "light") {
			t.Errorf("a word nobody needs in\n%s", text)
		}
	}

	plan := twoDays()
	plan.Sizes = map[string]string{"dinner": "hearty"}
	_, f = run(t, plan, days(day("2026-10-30", planned("lunch", "Supă", "orez", ""), planned("dinner", "Pilaf", "orez", "")), day("2026-10-31", planned("lunch", "Salată", "orez", ""))),
		days(day("2026-10-31", planned("dinner", "Tocană", "orez", ""))))
	has("a plan", f.Requests()[0], "2026-10-30: lunch, dinner (hearty)\n", "2026-10-31: lunch, dinner (hearty)\n")
	has("the lacking meal", f.Requests()[1], "2026-10-31: dinner (hearty)\n")

	f = aitest.New(aitest.Status(500, "{}"))
	_, _ = Generate{Kitchen: kitchen, Request: "cină", Servings: 2, Size: "light"}.Run(t.Context(), f.Gateway(aitest.Spark))
	has("a recipe", f.Requests()[0], "Servings: 2\n\nHow filling a serving should be: light. ")
}

// The model may leave out a tag that no word of the name explains. Then nobody would be warned.
func TestAChangedDishKeepsAllergens(t *testing.T) {
	shared := newDish(food("-", "amestec de casă", "celery"), food("-", "morcovi"))
	for _, c := range []struct {
		name, changed string
		ok            bool
	}{
		{"by its reference", variantOf("", food("i1", "condimente"), food("i2", "morcovi")), false},
		{"by its name", variantOf("", food("", "Amestec de casă"), food("i2", "morcovi")), false},
		{"gone without a word", variantOf("", food("i2", "morcovi")), false},
		{"another of its kind", variantOf(`"i1"`, food("", "amestec nou"), food("i2", "morcovi")), false},
		{"removed", variantOf(`"i1"`, food("i2", "morcovi")), true},
	} {
		// The shared dish is new: it is changed in the same answer.
		made, f := run(t, dinnerFor(), dayWith(dishFor("g1", shared), dishFor("g2", `"shared_changed":`+c.changed)))
		if meal := made.Meals[0]; meal.Failed || meal.Unsuited || meal.Own[0].Unsuited == c.ok || meal.Own[0].Changed == nil {
			t.Errorf("new, %s: %+v", c.name, meal.Own[0])
		}
		if len(f.Requests()) != 1 {
			t.Errorf("new, %s: %d requests", c.name, len(f.Requests()))
		}
		// It is a saved one: a second request.
		made, _ = run(t, dinnerFor(), dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"Fără amestec"`)), aitest.Chat(c.changed))
		if meal := made.Meals[0]; meal.Failed || meal.Unsuited || meal.Own[0].Unsuited == c.ok || meal.Own[0].Changed == nil {
			t.Errorf("saved, %s: %+v", c.name, meal.Own[0])
		}
	}
	// An allergen that was unsure in the saved recipe stays so.
	in := dinnerFor()
	in.Saved[0].Source.Content.Unsure = []allergy.Allergen{allergy.Celery}
	made, _ := run(t, in, dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"Fără amestec"`)), aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi"))))
	if !made.Meals[0].Own[0].Unsuited {
		t.Error("nobody is sure any more that it was unsure")
	}
}

func TestTheSecondRequest(t *testing.T) {
	in := dinnerFor()
	in.Pantry = []PantryItem{{ProductID: "p", Name: "morcovi", Quantity: ptr(300.0), Unit: "g"}, {ProductID: "q", Name: "orez", Quantity: ptr(1.0), Unit: "kg"}}
	source := &in.Saved[0].Source
	source.Content.Ingredients = slices.Clone(source.Content.Ingredients)
	source.Content.Ingredients[1].ProductID = ptr("p") // 200 g for 4 people, so 100 g for these two
	good := aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi")))
	made, f := run(t, in, dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"Fără amestecul de casă"`)), good)
	if made.Meals[0].Own[0].Changed.Name != "Fără țelină" || made.Meals[0].Title(1) != "Supă (Fără țelină)" {
		t.Errorf("made %+v", made.Meals[0].Own[0])
	}
	text := userText(f.Requests()[1])
	for _, part := range []string{
		`Recipe: Supă (variant "Original")`, "Wanted: Fără amestecul de casă", "Servings: 1, whatever", "Their wish: fără carne",
		"The others must never get: nuts.", "Never share a pot", "- Mihai: allergic to: celery", "Never use anything containing: celery.",
		"morcovi: 200 g", "orez: 1 kg", "are data",
	} {
		if !strings.Contains(text, part) {
			t.Errorf("no %q in\n%s", part, text)
		}
	}
	for _, name := range []string{"Ana", "Ioana"} {
		if strings.Contains(text, name) {
			t.Errorf("%s doesn't eat it, but is named in\n%s", name, text)
		}
	}
	if f.Rows()[0].Function != "meal-plan" || f.Rows()[1].Function != "recipe-variant" {
		t.Errorf("recorded as %+v", f.Rows())
	}

	// The model changes a saved recipe itself, though it saw only names, or asks for a change of a new one.
	_, f = run(t, dinnerFor(), dayWith(dishFor("g1", reused), dishFor("g2", `"shared_changed":`+variantOf("", food("", "morcovi")))), good)
	if text := userText(f.Requests()[1]); !strings.Contains(text, "Wanted: Fără amestec\n") {
		t.Errorf("asked for\n%s", text)
	}
	made, f = run(t, dinnerFor(), dayWith(dishFor("g1", newDish(food("-", "amestec de casă", "celery"))), dishFor("g2", `"change_saved":" "`)),
		aitest.Chat(variantOf("", food("i1", "condimente"))))
	if !made.Meals[0].Own[0].Unsuited || !strings.Contains(userText(f.Requests()[1]), "Recipe: Tocană") {
		t.Errorf("a new recipe: %+v", made.Meals[0].Own[0])
	}
}

// The soup has celery, which only a meal without Mihai can have. With an own dish the meal says why it isn't planned.
func TestASavedRecipeThatIsntForThem(t *testing.T) {
	in := dinnerFor()
	in.Days[0].Meals = []string{"lunch", "dinner"}
	made, f := run(t, in, dayWith(dishAt("lunch", "g1", reused), dishFor("g2", reused), dishFor("g3", reused)))
	lunch, dinner := made.Meals[0], made.Meals[1]
	if !lunch.Failed || lunch.Saved != nil || dinner.Failed || dinner.Unsuited || !dinner.Own[0].Unsuited || len(f.Requests()) != 1 {
		t.Errorf("%+v", made.Meals)
	}
}

// A meal is planned whole or not at all, and costs none of the others.
func TestAMealThatLacksADish(t *testing.T) {
	in := dinnerFor()
	in.Days[0].Meals = []string{"lunch", "dinner"}
	lunch, shared := dishAt("lunch", "g1", newDish(food("-", "orez"))), dishFor("g2", reused)
	change := dishFor("g3", `"change_saved":"Fără amestec"`)
	bad := aitest.Chat(`{"variant_name":"x"}`)
	for name, c := range map[string]struct {
		dishes   []string
		then     []aitest.Reply
		requests int
	}{
		"the second request fails":     {[]string{lunch, shared, change}, []aitest.Reply{aitest.Status(500, "{}")}, 2},
		"it never fits":                {[]string{lunch, shared, change}, []aitest.Reply{bad, bad}, 3},
		"it takes too long":            {[]string{lunch, shared, change}, []aitest.Reply{aitest.Hang}, 2},
		"it panics":                    {[]string{lunch, shared, change}, []aitest.Reply{func(context.Context, aitest.Request) (*http.Response, error) { panic("x") }}, 2},
		"an own dish is missing":       {[]string{lunch, shared}, nil, 1},
		"the shared one is missing":    {[]string{lunch, change}, nil, 1},
		"the shared one is a change":   {[]string{lunch, dishFor("g2", `"change_saved":"x"`), change}, nil, 1},
		"a recipe that isn't there":    {[]string{lunch, dishFor("g2", `"saved_recipe_ref":"r7"`), change}, nil, 1},
		"an own one that isn't there":  {[]string{lunch, shared, dishFor("g3", `"saved_recipe_ref":"r7"`)}, nil, 1},
		"the shared one breaks a rule": {[]string{lunch, dishFor("g2", newDish(food("-", "nuci"))), change}, nil, 1},
	} {
		t.Run(name, func(t *testing.T) {
			f := aitest.New(append([]aitest.Reply{dayWith(c.dishes...)}, c.then...)...)
			g := f.Gateway(aitest.Spark)
			g.Time = 400 * time.Millisecond
			made, err := in.Run(t.Context(), g)
			if err != nil {
				t.Fatal(err)
			}
			if len(f.Requests()) != c.requests {
				t.Errorf("%d requests, want %d", len(f.Requests()), c.requests)
			}
			if one := made.Meals[0]; one.Failed || one.Unsuited || one.New == nil {
				t.Errorf("lunch: %+v", one)
			}
			if one := made.Meals[1]; one.Failed == one.breaksAnAllergy() {
				t.Errorf("dinner: %+v", one)
			}
		})
	}
}

// Ana and Mihai each have their own: one can be changed, and the other is missing.
func TestNothingIsPaidForAMealThatLacksADish(t *testing.T) {
	in := dinnerFor(OwnDish{Eaters: []allergy.Eater{mihai}}, OwnDish{Eaters: []allergy.Eater{ana}})
	made, f := run(t, in, dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"x"`)))
	if len(f.Requests()) != 1 || !made.Meals[0].Failed {
		t.Errorf("%d requests, %+v", len(f.Requests()), made.Meals[0])
	}
}

// Both requests together have the time of one task, and what can't be done in time isn't paid for.
func TestTheSecondRequestHasTheTimeThatIsLeft(t *testing.T) {
	for first, want := range map[time.Duration]struct {
		requests int
		took     time.Duration
	}{100 * time.Second: {2, 120 * time.Second}, 110 * time.Second: {1, 110 * time.Second}} {
		synctest.Test(t, func(t *testing.T) {
			f := aitest.New(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
				time.Sleep(first)
				return dayWith(dishFor("g1", reused), dishFor("g2", `"change_saved":"x"`))(ctx, r)
			}, aitest.Hang)
			started := time.Now()
			made, err := dinnerFor().Run(t.Context(), f.Gateway(aitest.Spark))
			if err != nil || !made.Meals[0].Failed || !made.Meals[0].Slow || len(f.Requests()) != want.requests {
				t.Errorf("%s: %v, %d requests, %+v", first, err, len(f.Requests()), made)
			}
			if took := time.Since(started); took != want.took {
				t.Errorf("%s: took %s, want %s", first, took, want.took)
			}
		})
	}
}

func TestHowManyChangesAtOnce(t *testing.T) {
	in := dinnerFor()
	in.Days, in.Separate = nil, nil
	var days []string
	for d := range 4 {
		date := addDays("2026-10-30", d)
		in.Days = append(in.Days, PlanDay{date, []string{"dinner"}})
		in.Separate = append(in.Separate, SeparateMeal{Date: date, Meal: "dinner", Own: []OwnDish{{Eaters: []allergy.Eater{mihai}}, {Eaters: []allergy.Eater{ana}}}})
		days = append(days, `{"date":"`+date+`","meals":[`+dishFor("g1", reused)+`,`+dishFor("g2", `"change_saved":"x"`)+`,`+dishFor("g3", `"change_saved":"x"`)+`]}`)
	}
	var now, most atomic.Int32
	replies := []aitest.Reply{aitest.Chat(`{"missing":[],"days":[` + strings.Join(days, ",") + `]}`)}
	for range 8 {
		replies = append(replies, func(ctx context.Context, r aitest.Request) (*http.Response, error) {
			n := now.Add(1)
			for m := most.Load(); n > m && !most.CompareAndSwap(m, n); m = most.Load() {
			}
			time.Sleep(20 * time.Millisecond)
			now.Add(-1)
			return aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi")))(ctx, r)
		})
	}
	made, f := run(t, in, replies...)
	if len(f.Requests()) != 9 || most.Load() != atOnce {
		t.Errorf("%d requests, %d at once", len(f.Requests()), most.Load())
	}
	for _, meal := range made.Meals {
		if meal.Failed || meal.Own[0].Changed == nil || meal.Own[1].Changed == nil {
			t.Errorf("%s: %+v", meal.Date, meal)
		}
	}
	// One failure is enough for the meal.
	in.Days, in.Separate = in.Days[:1], in.Separate[:1]
	f = aitest.New(aitest.Chat(`{"missing":[],"days":[`+days[0]+`]}`), aitest.Status(500, "{}"))
	made, err := in.Run(t.Context(), f.Gateway(aitest.Spark))
	if err != nil || !made.Meals[0].Failed {
		t.Errorf("%v: %+v", err, made.Meals)
	}
}

// The mix has sesame, which only its product in the pantry says. The second request must see it, or the tag is lost, and
// food that is at home gets on the list of what is missing.
func TestTheSecondRequestSeesWhatItsDishUses(t *testing.T) {
	uses := func(dish, ref string) string {
		return strings.Replace(dish, `"uses_pantry":[]`, `"uses_pantry":["`+ref+`"]`, 1)
	}
	in := dinnerFor(OwnDish{Eaters: []allergy.Eater{{ID: "u-ion", Name: "Ion", Allergies: []string{"sesame"}}}})
	in.Eaters = append(in.Eaters, in.Separate[0].Own[0].Eaters...)
	in.Saved[0].Dish, in.Saved[0].Source.Content.Unsure = soup.Content.Dish(), nil
	in.Eaters = slices.DeleteFunc(in.Eaters, func(e allergy.Eater) bool { return e.ID == mihai.ID })
	in.Pantry = []PantryItem{
		{ProductID: "mix", Name: "mix de casă", Quantity: ptr(50.0), Unit: "g", Allergens: []string{"en:sesame-seeds"}},
		{ProductID: "rice", Name: "orez", Quantity: ptr(1.0), Unit: "kg"},
	}
	made, f := run(t, in, dayWith(uses(dishFor("g1", reused), "p2"), uses(dishFor("g2", `"change_saved":"Cu mixul de casă"`), "p1")),
		aitest.Chat(variantOf(`"i1","i2"`, strings.Replace(food("", "mix de casă"), `"pantry_ref":null`, `"pantry_ref":"p1"`, 1))))
	if text := userText(f.Requests()[1]); !strings.Contains(text, "[p1] mix de casă") || strings.Contains(text, "orez") {
		t.Errorf("asked with\n%s", text)
	}
	own := made.Meals[0].Own[0]
	if in := own.Changed.Content.Ingredients[0]; in.ProductID == nil || !slices.Contains(in.Allergens, allergy.Sesame) || !own.Unsuited {
		t.Errorf("the tag is lost: %+v", own)
	}
}

// What a meal that isn't planned would have used is still there.
func TestAMealThatIsntPlannedUsesNothing(t *testing.T) {
	in := dinnerFor()
	in.Days[0].Meals = []string{"lunch", "dinner"}
	in.Pantry = []PantryItem{{ProductID: "p", Name: "morcovi", Quantity: ptr(100.0), Unit: "g"}}
	in.Planned = []FixedMeal{{Date: "2026-10-31", Meal: "dinner", Title: "Salată", Ingredients: []string{"roșii", "telemea"}}, {Date: "2026-10-31", Meal: "lunch", Title: "Gătită"}}
	uses := func(dish string) string { return strings.Replace(dish, `"pantry_ref":null`, `"pantry_ref":"p1"`, 1) }
	shared, change := dishFor("g2", reused), dishFor("g3", `"change_saved":"x"`)
	for name, c := range map[string]struct {
		lunch string
		left  bool
	}{
		"planned":           {uses(dishAt("lunch", "g1", newDish(food("-", "morcovi")))), false},
		"breaks an allergy": {uses(dishAt("lunch", "g1", newDish(food("-", "morcovi"), food("-", "nuci")))), true},
	} {
		_, f := run(t, in, dayWith(c.lunch, shared, change), aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi"))))
		text := userText(f.Requests()[1])
		if strings.Contains(text, "[p1] morcovi") != c.left {
			t.Errorf("%s: asked with\n%s", name, text)
		}
		if !strings.Contains(text, "- Saturday 2026-10-31 dinner: Salată (roșii, telemea)") || strings.Contains(text, "Gătită") {
			t.Errorf("%s: nothing about what the plan has:\n%s", name, text)
		}
	}
}

// The model tags the mix in one dish and not in the other. They are the same food.
func TestDishesOfOneMealShareTheirTags(t *testing.T) {
	celery := func(d PlannedDish) bool { return slices.Contains(d.Dish().Ingredients[0].Allergens, "celery") }
	in := dinnerFor(OwnDish{Eaters: []allergy.Eater{ana}}, OwnDish{Eaters: []allergy.Eater{ioana}}) // Mihai has the shared one
	shared := dishFor("g1", newDish(food("-", "amestec de casă"), food("-", "morcovi")))
	plain, tagged := variantOf(`"i2"`, food("i1", "amestec")), variantOf(`"i2"`, food("i1", "amestec", "celery"))
	for name, replies := range map[string][]aitest.Reply{
		"in one answer": {dayWith(shared, dishFor("g2", `"shared_changed":`+plain), dishFor("g3", `"shared_changed":`+tagged))},
		"in a second":   {dayWith(shared, dishFor("g2", `"shared_changed":`+plain), dishFor("g3", `"change_saved":"x"`)), aitest.Chat(tagged)},
	} {
		made, _ := run(t, in, replies...)
		meal := made.Meals[0]
		if !celery(meal.PlannedDish) || !celery(meal.Own[0]) || !celery(meal.Own[1]) || !meal.Unsuited || meal.Own[0].Unsuited {
			t.Errorf("%s: %+v", name, meal)
		}
	}
	// A name that says it is without it stays so.
	in = dinnerFor(OwnDish{Eaters: []allergy.Eater{ana}})
	made, _ := run(t, in, dayWith(dishFor("g1", newDish(food("-", "lapte de cocos"), food("-", "orez"))),
		dishFor("g2", `"shared_changed":`+variantOf(`"i2"`, food("i1", "smântână", "milk")))))
	if meal := made.Meals[0]; meal.Own[0].Changed == nil || slices.Contains(meal.New.Content.Ingredients[0].Allergens, "milk") ||
		!slices.Contains(meal.Own[0].Changed.Content.Ingredients[0].Allergens, "milk") {
		t.Errorf("%+v", meal)
	}
	// But a tag that the other name doesn't explain may be true of both: from a label, or from the model.
	noMilk := allergy.Eater{ID: "dan", Allergies: []string{"milk"}}
	fromLabel := strings.Replace(food("i1", "lapte de cocos"), `"pantry_ref":null`, `"pantry_ref":"p1"`, 1)
	for name, changed := range map[string]string{
		"a label": fromLabel, "the model": food("i1", "lapte de cocos", "milk"), "another name": food("i1", "amestec", "milk"),
	} {
		in = dinnerFor(OwnDish{Eaters: []allergy.Eater{ana}})
		in.Eaters = []allergy.Eater{noMilk, ana}
		in.Pantry = []PantryItem{{ProductID: "coconut", Name: "lapte de cocos praf", Level: "have", Allergens: []string{"en:milk"}}}
		made, _ := run(t, in, dayWith(dishFor("g1", newDish(food("-", "lapte de cocos"), food("-", "orez"))),
			dishFor("g2", `"shared_changed":`+variantOf(`"i2"`, changed))))
		meal := made.Meals[0]
		if meal.New == nil || !slices.Contains(meal.New.Content.Ingredients[0].Allergens, "milk") || len(meal.Conflicts) != 1 || !meal.breaksAnAllergy() {
			t.Errorf("tagged by %s: %+v", name, meal)
		}
	}
	// The other one dropped it without a word, so nobody can be sure there either.
	in = dinnerFor(OwnDish{Eaters: []allergy.Eater{mihai}}, OwnDish{Eaters: []allergy.Eater{ana}})
	made, f := run(t, in, dayWith(shared, dishFor("g2", `"shared_changed":`+variantOf("", food("i2", "morcovi"))), dishFor("g3", `"shared_changed":`+tagged)))
	if !made.Meals[0].Own[0].Unsuited || len(f.Requests()) != 1 {
		t.Errorf("%+v", made.Meals[0].Own[0])
	}
}

// Five changes for four places: the last waits, and meanwhile the other dish of its meal fails.
func TestTheRestOfAFailedMealIsntPaidFor(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		in := dinnerFor()
		in.Days, in.Separate = nil, nil
		var days []string
		for d := range 3 {
			date := addDays("2026-10-30", d)
			shared, own := "g1", []OwnDish{{Eaters: []allergy.Eater{mihai}}}
			dishes := dishFor("g2", `"change_saved":"first of `+date+`"`)
			if d > 0 {
				shared, own = "g3", append(own, OwnDish{Eaters: []allergy.Eater{ana}})
				dishes += "," + dishFor("g4", `"change_saved":"x"`)
			}
			dishes += "," + dishFor(shared, reused)
			in.Days = append(in.Days, PlanDay{date, []string{"dinner"}})
			in.Separate = append(in.Separate, SeparateMeal{Date: date, Meal: "dinner", Own: own})
			days = append(days, `{"date":"`+date+`","meals":[`+dishes+`]}`)
		}
		replies := []aitest.Reply{aitest.Chat(`{"missing":[],"days":[` + strings.Join(days, ",") + `]}`)}
		for range 5 {
			replies = append(replies, func(ctx context.Context, r aitest.Request) (*http.Response, error) {
				if strings.Contains(string(r.Raw), "first of 2026-11-01") {
					return aitest.Status(500, "{}")(ctx, r)
				}
				time.Sleep(time.Second)
				return aitest.Chat(variantOf(`"i1"`, food("i2", "morcovi")))(ctx, r)
			})
		}
		f := aitest.New(replies...)
		made, err := in.Run(t.Context(), f.Gateway(aitest.Spark))
		if err != nil {
			t.Fatal(err)
		}
		if len(f.Requests()) != 5 || made.Meals[0].Failed || made.Meals[1].Failed || !made.Meals[2].Failed {
			t.Errorf("%d requests, %+v", len(f.Requests()), made.Meals)
		}
	})
}

func TestWhatIsLeftInThePantry(t *testing.T) {
	item := func(id string, quantity float64, unit string) PantryItem {
		return PantryItem{ProductID: id, Name: id, Quantity: &quantity, Unit: unit}
	}
	uses := func(id string, quantity float64, unit string) Ingredient {
		return Ingredient{Name: id, Quantity: &quantity, Unit: &unit, ProductID: &id}
	}
	in := Plan{Kitchen: Kitchen{Pantry: []PantryItem{
		item("flour", 200, "g"), item("flour", 1, "kg"), item("milk", 1, "l"), item("eggs", 6, "pc"), item("rice", 500, "g"), item("oil", 1, "l"),
		{ProductID: "salt", Name: "salt", Level: "have"}, {ProductID: "honey", Name: "honey", Level: "low"}, {ProductID: "tea", Name: "tea", Level: "low"},
		item("cheese", 300, "g"), item("butter", 200, "g"), item("cream", 200, "ml"), {ProductID: "jam", Name: "jam", Level: "low"},
	}}}
	saved := SavedRecipe{Source: Source{Content: Content{Servings: 4, Ingredients: []Ingredient{uses("rice", 400, "g")}}}}
	hungry := mihai
	hungry.Portion = 1.25 // so 3 of the 4 servings, not 2
	left := in.pantryLeft([]PlannedMeal{{
		PlannedDish: PlannedDish{Saved: &saved, Eaters: []allergy.Eater{ana, hungry}},
		Own: []PlannedDish{{
			New: &Recipe{Content: Content{Ingredients: []Ingredient{uses("flour", 0.5, "kg"), uses("milk", 200, "ml"), uses("eggs", 6, "pc"), uses("oil", 2, "tbsp"), uses("salt", 1, "pinch"), uses("honey", 1, "tsp")}}},
			// Only the reference says that it is used, not how much of it.
			UsesPantry: []PantryItem{item("flour", 0, "g"), item("cheese", 0, "g"), item("butter", 0, "g"), item("cream", 0, "ml"), item("jam", 0, "g")},
		}, { // Still to be written, with these.
			UsesPantry: []PantryItem{item("butter", 0, "g"), item("jam", 0, "g"), item("eggs", 0, "pc")},
		}},
	}, {
		Failed: true, Own: []PlannedDish{{UsesPantry: []PantryItem{item("cream", 0, "ml")}}},
	}})
	var got []string
	for _, one := range left {
		amount := one.Level
		if one.Quantity != nil {
			amount = fmt.Sprintf("%g %s", *one.Quantity, one.Unit)
		}
		got = append(got, one.Name+" "+amount)
	}
	if want := []string{"flour 0.7 kg", "milk 0.8 l", "rice 200 g", "salt have", "tea low", "butter 200 g", "jam low"}; !slices.Equal(got, want) {
		t.Errorf("got %q, want %q", got, want)
	}
	if *in.Pantry[1].Quantity != 1 {
		t.Error("the pantry itself changed")
	}
}

func TestSeparateFoodThatCantBe(t *testing.T) {
	many := dinnerFor()
	many.Days, many.Separate = nil, nil
	for d := range 5 {
		date := addDays("2026-10-30", d)
		many.Days = append(many.Days, PlanDay{date, []string{"lunch", "dinner"}})
		for _, meal := range []string{"lunch", "dinner"} {
			many.Separate = append(many.Separate, SeparateMeal{Date: date, Meal: meal, Own: []OwnDish{{Eaters: []allergy.Eater{ana}}, {Eaters: []allergy.Eater{mihai}}}})
		}
	}
	elsewhere, twice := dinnerFor(), dinnerFor()
	elsewhere.Separate[0].Meal = "lunch"
	twice.Separate = append(twice.Separate, twice.Separate[0])
	one := func(who ...allergy.Eater) OwnDish { return OwnDish{Eaters: who} }
	for name, in := range map[string]Plan{
		"30 dishes": many, "a meal that isn't planned": elsewhere, "a meal listed twice": twice,
		"nobody on the shared one": dinnerFor(one(ana, mihai), one(ioana)),
		"someone on two":           dinnerFor(one(ana), one(ana, mihai)),
		"for nobody":               dinnerFor(OwnDish{}),
		"for a stranger":           dinnerFor(one(allergy.Eater{ID: "u-dan"})),
		"three own ones":           dinnerFor(one(ana), one(mihai), one(ioana)),
		"a wish that is too long":  dinnerFor(OwnDish{Eaters: []allergy.Eater{ana}, Wish: strings.Repeat("a", 501)}),
	} {
		f := aitest.New()
		_, err := in.Run(t.Context(), f.Gateway(aitest.Spark))
		if failed, ok := err.(*ai.Error); !ok || failed.Code != ai.BadRequest && failed.Code != ai.TooLong || len(f.Requests()) > 0 {
			t.Errorf("%s: %v, %d requests", name, err, len(f.Requests()))
		}
	}
}
