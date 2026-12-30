package tasks

import (
	"context"
	"fmt"
	"maps"
	"math"
	"strings"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// MaxFoods is how many foods one request asks about.
const MaxFoods = 40

// EstimateFoods asks what foods have per 100 g, and what a piece of them weighs (#37). It gets their names, the units
// they are measured in and the language, and nothing else: no recipe, and nobody who eats it.
type EstimateFoods struct {
	Household string // for the usage only
	Locale    string // the language the names are most likely in
	Foods     []Food
}

type Food struct {
	Name string
	// Units are those the recipes need a weight for: ml, pc, clove, slice, bunch.
	Units []string
}

type modelFood struct {
	Food          float64  `json:"food"`
	Kcal          float64  `json:"kcal"`
	Protein       float64  `json:"protein"`
	Carbs         float64  `json:"carbs"`
	Fat           float64  `json:"fat"`
	Saturated     float64  `json:"saturated_fat"`
	Fibre         float64  `json:"fibre"`
	Alcohol       float64  `json:"alcohol"`
	EdiblePercent float64  `json:"edible_percent"`
	Ml            *float64 `json:"ml_grams"`
	Piece         *float64 `json:"piece_grams"`
	Clove         *float64 `json:"clove_grams"`
	Slice         *float64 `json:"slice_grams"`
	Bunch         *float64 `json:"bunch_grams"`
}

// nutritionTask takes fewer foods than were asked for too: what is there is paid for. The numbers have no upper limits here: one that is
// wrong would throw away all of the answer, and estimate drops only its food. A food's own number does: with one that
// nobody gave, such as 0, all of them may be shifted, and good values can't be changed later.
func nutritionTask(foods int) ai.Task {
	amount := ai.Amount()
	return ai.Task{
		Name: "nutrition-estimate", Effort: ai.Low, System: nutritionSystem,
		MaxTokens: 16_000, // about 300 a food were measured, so 12,000 for 40
		Schema: ai.Object(ai.Prop("foods", ai.Array(ai.Object(
			ai.Prop("food", ai.Integer(1, float64(foods))),
			ai.Prop("kcal", amount), ai.Prop("protein", amount), ai.Prop("carbs", amount), ai.Prop("fat", amount),
			ai.Prop("saturated_fat", amount), ai.Prop("fibre", amount), ai.Prop("alcohol", amount),
			ai.Prop("edible_percent", amount),
			ai.Prop("ml_grams", ai.Amount().OrNull()), ai.Prop("piece_grams", ai.Amount().OrNull()),
			ai.Prop("clove_grams", ai.Amount().OrNull()), ai.Prop("slice_grams", ai.Amount().OrNull()),
			ai.Prop("bunch_grams", ai.Amount().OrNull()),
		), 1, foods))),
	}
}

func (in EstimateFoods) prompt() (ai.Call, error) {
	if len(in.Foods) < 1 || len(in.Foods) > MaxFoods {
		return ai.Call{}, ai.Bad("1 to %d foods can be estimated at once", MaxFoods)
	}
	var b strings.Builder
	fmt.Fprintf(&b, "Language of the names, most likely: %s\nFoods:", in.Locale) // the gateway refuses what isn't a language
	for i, food := range in.Foods {
		fmt.Fprintf(&b, "\n%d. %s", i+1, tidy(food.Name))
		if len(food.Units) > 0 {
			fmt.Fprintf(&b, " [%s]", strings.Join(food.Units, ", "))
		}
	}
	return ai.Call{Locale: in.Locale, Household: in.Household, Input: ai.Text(b.String())}, nil
}

// Run gives the estimates by the place of their food. One without values is for an answer that can't be true. A food that
// the answer skipped, or numbered twice, isn't there: nobody knows anything about it.
func (in EstimateFoods) Run(ctx context.Context, g *ai.Gateway) (map[int]nutrition.Estimate, error) {
	call, err := in.prompt()
	if err != nil {
		return nil, err
	}
	result, err := ai.Run[struct {
		Foods []modelFood `json:"foods"`
	}](ctx, g, nutritionTask(len(in.Foods)), call)
	if err != nil {
		return nil, err
	}
	found, times := map[int]nutrition.Estimate{}, map[int]int{}
	for _, food := range result.Data.Foods {
		// By its number: a model that skips a food would otherwise give the next one's values to it.
		i := int(food.Food) - 1
		found[i] = food.estimate()
		times[i]++
	}
	maps.DeleteFunc(found, func(i int, _ nutrition.Estimate) bool { return times[i] > 1 })
	return found, nil
}

func (f modelFood) estimate() nutrition.Estimate {
	v := nutrition.Values{
		Kcal: roundTo(f.Kcal, 1), Protein: roundTo(f.Protein, 1), Carbs: roundTo(f.Carbs, 1), Fat: roundTo(f.Fat, 1), Saturated: roundTo(f.Saturated, 1),
	}
	if !nutrition.Possible(v, f.Fibre, f.Alcohol) || !(f.EdiblePercent >= 10 && f.EdiblePercent <= 100) {
		return nutrition.Estimate{}
	}
	return nutrition.Estimate{
		Per100: &v, Edible: math.Round(f.EdiblePercent),
		Weights: nutrition.Weights{Ml: f.Ml, Piece: f.Piece, Clove: f.Clove, Slice: f.Slice, Bunch: f.Bunch}.Possible(),
	}
}
