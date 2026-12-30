package tasks

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// twoDays is a plan of four meals for Mihai, who can't have celery, with one onion of 100 g and a kilo of rice.
func twoDays() Plan {
	k := kitchen
	k.Eaters = []allergy.Eater{mihai}
	onion, rice := 100.0, 1000.0
	k.Pantry = []PantryItem{
		{ProductID: "onion", Name: "ceapă", Quantity: &onion, Unit: "g"}, {ProductID: "rice", Name: "orez", Quantity: &rice, Unit: "g"},
	}
	return Plan{
		Kitchen: k, Servings: 1, Avoid: []string{"Musaca"}, Request: "ceva ușor",
		Days: []PlanDay{{"2026-10-30", []string{"lunch", "dinner"}}, {"2026-10-31", []string{"lunch", "dinner"}}},
	}
}

// planned is a new dish of 100 g of the food for a meal. A reference like "p1" takes it from the pantry.
func planned(meal, title, name, ref string, allergens ...string) string {
	from, uses := "null", "[]"
	if ref != "" {
		from, uses = `"`+ref+`"`, `["`+ref+`"]`
	}
	dish := strings.Replace(strings.Replace(newDish(food("-", name, allergens...)), "Tocană", title, 1), `"pantry_ref":null`, `"pantry_ref":`+from, 1)
	return `{"meal":"` + meal + `","uses_pantry":` + uses + `,` + dish + `}`
}

func day(date string, meals ...string) string {
	return `{"date":"` + date + `","meals":[` + strings.Join(meals, ",") + `]}`
}

func days(list ...string) aitest.Reply {
	return aitest.Chat(`{"missing":[{"name":"sare","quantity":null,"unit":null}],"days":[` + strings.Join(list, ",") + `]}`)
}

func titles(p Planned) (list []string) {
	for _, m := range p.Meals {
		title := m.Title(0)
		if m.Failed {
			title = "failed"
		}
		list = append(list, m.Date[8:]+" "+m.Meal+" "+title)
	}
	return list
}

func wantTitles(t *testing.T, p Planned, want ...string) {
	t.Helper()
	if got := titles(p); !slices.Equal(got, want) {
		t.Errorf("got %q, want %q", got, want)
	}
}

// What is there stays, and only the rest is asked for, by a model that knows what is planned and what food is left.
func TestALackingMealIsAskedForOnceMore(t *testing.T) {
	in := twoDays()
	in.Planned = []FixedMeal{{Date: "2026-10-29", Meal: "dinner", Title: "Sarmale", Ingredients: []string{"varză"}}}
	made, f := run(t, in,
		days(day("2026-10-30", planned("lunch", "Supă", "ceapă", "p1"), planned("dinner", "Pilaf", "orez", "p2")), day("2026-10-31", planned("lunch", "Salată", "roșii", ""))),
		days(day("2026-10-31", planned("dinner", "Omletă", "orez", "p1"))),
	)
	wantTitles(t, made, "30 lunch Supă", "30 dinner Pilaf", "31 lunch Salată", "31 dinner Omletă")
	if len(f.Requests()) != 2 || len(f.Rows()) != 2 || len(made.Missing) != 2 {
		t.Fatalf("%d requests, %d in the usage, %d missing", len(f.Requests()), len(f.Rows()), len(made.Missing))
	}
	text := userText(f.Requests()[1])
	for _, part := range []string{
		"Plan these meals:\n- Saturday 2026-10-31: dinner\n\n",
		"- Thursday 2026-10-29 dinner: Sarmale (varză)\n", "- Friday 2026-10-30 lunch: Supă\n", "- Friday 2026-10-30 dinner: Pilaf\n", "- Saturday 2026-10-31 lunch: Salată\n",
		"Not wanted: Musaca", "ceva ușor", "[p1] orez", "allergic to: celery",
	} {
		if !strings.Contains(text, part) {
			t.Errorf("no %q in\n%s", part, text)
		}
	}
	if strings.Contains(text, "] ceapă") {
		t.Errorf("the onion is used up already:\n%s", text)
	}
	if uses := made.Meals[3].UsesPantry; len(uses) != 1 || uses[0].ProductID != "rice" {
		t.Errorf("p1 of the second request is the rice, got %+v", uses)
	}
}

// A saved recipe uses what it takes for those eating, and a meal that won't be saved uses nothing.
func TestTheLackingMealsGetTheRightPantry(t *testing.T) {
	in := twoDays()
	grams, unit, id := 900.0, "g", "rice"
	big := Source{Title: "Pilaf mare", Content: Content{Servings: 1, Ingredients: []Ingredient{{Name: "orez", Quantity: &grams, Unit: &unit, ProductID: &id}}}}
	in.Saved = []SavedRecipe{{VariantID: "v-big", Title: big.Title, Dish: big.Content.Dish(), Source: big}}
	_, f := run(t, in,
		days(day("2026-10-30", `{"meal":"lunch","uses_pantry":["p2"],"saved_recipe_ref":"r1"}`, planned("dinner", "Supă de țelină", "ceapă", "p1", "celery")),
			day("2026-10-31", planned("lunch", "Salată", "roșii", ""))),
		days(day("2026-10-31", planned("dinner", "Omletă", "ouă", "", "eggs"))))
	text := userText(f.Requests()[1])
	for _, part := range []string{"orez: 100 g", "ceapă: 100 g"} {
		if !strings.Contains(text, part) {
			t.Errorf("no %q in\n%s", part, text)
		}
	}
}

// A whole week in which one day comes in two pieces and another one empty: still one plan.
func TestAWeekWithMoreEntriesThanDays(t *testing.T) {
	in := twoDays()
	in.Days = nil
	var list []string
	for d := range 7 {
		date := fmt.Sprintf("2026-11-0%d", d+1)
		in.Days = append(in.Days, PlanDay{date, []string{"lunch", "dinner"}})
		lunch, dinner := planned("lunch", fmt.Sprint("Prânz ", d), "orez", ""), planned("dinner", fmt.Sprint("Cină ", d), "orez", "")
		switch d {
		case 2:
			list = append(list, day(date, lunch), day(date, dinner))
		case 4:
			list = append(list, day(date))
		default:
			list = append(list, day(date, lunch, dinner))
		}
	}
	made, f := run(t, in, days(list...), days(day("2026-11-05", planned("lunch", "Prânz 4", "orez", ""), planned("dinner", "Cină 4", "orez", ""))))
	for i, meal := range made.Meals {
		if want := fmt.Sprint([]string{"Prânz ", "Cină "}[i%2], i/2); meal.Failed || meal.Title(0) != want {
			t.Errorf("%s %s: %q, want %q", meal.Date, meal.Meal, meal.Title(0), want)
		}
	}
	if len(made.Meals) != 14 || len(f.Requests()) != 2 {
		t.Errorf("%d meals, %d requests", len(made.Meals), len(f.Requests()))
	}
}

// A model that has to think more is only spared for Minimal, which is for the admin's key test.
func TestNoTaskThinksMinimally(t *testing.T) {
	for _, task := range allTasks {
		if task.Effort == ai.Minimal || task.Effort == "" {
			t.Errorf("%s: %q", task.Name, task.Effort)
		}
	}
}

func TestADayInTwoPieces(t *testing.T) {
	made, f := run(t, twoDays(), days(
		day("2026-10-30", planned("lunch", "Supă", "ceapă", "")), day("2026-10-31", planned("lunch", "Salată", "roșii", ""), planned("dinner", "Omletă", "ouă", "", "eggs")),
		day("2026-10-30", planned("dinner", "Pilaf", "orez", "")),
	))
	wantTitles(t, made, "30 lunch Supă", "30 dinner Pilaf", "31 lunch Salată", "31 dinner Omletă")
	if len(f.Requests()) != 1 {
		t.Errorf("%d requests, want 1", len(f.Requests()))
	}
}

// The second answer is checked like the first: nothing gets past an allergy because it came late.
func TestALateMealIsCheckedForAllergies(t *testing.T) {
	in := twoDays()
	in.Days = in.Days[:1]
	made, _ := run(t, in, days(day("2026-10-30", planned("lunch", "Supă", "ceapă", ""))), days(day("2026-10-30", planned("dinner", "Piure", "țelină", ""))))
	if len(made.Meals[0].Conflicts) != 0 || len(made.Meals[1].Conflicts) == 0 {
		t.Errorf("got %+v and %+v", made.Meals[0].Conflicts, made.Meals[1].Conflicts)
	}
}

// Nobody is asked a third time, and what was planned is never lost.
func TestWhatStaysLackingCostsOnlyItself(t *testing.T) {
	first := days(day("2026-10-30", planned("lunch", "Supă", "ceapă", ""), planned("dinner", "Pilaf", "orez", "")))
	for name, second := range map[string][]aitest.Reply{
		"left out again": {days(day("2026-10-31", planned("dinner", "Omletă", "ouă", "", "eggs")))},
		"another day":    {days(day("2026-10-30", planned("dinner", "Altceva", "ouă", "", "eggs")))},
		"provider down":  {aitest.Status(500, "{}"), aitest.Status(500, "{}")},
		"not an answer":  {aitest.Chat("{}"), aitest.Chat("{}")},
	} {
		t.Run(name, func(t *testing.T) {
			made, f := run(t, twoDays(), append([]aitest.Reply{first}, second...)...)
			last := "31 dinner failed"
			if name == "left out again" {
				last = "31 dinner Omletă"
			}
			wantTitles(t, made, "30 lunch Supă", "30 dinner Pilaf", "31 lunch failed", last)
			if made.Meals[2].Slow || len(f.Requests()) > 3 {
				t.Errorf("slow %t, %d requests", made.Meals[2].Slow, len(f.Requests()))
			}
		})
	}
}

// A saved recipe that doesn't exist is a meal left out, not a lost plan.
func TestAnUnknownSavedRecipeIsAskedForAgain(t *testing.T) {
	in := twoDays()
	in.Days = in.Days[:1]
	made, f := run(t, in,
		days(day("2026-10-30", planned("lunch", "Supă", "ceapă", ""), `{"meal":"dinner","uses_pantry":[],"saved_recipe_ref":"r7"}`)),
		days(day("2026-10-30", planned("dinner", "Pilaf", "orez", ""))))
	wantTitles(t, made, "30 lunch Supă", "30 dinner Pilaf")
	if len(f.Requests()) != 2 {
		t.Errorf("%d requests, want 2", len(f.Requests()))
	}
}

func TestAPlanWithNoneOfTheMeals(t *testing.T) {
	wrong := days(day("2026-11-05", planned("lunch", "Supă", "ceapă", "")))
	f := aitest.New(wrong, wrong)
	_, err := twoDays().Run(t.Context(), f.Gateway(aitest.Spark))
	if failed, ok := errors.AsType[*ai.Error](err); !ok || failed.Code != ai.InvalidOutput || len(f.Requests()) != 2 {
		t.Errorf("got %v after %d requests", err, len(f.Requests()))
	}
	// The app says what went wrong: here that the AI can't be reached.
	f = aitest.New(wrong, aitest.Status(500, "{}"), aitest.Status(500, "{}"))
	_, err = twoDays().Run(t.Context(), f.Gateway(aitest.Spark))
	if failed, ok := errors.AsType[*ai.Error](err); !ok || failed.Code != ai.Upstream {
		t.Errorf("got %v", err)
	}
}

// One meal is asked for and the day comes empty: it gets a second try, also with separate food.
func TestTheOnlyMealIsLeftOut(t *testing.T) {
	in := twoDays()
	in.Days = []PlanDay{{"2026-10-30", []string{"dinner"}}}
	made, f := run(t, in, days(day("2026-10-30")), days(day("2026-10-30", planned("dinner", "Pilaf", "orez", ""))))
	wantTitles(t, made, "30 dinner Pilaf")
	if len(f.Requests()) != 2 {
		t.Errorf("%d requests, want 2", len(f.Requests()))
	}
	made, f = run(t, dinnerFor(), dayWith(), dayWith(dishFor("g1", reused), dishFor("g2", newDish(food("-", "orez")))))
	if len(f.Requests()) != 2 || made.Meals[0].Failed {
		t.Errorf("separate food: %d requests, %+v", len(f.Requests()), made.Meals)
	}
}

// Both requests together have the time of one task, and what can't be done in time isn't paid for.
func TestTheLackingMealsHaveTheTimeThatIsLeft(t *testing.T) {
	for first, want := range map[time.Duration]struct {
		requests int
		took     time.Duration
	}{85 * time.Second: {2, 120 * time.Second}, 95 * time.Second: {1, 95 * time.Second}} {
		synctest.Test(t, func(t *testing.T) {
			f := aitest.New(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
				time.Sleep(first)
				return days(day("2026-10-30", planned("lunch", "Supă", "ceapă", ""), planned("dinner", "Pilaf", "orez", "")))(ctx, r)
			}, aitest.Hang)
			started := time.Now()
			made, err := twoDays().Run(t.Context(), f.Gateway(aitest.Spark))
			if err != nil || len(f.Requests()) != want.requests {
				t.Fatalf("%s: %v, %d requests", first, err, len(f.Requests()))
			}
			wantTitles(t, made, "30 lunch Supă", "30 dinner Pilaf", "31 lunch failed", "31 dinner failed")
			if took := time.Since(started); took != want.took || !made.Meals[2].Slow || made.Meals[0].Slow {
				t.Errorf("%s: took %s, want %s; %+v", first, took, want.took, made.Meals)
			}
		})
	}
}
