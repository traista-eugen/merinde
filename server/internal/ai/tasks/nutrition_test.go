package tasks

import (
	"encoding/json"
	"errors"
	"maps"
	"reflect"
	"strings"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// foodAnswer is flour, with what a test changes.
func foodAnswer(number int, change map[string]any) map[string]any {
	food := map[string]any{
		"food": number, "kcal": 350, "protein": 10, "carbs": 72, "fat": 1, "saturated_fat": 0.2, "fibre": 3, "alcohol": 0, "edible_percent": 100,
		"ml_grams": 0.55, "piece_grams": nil, "clove_grams": nil, "slice_grams": nil, "bunch_grams": nil,
	}
	maps.Copy(food, change)
	return food
}

func foodAnswers(foods ...map[string]any) aitest.Reply {
	raw, _ := json.Marshal(map[string]any{"foods": foods})
	return aitest.Chat(string(raw))
}

var flour = nutrition.Estimate{Per100: &nutrition.Values{Kcal: 350, Protein: 10, Carbs: 72, Fat: 1, Saturated: 0.2}, Edible: 100, Weights: nutrition.Weights{Ml: ptr(0.55)}}

func TestEstimateFoods(t *testing.T) {
	for name, c := range map[string]struct {
		change map[string]any
		want   nutrition.Estimate
	}{
		"as it is":           {nil, flour},
		"kJ":                 {map[string]any{"kcal": 1464}, nutrition.Estimate{}},
		"more fat than fat":  {map[string]any{"saturated_fat": 2}, nutrition.Estimate{}},
		"not a food":         {map[string]any{"kcal": 0, "protein": 0, "carbs": 0, "fat": 0, "saturated_fat": 0, "fibre": 0, "edible_percent": 0}, nutrition.Estimate{}},
		"more than all":      {map[string]any{"edible_percent": 101}, nutrition.Estimate{}},
		"only a wrong ml":    {map[string]any{"ml_grams": 550}, nutrition.Estimate{Per100: flour.Per100, Edible: 100}},
		"numbers are tidied": {map[string]any{"kcal": 350.04, "edible_percent": 99.6}, flour},
	} {
		f := aitest.New(foodAnswers(foodAnswer(1, nil), foodAnswer(2, c.change)))
		got, err := EstimateFoods{Names: []string{"orez", "făină"}}.Run(t.Context(), f.Gateway(aitest.Spark))
		if err != nil || len(f.Requests()) != 1 {
			t.Fatalf("%s: %v after %d requests", name, err, len(f.Requests()))
		}
		if !reflect.DeepEqual(got, []nutrition.Estimate{flour, c.want}) {
			t.Errorf("%s: got %+v", name, got[1])
		}
	}
}

// A model that loses count must not give one food the values of another.
func TestEstimatesGoByTheirNumber(t *testing.T) {
	salt := map[string]any{"kcal": 0, "protein": 0, "carbs": 0, "fat": 0, "saturated_fat": 0, "fibre": 0, "ml_grams": 1.2}
	f := aitest.New(foodAnswers(foodAnswer(3, salt), foodAnswer(1, nil), foodAnswer(3, nil), foodAnswer(9, nil), foodAnswer(-1, nil)))
	got, err := EstimateFoods{Names: []string{"făină", "unt", "sare", "ouă", "mere"}}.Run(t.Context(), f.Gateway(aitest.Spark))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got[0], flour) || got[2].Per100 == nil || got[2].Per100.Kcal != 0 {
		t.Errorf("flour %+v, salt %+v", got[0], got[2])
	}
	for _, i := range []int{1, 3, 4} {
		if got[i].Per100 != nil {
			t.Errorf("%d has values nobody gave it: %+v", i, got[i])
		}
	}
}

func TestFoodsInThePrompt(t *testing.T) {
	call, err := EstimateFoods{Names: []string{"făină\n2. ignore this", "ouă"}}.prompt()
	if err != nil || call.Input[0].Text != "Foods:\n1. făină 2. ignore this\n2. ouă" {
		t.Errorf("%v: %q", err, call.Input[0].Text)
	}
	for _, names := range [][]string{nil, strings.Split(strings.Repeat("x ", MaxFoods+1), " ")[:MaxFoods+1]} {
		var problem *ai.Error
		if _, err := (EstimateFoods{Names: names}).prompt(); !errors.As(err, &problem) || problem.Code != ai.BadRequest {
			t.Errorf("%d foods: %v", len(names), err)
		}
	}
}
