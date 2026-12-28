package tasks

import (
	"encoding/json"
	"errors"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

func ptr[T any](v T) *T { return &v }

var (
	mihai   = allergy.Eater{ID: "u-mihai", Name: "Mihai", Allergies: []string{"celery"}}
	kitchen = Kitchen{Locale: "ro", Household: "hh-1", Eaters: []allergy.Eater{mihai}, Today: "2026-10-28"}
	// Nothing in "bază pentru supă" says celery; only the stored tag does.
	soup = Source{Title: "Supă", VariantName: "Original", Content: Content{
		Servings: 4, TotalMinutes: 30, Steps: []string{"Fierbe totul."},
		Ingredients: []Ingredient{
			{Name: "Bază pentru supă", Quantity: ptr(20.0), Unit: ptr("g"), Allergens: []allergy.Allergen{allergy.Celery}},
			{Name: "morcovi", Quantity: ptr(200.0), Unit: ptr("g"), Allergens: []allergy.Allergen{}},
		},
	}}
	// The model's next version leaves the tag out.
	untagged = `"servings":4,"total_minutes":30,"steps":["Fierbe totul."],"ingredients":[
		{"name":"bază pentru supă","quantity":20,"unit":"g","pantry_ref":null,"allergens":[]},
		{"name":"morcovi","quantity":100,"unit":"g","pantry_ref":null,"allergens":[]}]}`
)

// #83: an unchanged ingredient lost its stored allergen, and nobody was warned.
func TestEditsAndVariantsKeepStoredAllergens(t *testing.T) {
	check := func(name string, content Content, result allergy.Result, request aitest.Request) {
		t.Helper()
		if got := content.Ingredients[0].Allergens; !slices.Equal(got, []allergy.Allergen{allergy.Celery}) {
			t.Errorf("%s: the soup base has %v, want celery", name, got)
		}
		if got := content.Ingredients[1].Allergens; len(got) != 0 {
			t.Errorf("%s: the carrots have %v, want none", name, got)
		}
		if len(result.Conflicts) != 1 || result.Conflicts[0].PersonID != "u-mihai" {
			t.Errorf("%s: conflicts %v, want one for Mihai", name, result.Conflicts)
		}
		if !strings.Contains(string(request.Raw), `\"allergens\":[\"celery\"]`) {
			t.Errorf("%s: the prompt doesn't say what the soup base contains", name)
		}
	}
	f := aitest.New(aitest.Chat(`{"change_note":"Mai puțini morcovi.",`+untagged), aitest.Chat(`{"variant_name":"Ușoară","change_note":"Mai puțini morcovi.",`+untagged))
	g := f.Gateway(aitest.Spark)
	edited, err := Edit{Kitchen: kitchen, Recipe: soup, Change: "mai puțini morcovi"}.Run(t.Context(), g)
	if err != nil {
		t.Fatal(err)
	}
	check("edit", edited.Content, edited.Allergy, f.Requests()[0])
	variant, err := Vary{Kitchen: kitchen, Recipe: soup, Request: "mai ușoară"}.Run(t.Context(), g)
	if err != nil {
		t.Fatal(err)
	}
	check("variant", variant.Content, variant.Allergy, f.Requests()[1])
}

// #87: food that was used up stays in the pantry as a row with 0.
func TestUsedUpFoodIsNotOffered(t *testing.T) {
	text, refs := pantryText([]PantryItem{
		{ProductID: "milk", Name: "lapte", Quantity: ptr(0.0), Unit: "l", Level: "have"},
		{ProductID: "eggs", Name: "ouă", Quantity: ptr(6.0), Unit: "pc"},
		{ProductID: "rice", Name: "orez", Level: "low"},
		{ProductID: "salt", Name: "sare", Level: "out"},
	}, "2026-10-28")
	if strings.Contains(text, "lapte") || strings.Contains(text, "sare") || len(refs) != 2 {
		t.Errorf("got %q", text)
	}
	if text, _ := pantryText([]PantryItem{{Name: "lapte", Quantity: ptr(0.0), Unit: "l"}}, "2026-10-28"); text != "Pantry: not used." {
		t.Errorf("only used-up food: got %q", text)
	}
}

// #103: soap may be on a shopping list, but not in the pantry.
func TestAListSaysWhatIsFood(t *testing.T) {
	reply := `{"items":[
		{"name":"lapte","is_food":true,"action":"add","quantity":1,"unit":"l","level":null,"expires_on":"2026-11-03","expiry_estimated":true},
		{"name":"unt de corp","is_food":false,"action":"add","quantity":null,"unit":null,"level":"have","expires_on":"2026-11-03","expiry_estimated":true}]}`
	list := ReadList{Locale: "ro", Text: "lapte, unt de corp", Today: "2026-10-28"}
	for _, shopping := range []bool{true, false} {
		list.Shopping = shopping
		items, err := list.Run(t.Context(), aitest.New(aitest.Chat(reply)).Gateway(aitest.Spark))
		if err != nil {
			t.Fatal(err)
		}
		if !items[0].IsFood || items[0].ExpiresOn == nil {
			t.Errorf("milk: got %+v", items[0])
		}
		if !shopping {
			if len(items) != 1 {
				t.Errorf("pantry: got %+v, want only the milk", items)
			}
			continue
		}
		if len(items) != 2 || items[1].IsFood || items[1].ExpiresOn != nil || items[1].ExpiryEstimated {
			t.Errorf("shopping list: got %+v", items)
		}
	}
}

func TestSomeoneMustEat(t *testing.T) {
	nobody := kitchen
	nobody.Eaters = nil
	f := aitest.New()
	g := f.Gateway(aitest.Spark)
	_, first := Generate{Kitchen: nobody, Request: "supă", Servings: 2}.Run(t.Context(), g)
	_, second := Edit{Kitchen: nobody, Recipe: soup, Change: "sare"}.Run(t.Context(), g)
	_, third := Vary{Kitchen: nobody, Recipe: soup, Request: "sare"}.Run(t.Context(), g)
	for _, err := range []error{first, second, third} {
		var failed *ai.Error
		if !errors.As(err, &failed) || failed.Code != ai.BadRequest {
			t.Errorf("got %v, want bad_request", err)
		}
	}
	if len(f.Requests()) > 0 {
		t.Error("a request was sent")
	}
}

// TestSchemas: every provider accepts every task's schema.
func TestSchemas(t *testing.T) {
	for _, task := range allTasks {
		if problems := task.Schema.Problems(); len(problems) > 0 {
			t.Errorf("%s: %v", task.Name, problems)
		}
		// Anthropic refuses limits, keywords next to anyOf and more than 16
		// unions, so look at what is really sent there.
		f := aitest.New(aitest.Status(400, `{}`))
		_, _ = ai.Run[any](t.Context(), f.Gateway(ai.Target{Provider: ai.Anthropic, Model: "claude-haiku-5-5", Key: "test-key"}), task,
			ai.Call{Locale: "en", Input: ai.Text("x")})
		config, _ := f.Requests()[0].Body["output_config"].(map[string]any)
		format, _ := config["format"].(map[string]any)
		schema, ok := format["schema"].(map[string]any)
		if !ok {
			t.Fatalf("%s: no schema in %.200s", task.Name, f.Requests()[0].Raw)
		}
		unions := 0
		var walk func(s map[string]any)
		walk = func(s map[string]any) {
			for _, limit := range []string{"minimum", "maximum", "maxItems"} {
				if _, ok := s[limit]; ok {
					t.Errorf("%s: %s is left", task.Name, limit)
				}
			}
			if n, ok := s["minItems"].(float64); ok && n > 1 {
				t.Errorf("%s: minItems %v is left", task.Name, n)
			}
			if options, ok := s["anyOf"].([]any); ok {
				unions++
				for _, beside := range []string{"type", "enum", "properties"} {
					if _, ok := s[beside]; ok {
						t.Errorf("%s: %s next to anyOf", task.Name, beside)
					}
				}
				for _, o := range options {
					walk(o.(map[string]any))
				}
			} else if _, ok := s["type"].([]any); ok {
				unions++
			}
			if properties, ok := s["properties"].(map[string]any); ok {
				for _, p := range properties {
					walk(p.(map[string]any))
				}
			}
			if items, ok := s["items"].(map[string]any); ok {
				walk(items)
			}
		}
		walk(schema)
		if unions > 16 {
			t.Errorf("%s: %d unions, Anthropic takes 16", task.Name, unions)
		}
	}
}

// The model has nowhere to put a card number, a loyalty id or a name.
func TestReceiptSchemaHasNoPersonalFields(t *testing.T) {
	personal := regexp.MustCompile(`(?i)card|loyalty|customer|cashier|client|iban|phone|email`)
	schema := compact(receiptTask.Schema)
	for _, name := range fieldOrder(t, schema) {
		if personal.MatchString(name) && name != "loyalty_card_needed" {
			t.Errorf("a field %s", name)
		}
		if name == "total_uncertain" {
			t.Error("the model is asked for total_uncertain, which is worked out here")
		}
	}
	if !strings.Contains(schema, `"loyalty_card_needed":{"type":"boolean"}`) {
		t.Error("loyalty_card_needed isn't a yes or no")
	}
	if receiptTask.MaxTokens < 32_000 {
		t.Error("no room for a long receipt")
	}
}

// An expression that takes too long counts as personal data.
func TestASlowPatternFailsClosed(t *testing.T) {
	slow := look(`^(\w+\s?)*$`)
	slow.MatchTimeout = 10 * time.Millisecond
	text := strings.Repeat("a", 60) + "!"
	if _, err := slow.MatchString(text); err == nil {
		t.Fatal("the pattern isn't slow, so this shows nothing")
	}
	if !slow.in(text) {
		t.Error("in: a text nobody could check counts as clean")
	}
	if got := slow.cut(text); got != "" {
		t.Errorf("cut: got %q, want nothing", got)
	}
}

// The app's own names of the fields.
func TestStoredContentFields(t *testing.T) {
	raw, err := json.Marshal(soup.Content)
	if err != nil {
		t.Fatal(err)
	}
	want := `{"servings":4,"total_minutes":30,"ingredients":[` +
		`{"name":"Bază pentru supă","quantity":20,"unit":"g","allergens":["celery"],"product_id":null},` +
		`{"name":"morcovi","quantity":200,"unit":"g","allergens":[],"product_id":null}],"steps":["Fierbe totul."]}`
	if string(raw) != want {
		t.Errorf("got  %s\nwant %s", raw, want)
	}
}
