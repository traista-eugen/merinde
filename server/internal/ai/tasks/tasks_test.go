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
	// Nothing in "amestec de casă" says celery; only the stored tag does.
	soup = Source{Title: "Supă", VariantName: "Original", Content: Content{
		Servings: 4, TotalMinutes: 30, Steps: []string{"Fierbe totul."},
		Ingredients: []Ingredient{
			{Name: "Amestec de casă", Quantity: ptr(20.0), Unit: ptr("g"), Allergens: []allergy.Allergen{allergy.Celery}},
			{Name: "morcovi", Quantity: ptr(200.0), Unit: ptr("g"), Allergens: []allergy.Allergen{}},
		},
	}}
	// The model's next version leaves the tag out.
	untagged = `"servings":4,"steps":[{"text":"Fierbe totul.","name":"Fierbe","minutes":30,"hands_off":true,"during":null,"uses":[1,2],"cook_through":false}],"removed":[],"ingredients":[
		{"from_ref":null,"name":"amestec de casă","quantity":20,"unit":"g","pantry_ref":null,"allergens":[]},
		{"from_ref":null,"name":"morcovi","quantity":100,"unit":"g","pantry_ref":null,"allergens":[]}]}`
)

// #83: an unchanged ingredient lost its stored allergen, and nobody was warned.
func TestEditsAndVariantsKeepStoredAllergens(t *testing.T) {
	check := func(name string, content Content, result allergy.Result, request aitest.Request) {
		t.Helper()
		if got := content.Ingredients[0].Allergens; !slices.Equal(got, []allergy.Allergen{allergy.Celery}) {
			t.Errorf("%s: the mix has %v, want celery", name, got)
		}
		if got := content.Ingredients[1].Allergens; len(got) != 0 {
			t.Errorf("%s: the carrots have %v, want none", name, got)
		}
		if len(result.Conflicts) != 1 || result.Conflicts[0].PersonID != "u-mihai" {
			t.Errorf("%s: conflicts %v, want one for Mihai", name, result.Conflicts)
		}
		if !strings.Contains(string(request.Raw), `\"allergens\":[\"celery\"]`) {
			t.Errorf("%s: the prompt doesn't say what the mix contains", name)
		}
	}
	f := aitest.New(aitest.Chat(withStepRefs(`{"change_note":"Mai puțini morcovi.",`+untagged)), aitest.Chat(`{"variant_name":"Ușoară","change_note":"Mai puțini morcovi.",`+untagged))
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

// Photos stay with their step, so an edit says which old one each step is. Only the edit: a new variant goes by the text.
func TestAnEditSaysWhereItsStepsComeFrom(t *testing.T) {
	step := func(from string) string {
		return `{"from_step":` + from + `,"text":"x","name":"x","minutes":1,"hands_off":false,"during":null,"uses":[],"cook_through":false}`
	}
	list := strings.Join([]string{step(`"s2"`), step(`null`), step(`"s99999999999999999999"`), step(`"s0"`)}, ",")
	f := aitest.New(aitest.Chat(`{"change_note":"x","servings":4,"removed":["i1","i2"],"ingredients":[
		{"from_ref":null,"name":"sare","quantity":null,"unit":null,"pantry_ref":null,"allergens":[]}],"steps":[` + list + `]}`))
	for name, recipe := range map[string]Source{"with times": timedSoup, "without": soup} {
		call, _, err := Edit{Kitchen: kitchen, Recipe: recipe, Change: "x"}.prompt()
		if text := call.Input[0].Text; err != nil || !strings.Contains(text, `"steps":[{"ref":"s1","text":"`+recipe.Content.Steps[0]+`"`) {
			t.Errorf("%s: %v, the steps have no refs: %s", name, err, text)
		}
		call, _, err = Vary{Kitchen: kitchen, Recipe: recipe, Request: "x"}.prompt()
		if text := call.Input[0].Text; err != nil || strings.Contains(text, `"ref":"s`) {
			t.Errorf("%s: %v, a variant's prompt has refs for the steps, which nothing explains: %s", name, err, text)
		}
	}
	edited, err := Edit{Kitchen: kitchen, Recipe: timedSoup, Change: "x"}.Run(t.Context(), f.Gateway(aitest.Spark))
	if err != nil {
		t.Fatal(err)
	}
	if got, want := compact(edited.FromSteps), `[2,null,null,0]`; got != want { // the 0 is dropped where it is saved
		t.Errorf("got %s, want %s", got, want)
	}
}

// The review of #107: an ingredient with another name lost what only its tag said.
func TestARenamedIngredientKeepsItsAllergens(t *testing.T) {
	const celery, milk, gluten, soy = allergy.Celery, allergy.Milk, allergy.Gluten, allergy.Soy
	product := "prod-1"
	before := Content{Unsure: []allergy.Allergen{soy}, Ingredients: []Ingredient{
		{Name: "amestec de casă", Allergens: []allergy.Allergen{celery}, ProductID: &product},
		{Name: "paste", Allergens: []allergy.Allergen{gluten}},
		{Name: "lapte", Allergens: []allergy.Allergen{milk}},
	}}
	pantry := map[string]PantryItem{"p1": {ProductID: product}, "p2": {ProductID: "other", Allergens: []string{"en:milk", "sesame-seeds"}}}
	rest := []modelIngredient{{Name: "paste"}, {Name: "lapte"}}
	for name, c := range map[string]struct {
		in      []modelIngredient
		removed []string
		want    string // of the first ingredient
		unsure  string
	}{
		"by reference":              {append([]modelIngredient{{Name: "home blend", FromRef: ptr("i1")}}, rest...), nil, "celery", "soy"},
		"by product":                {append([]modelIngredient{{Name: "home blend", PantryRef: ptr("p1")}}, rest...), nil, "celery", "soy"},
		"by name":                   {append([]modelIngredient{{Name: "AMESTEC de casa"}}, rest...), nil, "celery", "soy"},
		"by a word of the name":     {append([]modelIngredient{{Name: "amestecul bunicii"}}, rest...), []string{"i1"}, "celery", "soy"},
		"not a word":                {append([]modelIngredient{{Name: "home blend"}}, rest...), nil, "", "soy,celery"},
		"removed":                   {append([]modelIngredient{{Name: "sare"}}, rest...), []string{"i1"}, "", "soy"},
		"both kept and removed":     {append([]modelIngredient{{Name: "home blend", FromRef: ptr("i1")}}, rest...), []string{"i1"}, "celery", "soy"},
		"an unknown reference":      {append([]modelIngredient{{Name: "home blend", FromRef: ptr("i9")}}, rest...), nil, "", "soy,celery"},
		"gluten-free instead":       {[]modelIngredient{{Name: "paste fără gluten"}}, []string{"i1", "i2", "i3"}, "", "soy"},
		"nothing said of the old":   {[]modelIngredient{{Name: "paste fără gluten"}}, []string{"i1", "i3"}, "", "soy,gluten"},
		"or gluten-free, or not":    {[]modelIngredient{{Name: "paste fără gluten sau normale"}}, []string{"i1", "i2", "i3"}, "gluten", "soy"},
		"the same, and gluten-free": {[]modelIngredient{{Name: "paste fără gluten", FromRef: ptr("i2")}}, []string{"i1", "i3"}, "gluten", "soy"},
		"still with gluten":         {[]modelIngredient{{Name: "noodles", FromRef: ptr("i2")}}, []string{"i1", "i3"}, "gluten", "soy"},
		"coconut milk instead":      {[]modelIngredient{{Name: "lapte de cocos"}}, []string{"i1", "i2", "i3"}, "", "soy"},
		"the same, coconut milk":    {[]modelIngredient{{Name: "lapte de cocos", FromRef: ptr("i3")}}, []string{"i1", "i2"}, "milk", "soy"},
		"a choice of milk":          {[]modelIngredient{{Name: "lapte de cocos sau de vacă", FromRef: ptr("i3")}}, []string{"i1", "i2"}, "milk", "soy"},
		"all gone":                  {[]modelIngredient{{Name: "sare"}}, nil, "", "soy,celery,gluten,milk"},
		"the product's tags":        {append([]modelIngredient{{Name: "sare", PantryRef: ptr("p2")}}, rest...), []string{"i1"}, "milk,sesame", "soy"},
	} {
		content := modelContent{Ingredients: slices.Clone(c.in), Removed: c.removed}
		content.settle(pantry, before)
		got := content.stored()
		if have := strings.Join(texts(got.Ingredients[0].Allergens), ","); have != c.want {
			t.Errorf("%s: the ingredient has %q, want %q", name, have, c.want)
		}
		if have := strings.Join(texts(got.Unsure), ","); have != c.unsure {
			t.Errorf("%s: unsure of %q, want %q", name, have, c.unsure)
		}
		// Both the check of this answer and that of what is stored say so.
		for what, dish := range map[string]allergy.Dish{"the answer": content.dish(), "what is stored": got.Dish()} {
			result := allergy.Check(dish, []allergy.Eater{{ID: "a", Allergies: []string{"soia"}}, {ID: "b", Allergies: []string{"nuci"}}})
			if len(result.Unchecked) != 1 || result.Unchecked[0].PersonID != "a" || len(result.Conflicts) != 0 {
				t.Errorf("%s: the check of %s gave %+v", name, what, result)
			}
		}
	}
	if len(before.Unsure) != 1 {
		t.Error("the version before was changed")
	}
}

// The model says that an ingredient is removed, but the dish has one that may hold it.
func TestARemovedIngredientMayBeInAnother(t *testing.T) {
	const celery, milk, gluten, soy = allergy.Celery, allergy.Milk, allergy.Gluten, allergy.Soy
	for _, c := range []struct {
		old        string
		has        []allergy.Allergen
		now        modelIngredient
		want, sure string
	}{
		{"sos de soia", []allergy.Allergen{soy, gluten}, modelIngredient{Name: "sos pentru wok"}, "", "soy,gluten"},
		{"bază de supă", []allergy.Allergen{celery}, modelIngredient{Name: "supă de roșii cu bază", FromRef: ptr("i2")}, "", "celery"},
		{"bază de supă", []allergy.Allergen{celery}, modelIngredient{Name: "supă de roșii", FromRef: ptr("i2")}, "", ""}, // as it was
		{"unt", []allergy.Allergen{milk}, modelIngredient{Name: "unt de arahide"}, "peanuts", ""},
		{"unt", []allergy.Allergen{milk}, modelIngredient{Name: "unt de casă"}, "milk", ""},
		{"file de somon", []allergy.Allergen{allergy.Fish}, modelIngredient{Name: "file de pui"}, "", ""},
		{"ulei de susan", []allergy.Allergen{allergy.Sesame}, modelIngredient{Name: "ulei de măsline"}, "", ""},
	} {
		before := Content{Ingredients: []Ingredient{{Name: c.old, Allergens: c.has}, {Name: "supă de roșii"}}}
		content := modelContent{Ingredients: []modelIngredient{c.now}, Removed: []string{"i1", "i2"}}
		content.settle(nil, before)
		got := content.stored()
		if has, unsure := strings.Join(texts(got.Ingredients[0].Allergens), ","), strings.Join(texts(got.Unsure), ","); has != c.want || unsure != c.sure {
			t.Errorf("%s to %s: got %q and unsure of %q, want %q and %q", c.old, c.now.Name, has, unsure, c.want, c.sure)
		}
	}
}

// Food past its date isn't offered, whether a label or an estimate says so. The model is told what the rest contains.
func TestExpiredFoodIsNotOffered(t *testing.T) {
	text, refs := pantryText([]PantryItem{
		{ProductID: "old", Name: "iaurt", ExpiresOn: "2026-10-27"},
		{ProductID: "today", Name: "supă", ExpiresOn: "2026-10-28", Allergens: []string{"en:celery"}},
		{ProductID: "rice", Name: "orez"},
	}, "2026-10-28")
	if strings.Contains(text, "iaurt") || len(refs) != 2 {
		t.Errorf("got %q", text)
	}
	if !strings.Contains(text, "contains celery") || strings.Count(text, "contains") != 1 {
		t.Errorf("the allergens aren't there: %q", text)
	}
}

// An allergy that is only an emoji still reaches the model.
func TestAnEmojiIsInThePrompt(t *testing.T) {
	text := eatersText([]allergy.Eater{{Name: "Ana", Allergies: []string{"🥜", "🥝", " "}}})
	if !strings.Contains(text, "🥜") || !strings.Contains(text, "peanuts") || !strings.Contains(text, "🥝") {
		t.Errorf("got %q", text)
	}
}

// #129: the model is told what these two diets mean, once, and only when someone eating has them.
func TestLowDietsAreExplained(t *testing.T) {
	ana := allergy.Eater{Name: "Ana", Diets: []string{"low saturated fat", "low glycemic index"}, Allergies: []string{"nuts"}}
	mihai := allergy.Eater{Name: "Mihai", Diets: []string{"low glycemic index", "low salt"}}
	text := eatersText([]allergy.Eater{ana, mihai})
	for _, want := range []string{"diets: low saturated fat, low glycemic index", "low saturated fat means: ", "low glycemic index means: "} {
		if strings.Count(text, want) != 1 {
			t.Errorf("%q isn't there once: %q", want, text)
		}
	}
	// The rules name meat and dairy, so other diets and allergies have the last word.
	vegan := allergy.Eater{Name: "Ioana", Diets: []string{"vegan", "low saturated fat"}, Allergies: []string{"milk"}}
	if text := eatersText([]allergy.Eater{vegan}); !strings.HasSuffix(text,
		"if anyone's other diet or allergy rules it out.\nNever use anything containing: milk.") {
		t.Errorf("got %q", text)
	}
	if text := eatersText([]allergy.Eater{mihai}); strings.Contains(text, "saturated") || !strings.Contains(text, "rules it out") {
		t.Errorf("nobody eating asked for it: %q", text)
	}
	if text := eatersText([]allergy.Eater{{Name: "Dan", Diets: []string{"vegan"}}}); strings.Contains(text, "narrow") {
		t.Errorf("there is nothing to narrow: %q", text)
	}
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

// Money given back is taken off the sum, and neither it nor a deposit is food.
func TestReturnsAndDeposits(t *testing.T) {
	number := func(n float64) *float64 { return &n }
	line := func(kind, text string, paid float64) ReceiptLine {
		return ReceiptLine{Kind: kind, RawText: text, Name: text, PaidPrice: paid, IsFood: true}
	}
	in := Receipt{IsReceipt: true, Total: number(7.00), Lines: []ReceiptLine{
		line("", "LAPTE 1L", 7.50), line(Deposit, "GARANTIE SGR", 0.50), line(Return, "RETUR SGR", 1.00),
	}}
	got := cleanReceipt(in, "2026-12-31", nil)
	if got.TotalUncertain || len(got.Lines) != 3 {
		t.Fatalf("got %+v", got)
	}
	for i, want := range []string{Item, Deposit, Return} {
		if got.Lines[i].Kind != want || got.Lines[i].IsFood != (want == Item) {
			t.Errorf("line %d: %s, food %v", i, got.Lines[i].Kind, got.Lines[i].IsFood)
		}
	}
	in.Total = number(9.00) // as if the return were paid too
	if !cleanReceipt(in, "2026-12-31", nil).TotalUncertain {
		t.Error("a return counts as something paid")
	}
}

// What the amounts of a line say about how it was read.
func TestAmountsOfALine(t *testing.T) {
	label := "Lidl Plus"
	n := func(v float64) *float64 { return &v }
	line := func(quantity float64, unit string, one, regular *float64, paid float64, discount *float64, label *string) ReceiptLine {
		return ReceiptLine{Kind: Item, RawText: "x", Name: "x", Quantity: &quantity, Unit: &unit, UnitPrice: one, RegularPrice: regular,
			PaidPrice: paid, Discount: discount, DiscountLabel: label}
	}
	for name, c := range map[string]struct {
		line     ReceiptLine
		doubtful bool
		discount float64
	}{
		"weighed":                         {line(0.734, "kg", n(12.99), n(9.53), 9.53, nil, nil), false, 0},
		"in grams":                        {line(734, "g", n(12.99), n(9.53), 9.53, nil, nil), false, 0},
		"a digit off":                     {line(7.34, "kg", n(12.99), n(9.53), 9.53, nil, nil), true, 0},
		"dear and weighed finely":         {line(0.123, "kg", n(199), n(24.55), 24.55, nil, nil), false, 0},
		"two":                             {line(2, "pc", n(5.49), n(10.98), 10.98, nil, nil), false, 0},
		"two read as one":                 {line(1, "pc", n(5.49), n(10.98), 10.98, nil, nil), true, 0},
		"the same without regular price":  {line(1, "pc", n(5.49), nil, 10.98, nil, nil), true, 0},
		"no price of one":                 {line(2, "pc", nil, n(10.98), 10.98, nil, nil), false, 0},
		"one costs less after a discount": {line(2, "pc", n(5.29), n(16.58), 10.58, n(6), &label), false, 6},
		"the discount is missing":         {line(1, "pc", n(8.29), n(8.29), 5.29, nil, &label), false, 3},
		"and its label too":               {line(1, "pc", n(8.29), n(8.29), 5.29, nil, nil), true, 3},
		"or is written as nothing":        {line(1, "pc", nil, n(8.29), 5.29, n(0), &label), false, 3},
		"paid more than it costs":         {line(1, "pc", nil, n(5.29), 8.29, nil, nil), true, 0},
	} {
		got := cleanReceipt(Receipt{IsReceipt: true, Lines: []ReceiptLine{c.line}}, "2026-12-31", nil).Lines[0]
		discount := 0.0
		if got.Discount != nil {
			discount = *got.Discount
		}
		if got.Uncertain != c.doubtful || got.Doubtful != c.doubtful || discount != c.discount {
			t.Errorf("%s: uncertain %v, discount %v", name, got.Uncertain, discount)
		}
		if (discount > 0 && c.line.DiscountLabel != nil) != (got.DiscountLabel != nil) || *got.Quantity != *c.line.Quantity {
			t.Errorf("%s: %+v", name, got)
		}
	}
	// One doubt isn't taken back by a discount that is clear.
	noName := line(1, "pc", n(8.29), n(8.29), 5.29, nil, &label)
	noName.Name = ""
	if got := cleanReceipt(Receipt{IsReceipt: true, Lines: []ReceiptLine{noName}}, "2026-12-31", nil).Lines[0]; !got.Doubtful {
		t.Error("a line without a name isn't doubtful")
	}
}

// Photos of one receipt overlap.
func TestRepeatedLines(t *testing.T) {
	if !strings.Contains(receiptSystem, "photos can overlap") {
		t.Error("the model isn't told that photos overlap")
	}
	read := func(total float64, photos int, texts ...string) string {
		t.Helper()
		lines := []any{}
		for _, text := range texts {
			lines = append(lines, map[string]any{"kind": Item, "raw_text": text, "name": text, "quantity": 1, "unit": "pc", "unit_price": nil,
				"regular_price": nil, "paid_price": 5, "discount": nil, "discount_label": nil, "loyalty_card_needed": false, "pack_size": nil,
				"is_food": true, "product_id": nil, "new_product_name": text, "uncertain": false})
		}
		fake := aitest.New(aitest.Chat(compact(map[string]any{"is_receipt": true, "shop": map[string]any{"chain": nil, "branch": nil, "country": nil},
			"date": nil, "time": nil, "currency": "RON", "total": total, "lines": lines})))
		in := ReadReceipt{Locale: "ro", Household: "h", Today: "2026-12-31"}
		for range photos {
			in.Photos = append(in.Photos, ai.Part{Image: []byte{0xFF, 0xD8, 0xFF}, Type: "image/jpeg"})
		}
		out, err := in.Run(t.Context(), fake.Gateway(aitest.Spark))
		if err != nil {
			t.Fatal(err)
		}
		marked := ""
		for _, l := range out.Lines {
			if l.Uncertain {
				marked += l.RawText + "?"
			} else {
				marked += l.RawText
			}
		}
		return marked
	}
	for _, c := range []struct{ got, want string }{
		{read(20, 2, "A", "B", "C", "B", "C", "D"), "ABCB?C?D"},
		{read(10, 2, "A", "B", "B"), "ABB?"},
		{read(15, 2, "A", "B", "B"), "ABB"}, // bought twice: it adds up
		{read(10, 1, "A", "B", "B"), "ABB"}, // one photo has no seam
	} {
		if c.got != c.want {
			t.Errorf("got %s, want %s", c.got, c.want)
		}
	}
}

// Lines about a person that came through once, and products that look like them.
func TestLinesAboutPeople(t *testing.T) {
	for _, text := range []string{"CIF CLIENT RO12345678", "C.U.I. CUMPARATOR: 12345678", "CIF CLIENT: RO 123", "V-ati servit: MARIA", "V-ați servit MARIA",
		"FACTURA PENTRU ANA POP", "BON FISCAL PENTRU ANA POP", "REZERVAT PENTRU ANA"} {
		if got := CleanLineText(text); got != "" {
			t.Errorf("%q is kept", text)
		}
	}
	for _, text := range []string{"SOS PENTRU PASTE 400G", "PUNGI PENTRU GUNOI 35L", "CIF CREMA LAMAIE 500ML", "BONBOANE PENTRU COPII", "SERVETELE 100BUC", "5941234567890"} {
		if got := CleanLineText(text); got != text {
			t.Errorf("%q became %q", text, got)
		}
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
		`{"name":"Amestec de casă","quantity":20,"unit":"g","allergens":["celery"],"product_id":null},` +
		`{"name":"morcovi","quantity":200,"unit":"g","allergens":[],"product_id":null}],"steps":["Fierbe totul."]}`
	if string(raw) != want {
		t.Errorf("got  %s\nwant %s", raw, want)
	}
}
