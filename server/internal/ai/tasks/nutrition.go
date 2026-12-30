package tasks

import (
	"context"
	"fmt"
	"math"
	"strings"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// MaxFoods is how many foods one request asks about.
const MaxFoods = 80

// EstimateFoods asks what foods have per 100 g, and what a piece of them weighs (#37). It gets their names and nothing
// else: no recipe, and nobody who eats it.
type EstimateFoods struct {
	Household string // for the usage only
	Names     []string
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

// nutritionTask asks for exactly as many foods as there are names. The numbers have no upper limits here: one that is
// wrong would throw away all of the answer, and estimate drops only its food.
func nutritionTask(foods int) ai.Task {
	amount := ai.Amount()
	return ai.Task{
		Name: "nutrition-estimate", Effort: ai.Low, MaxTokens: 14_000, System: nutritionSystem,
		Schema: ai.Object(ai.Prop("foods", ai.Array(ai.Object(
			ai.Prop("food", ai.Whole()),
			ai.Prop("kcal", amount), ai.Prop("protein", amount), ai.Prop("carbs", amount), ai.Prop("fat", amount),
			ai.Prop("saturated_fat", amount), ai.Prop("fibre", amount), ai.Prop("alcohol", amount),
			ai.Prop("edible_percent", amount),
			ai.Prop("ml_grams", ai.Amount().OrNull()), ai.Prop("piece_grams", ai.Amount().OrNull()),
			ai.Prop("clove_grams", ai.Amount().OrNull()), ai.Prop("slice_grams", ai.Amount().OrNull()),
			ai.Prop("bunch_grams", ai.Amount().OrNull()),
		), foods, foods))),
	}
}

func (in EstimateFoods) prompt() (ai.Call, error) {
	if len(in.Names) < 1 || len(in.Names) > MaxFoods {
		return ai.Call{}, ai.Bad("1 to %d foods can be estimated at once", MaxFoods)
	}
	var b strings.Builder
	b.WriteString("Foods:")
	for i, name := range in.Names {
		fmt.Fprintf(&b, "\n%d. %s", i+1, tidy(name))
	}
	// The answer has only numbers, so any language will do.
	return ai.Call{Locale: "en", Household: in.Household, Input: ai.Text(b.String())}, nil
}

// Run gives an estimate for every name, in their order. One without values is for an answer that can't be true.
func (in EstimateFoods) Run(ctx context.Context, g *ai.Gateway) ([]nutrition.Estimate, error) {
	call, err := in.prompt()
	if err != nil {
		return nil, err
	}
	result, err := ai.Run[struct {
		Foods []modelFood `json:"foods"`
	}](ctx, g, nutritionTask(len(in.Names)), call)
	if err != nil {
		return nil, err
	}
	list := make([]nutrition.Estimate, len(in.Names))
	for _, food := range result.Data.Foods {
		// By its number: a model that skips a food would otherwise give the next one's values to it.
		if i := food.Food - 1; i >= 0 && i < float64(len(list)) && list[int(i)].Per100 == nil {
			list[int(i)] = food.estimate()
		}
	}
	return list, nil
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
