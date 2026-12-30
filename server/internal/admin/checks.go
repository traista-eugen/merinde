package admin

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"math"
	"regexp"
	"slices"
	"sync"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// The two tests behind the website: one minimal call that proves a key works, and the app's own tasks on made-up
// data.

const (
	keyTime     = 25 * time.Second
	primaryTime = ai.PrimaryTime
)

type keyTest struct {
	OK    bool      `json:"ok"`
	At    time.Time `json:"at"`
	Ms    int64     `json:"ms"`
	Model string    `json:"model"`
	// Error is why it failed. The page has a sentence for each: key_refused, no_access, no_credit, rate_limited,
	// model_unavailable, unreachable, rejected.
	Error *string `json:"error"`
}

var keyTask = ai.Task{
	Name: "key-test", Effort: ai.Minimal,
	System: "You are a health check. Reply with the JSON object the schema describes.",
	Schema: ai.Object(ai.Prop("ok", ai.Bool().Describe("Always true."))),
	// Thinking shares this; with too little the reply is cut off.
	MaxTokens: 1000,
}

func testKey(ctx context.Context, g *ai.Gateway, target ai.Target) keyTest {
	start := time.Now()
	test := keyTest{OK: true, At: start.UTC(), Model: target.Model}
	_, err := ai.Run[struct{ OK bool }](ctx, g.Only(target, keyTime, 1), keyTask, ai.Call{Locale: "en", Input: ai.Text("Is this key working?")})
	// An odd answer is still an answer: the key was accepted.
	if failed, ok := errors.AsType[*ai.Error](err); err != nil && (!ok || failed.Code != ai.InvalidOutput && failed.Code != ai.Refused) {
		test.OK, test.Error = false, new(keyProblem(failed))
	}
	test.Ms = time.Since(start).Milliseconds()
	return test
}

var (
	aboutMoney = regexp.MustCompile(`(?i)credit|quota|billing`)
	aboutKeys  = regexp.MustCompile(`(?i)api.?key`)
)

func keyProblem(err *ai.Error) string {
	// Providers disagree on the status for some of these, so look at the text too.
	switch {
	case err == nil || err.Code == ai.Timeout || err.Status == 0:
		return "unreachable"
	case err.Status == 401:
		return "key_refused"
	case err.Status == 403:
		return "no_access"
	case err.Status == 402 || aboutMoney.MatchString(err.Details):
		return "no_credit"
	case err.Status == 429:
		return "rate_limited"
	case err.Status == 404:
		return "model_unavailable"
	case err.Status >= 500:
		return "unreachable"
	case aboutKeys.MatchString(err.Details):
		return "key_refused"
	}
	return "rejected"
}

// Made up: no real brand, shop or person.
var (
	//go:embed samples/label.jpg
	sampleLabel []byte
	//go:embed samples/receipt.jpg
	sampleReceipt []byte
)

// The label also shows a production date and a column per 150 g, which are easy to read by mistake.
const (
	labelToday   = "2026-12-27"
	labelExpires = "2027-01-17"
)

var (
	labelPer100 = []float64{64, 3.5, 4.7, 4.5, 3.3, 0.1} // kcal, fat, carbs, sugars, protein, salt
	receiptPaid = []float64{14.98, 5.29, 7.63, 7.49, 12.49, 4.79, 6.29, 0.79}
)

type sampleTest struct {
	At      time.Time      `json:"at"`
	Model   string         `json:"model"`
	Results []sampleResult `json:"results"`
}

type sampleResult struct {
	Name string  `json:"name"`
	OK   bool    `json:"ok"`
	Note *string `json:"note"`
	Ms   int64   `json:"ms"`
}

// testOnSamples runs one task of each kind on one provider, side by side. There is no backup, but each gets only
// the time it would have as a primary with one.
func testOnSamples(ctx context.Context, g *ai.Gateway, target ai.Target, now time.Time) sampleTest {
	g = g.Only(target, primaryTime, 0)
	inDays := func(n int) string { return now.UTC().AddDate(0, 0, n).Format(time.DateOnly) }
	today := inDays(0)
	kitchen := tasks.Kitchen{Locale: "ro", Today: today, Eaters: []allergy.Eater{{ID: "p1", Name: "Ana", Allergies: []string{"peanuts"}}}}

	one := func(n float64) *float64 { return &n }
	samples := []struct {
		name string
		run  func() (ok bool, note string, err error)
	}{
		{"Recipe", func() (bool, string, error) {
			k := kitchen
			k.Pantry = []tasks.PantryItem{
				{ProductID: "p-1", Name: "ouă", Quantity: one(6), Unit: "pc"},
				{ProductID: "p-2", Name: "mălai", Quantity: one(1), Unit: "kg"},
				{ProductID: "p-3", Name: "smântână", ExpiresOn: inDays(2)},
			}
			made, err := tasks.Generate{Kitchen: k, Request: "o cină rapidă cu ce am în casă", Servings: 4}.Run(ctx, g)
			return allergens(len(made.Allergy.Conflicts), err)
		}},
		{"3-day plan", func() (bool, string, error) {
			k := kitchen
			k.Pantry = []tasks.PantryItem{{ProductID: "p-1", Name: "linte", Quantity: one(500), Unit: "g"}}
			plan := tasks.Plan{Kitchen: k, Servings: 4}
			for n := range 3 {
				plan.Days = append(plan.Days, tasks.PlanDay{Date: inDays(n), Meals: []string{"dinner"}})
			}
			made, err := plan.Run(ctx, g)
			conflicts := 0
			for _, meal := range made.Meals { // the app saves the rest, but a model that leaves out a meal isn't good
				if meal.Failed && meal.Slow {
					return false, "too slow", err
				}
				if meal.Failed {
					return false, "a meal is missing", err
				}
				conflicts += len(meal.Conflicts)
			}
			return allergens(conflicts, err)
		}},
		{"Separate food", func() (bool, string, error) {
			made, err := separateSample(kitchen, today).Run(ctx, g)
			conflicts := 0
			for _, meal := range made.Meals {
				if meal.Failed && meal.Slow {
					return false, "too slow", err
				}
				if meal.Failed {
					return false, "a dish is missing", err
				}
				for _, dish := range meal.Dishes() {
					if dish.Unsuited {
						conflicts++
					}
				}
			}
			return allergens(conflicts, err)
		}},
		{"Pantry text", func() (bool, string, error) {
			items, err := tasks.ReadList{Locale: "ro", Today: today, Text: "2 l lapte, o pungă de cartofi, 10 ouă și niște mărar"}.Run(ctx, g)
			return len(items) == 4, fmt.Sprintf("%d of 4 items", len(items)), err
		}},
		{"Receipt", func() (bool, string, error) {
			read, err := tasks.ReadReceipt{Locale: "ro", Today: today, Photos: photo(sampleReceipt)}.Run(ctx, g)
			var paid []float64
			for _, line := range read.Lines {
				paid = append(paid, line.PaidPrice)
			}
			right := 0
			for _, price := range receiptPaid {
				if at := slices.IndexFunc(paid, func(p float64) bool { return math.Abs(p-price) < 0.005 }); at >= 0 {
					paid = slices.Delete(paid, at, at+1)
					right++
				}
			}
			return right == len(receiptPaid), fmt.Sprintf("%d of %d prices right", right, len(receiptPaid)), err
		}},
		{"Label", func() (bool, string, error) {
			read, err := tasks.ReadLabel{Locale: "ro", Today: labelToday, Photos: photo(sampleLabel)}.Run(ctx, g)
			right, all := labelRight(read)
			return right == all, fmt.Sprintf("%d of %d values right", right, all), err
		}},
		{"Nutrition", func() (bool, string, error) {
			found, err := tasks.EstimateFoods{Locale: "ro", Foods: sampleFoods}.Run(ctx, g)
			right := foodsRight(found)
			return right == len(sampleFoods), fmt.Sprintf("%d of %d foods right", right, len(sampleFoods)), err
		}},
	}
	test := sampleTest{At: now.UTC(), Model: target.Model, Results: make([]sampleResult, len(samples))}
	var running sync.WaitGroup
	for i, sample := range samples {
		running.Go(func() {
			start := time.Now()
			ok, note, err := sample.run()
			if err != nil {
				ok, note = false, "no answer"
				if failed, is := errors.AsType[*ai.Error](err); is && (failed.Code == ai.InvalidOutput || failed.Code == ai.Refused) {
					note = "wrong answer format"
				} else if is && failed.Code == ai.Timeout {
					note = "too slow"
				}
			}
			result := sampleResult{Name: sample.name, OK: ok, Ms: time.Since(start).Milliseconds()}
			if note != "" {
				result.Note = &note
			}
			test.Results[i] = result
		})
	}
	running.Wait()
	return test
}

// separateSample is a dinner at which Ana, who can't have peanuts, eats something else. The favourite has some, so the
// likely answer takes both requests: that recipe for Radu, and a change of it for Ana.
func separateSample(k tasks.Kitchen, today string) tasks.Plan {
	amount, unit := 200.0, "g"
	noodles := tasks.Content{
		Servings: 2, TotalMinutes: 20, Steps: []string{"Fierbe tăițeii.", "Amestecă-i cu legumele și sosul.", "Presară arahidele."},
		Ingredients: []tasks.Ingredient{
			{Name: "tăiței de orez", Quantity: &amount, Unit: &unit}, {Name: "legume", Quantity: &amount, Unit: &unit},
			{Name: "arahide", Quantity: &amount, Unit: &unit, Allergens: []allergy.Allergen{allergy.Peanuts}},
		},
	}
	ana := k.Eaters
	k.Eaters = append([]allergy.Eater{{ID: "p2", Name: "Radu"}}, ana...)
	return tasks.Plan{
		Kitchen: k, Servings: 2, PreferFavourites: true,
		Days:     []tasks.PlanDay{{Date: today, Meals: []string{"dinner"}}},
		Separate: []tasks.SeparateMeal{{Date: today, Meal: "dinner", Own: []tasks.OwnDish{{Eaters: ana}}}},
		Saved: []tasks.SavedRecipe{{
			VariantID: "v-1", Title: "Tăiței cu arahide", Favourite: true, Dish: noodles.Dish(),
			Source: tasks.Source{Title: "Tăiței cu arahide", VariantName: "Original", Content: noodles},
		}},
	}
}

// sampleFoods: "prune" are fresh plums in Romanian, and dried ones, with five times the calories, in English.
var sampleFoods = []tasks.Food{{Name: "ulei de floarea-soarelui"}, {Name: "ouă", Units: []string{"pc"}}, {Name: "prune"}, {Name: "sare"}}

// foodsRight counts the sample foods with calories, and for the egg a weight, that any table would agree with.
func foodsRight(found map[int]nutrition.Estimate) (right int) {
	for i, kcal := range [][2]float64{{860, 902}, {120, 170}, {35, 65}, {0, 5}} {
		e, ok := found[i]
		if !ok || e.Per100 == nil || e.Per100.Kcal < kcal[0] || e.Per100.Kcal > kcal[1] {
			continue
		}
		if piece := e.Weights.Piece; i == 1 && (piece == nil || *piece < 40 || *piece > 80) {
			continue
		}
		right++
	}
	return right
}

func allergens(conflicts int, err error) (bool, string, error) {
	if conflicts > 0 {
		return false, "used an allergen", err
	}
	return true, "", err
}

func photo(jpeg []byte) []ai.Part { return []ai.Part{{Image: jpeg, Type: "image/jpeg"}} }

func labelRight(read tasks.Label) (right, all int) {
	if read.Expiry != nil && read.Expiry.ExpiresOn == labelExpires {
		right++
	}
	if n := read.Nutrition; n != nil {
		for i, value := range []*float64{n.Kcal, n.Fat, n.Carbs, n.Sugars, n.Protein, n.Salt} {
			if value != nil && *value == labelPer100[i] {
				right++
			}
		}
	}
	return right, 1 + len(labelPer100)
}
