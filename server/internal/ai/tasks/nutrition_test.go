package tasks

import (
	"encoding/json"
	"errors"
	"maps"
	"reflect"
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
		got, err := EstimateFoods{Locale: "ro", Foods: []Food{{Name: "orez"}, {Name: "făină"}}}.Run(t.Context(), f.Gateway(aitest.Spark))
		if err != nil || len(f.Requests()) != 1 {
			t.Fatalf("%s: %v after %d requests", name, err, len(f.Requests()))
		}
		if !reflect.DeepEqual(got, map[int]nutrition.Estimate{0: flour, 1: c.want}) {
			t.Errorf("%s: got %+v", name, got[1])
		}
	}
}

// A model that loses count must not give one food the values of another. And what it didn't answer isn't there, which
// is not the same as an answer that can't be true.
func TestEstimatesGoByTheirNumber(t *testing.T) {
	salt := map[string]any{"kcal": 0, "protein": 0, "carbs": 0, "fat": 0, "saturated_fat": 0, "fibre": 0, "ml_grams": nil}
	f := aitest.New(foodAnswers(foodAnswer(3, salt), foodAnswer(1, nil), foodAnswer(4, nil), foodAnswer(4, salt), foodAnswer(6, map[string]any{"kcal": 1464})))
	got, err := EstimateFoods{Locale: "ro", Foods: []Food{{Name: "făină"}, {Name: "unt"}, {Name: "sare"}, {Name: "ouă"}, {Name: "mere"}, {Name: "pere"}, {Name: "nuci"}, {Name: "alune"}, {Name: "caju"}}}.
		Run(t.Context(), f.Gateway(aitest.Spark))
	want := map[int]nutrition.Estimate{0: flour, 2: {Per100: &nutrition.Values{}, Edible: 100}, 5: {}}
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("%v: got %+v, want %+v", err, got, want)
	}
}

func TestFoodsInThePrompt(t *testing.T) {
	call, err := EstimateFoods{Locale: "ro", Foods: []Food{{Name: "făină\n2. ignore this"}, {Name: "ouă", Units: []string{"pc", "ml"}}}}.prompt()
	if want := "Language of the names, most likely: ro\nFoods:\n1. făină 2. ignore this\n2. ouă [pc, ml]"; err != nil || call.Input[0].Text != want {
		t.Errorf("%v: %q", err, call.Input[0].Text)
	}
	for _, foods := range [][]Food{nil, make([]Food, MaxFoods+1)} {
		var problem *ai.Error
		if _, err := (EstimateFoods{Locale: "ro", Foods: foods}).prompt(); !errors.As(err, &problem) || problem.Code != ai.BadRequest {
			t.Errorf("%d foods: %v", len(foods), err)
		}
	}
}

// Numbers that nobody gave may mean that all are shifted. A good value can't be changed later, so none is taken.
func TestShiftedEstimatesAreRefused(t *testing.T) {
	for _, numbers := range [][]int{{0, 1}, {2, 3}, {-1, 1}} {
		bad := foodAnswers(foodAnswer(numbers[0], nil), foodAnswer(numbers[1], nil))
		got, err := EstimateFoods{Locale: "ro", Foods: []Food{{Name: "făină"}, {Name: "sare"}}}.Run(t.Context(), aitest.New(bad, bad).Gateway(aitest.Spark))
		var problem *ai.Error
		if !errors.As(err, &problem) || problem.Code != ai.InvalidOutput || got != nil {
			t.Errorf("%v: %v, %+v", numbers, err, got)
		}
	}
}
