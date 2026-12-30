package api

import (
	"fmt"
	"maps"
	"net/http"
	"strings"
	"sync"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// foodsOf answers for as many foods as are asked for: like flour, but for what a test changes at a place.
func foodsOf(count int, change map[int]map[string]any) aitest.Reply {
	list := make([]map[string]any, count)
	for i := range list {
		list[i] = map[string]any{
			"food": i + 1, "kcal": 350, "protein": 10, "carbs": 72, "fat": 1, "saturated_fat": 0.2, "fibre": 3, "alcohol": 0, "edible_percent": 100,
			"ml_grams": 0.5, "piece_grams": nil, "clove_grams": nil, "slice_grams": nil, "bunch_grams": nil,
		}
		maps.Copy(list[i], change[i+1])
	}
	return answers(map[string]any{"foods": list})
}

const (
	wholeHouse = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
	dumplings  = "aaaaaaaa-0000-0000-0000-0000000000a7" // version 3 of Ana's soup
	inDough    = `{"name": "%s", "quantity": 200, "unit": "g", "allergens": []}`
)

// cooksWith gives Ana's recipe a version 3 for two people with these ingredients.
func (c *cooks) cooksWith(ingredients ...string) {
	c.exec(`insert into public.recipe_version (id, household_id, recipe_variant_id, version, content) values
		('` + dumplings + `', '` + wholeHouse + `', '` + original + `', 3, '{"servings": 2, "steps": ["Gata."], "ingredients": [` + strings.Join(ingredients, ", ") + `]}')`)
}

// inRomanian is how a question starts, by the phone's language.
const inRomanian = "Language of the names, most likely: ro\nFoods:\n"

func grams(name string) string { return fmt.Sprintf(inDough, name) }

func (c *cooks) nutritionNow() any {
	c.t.Helper()
	return at(c.want("GET", "/v1/recipes", c.ioana, "", 200), "recipes", 0, "variants", 0, "current", "nutrition")
}

const askDumplings = `"version_ids": ["` + dumplings + `"]`

func TestEstimateNutrition(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(3, map[int]map[string]any{
		2: {"kcal": 0, "protein": 0, "carbs": 0, "fat": 0, "saturated_fat": 0, "fibre": 0},
		3: {"kcal": 1464}, // kJ
	}))
	c.cooksWith(grams("Făină"), `{"name": "Sare", "quantity": null, "unit": null, "allergens": []}`, grams("Mirodenii"), grams("FAINA"))
	c.is("before", c.nutritionNow(), `{"per_serving": null, "estimated": true, "incomplete": true, "can_ask": true, "ingredients": [
		{"source": null, "estimated": false, "kcal": null, "left_in_pan": false, "missing": "not_estimated"},
		{"source": null, "estimated": false, "kcal": null, "left_in_pan": false, "missing": "not_estimated"},
		{"source": null, "estimated": false, "kcal": null, "left_in_pan": false, "missing": "not_estimated"},
		{"source": null, "estimated": false, "kcal": null, "left_in_pan": false, "missing": "not_estimated"}]}`)
	// Nothing but the estimates is new after all of this.
	rest := func() string {
		var kept []string
		for line := range strings.Lines(c.everythingBut("ai_request")) {
			if !strings.HasPrefix(line, "food_estimate") {
				kept = append(kept, line)
			}
		}
		return strings.Join(kept, "")
	}
	stored := rest()
	if len(c.fake.Requests()) != 0 {
		t.Fatal("the AI was asked because someone looked")
	}

	body := c.body(askDumplings)
	got := c.want("POST", "/v1/ai/nutrition", c.ana, body, 200)
	c.is("the answer", got, `{"left": 0, "versions": [{"id": "`+dumplings+`", "nutrition": {
		"per_serving": {"kcal": 700, "protein": 20, "carbs": 144, "fat": 2, "saturated_fat": 0.4}, "estimated": true, "incomplete": true, "can_ask": false, "ingredients": [
		{"source": "estimate", "estimated": true, "kcal": 350, "left_in_pan": false, "missing": null},
		{"source": "estimate", "estimated": true, "kcal": 0, "left_in_pan": false, "missing": null},
		{"source": null, "estimated": false, "kcal": null, "left_in_pan": false, "missing": "no_value"},
		{"source": "estimate", "estimated": true, "kcal": 350, "left_in_pan": false, "missing": null}]}}]}`)
	c.is("in the list", c.nutritionNow(), mustJSON(at(got, "versions", 0, "nutrition")))
	c.is("in the history", at(c.want("GET", "/v1/variants/"+original+"/versions", c.ana, "", 200), "versions", 0, "nutrition"), mustJSON(c.nutritionNow()))
	// Each food once, in the words of the recipe, and the most used first.
	if asked := c.asked(); asked != inRomanian+"1. Făină\n2. Sare\n3. Mirodenii" {
		t.Errorf("asked %q", asked)
	}

	// Again with the same id, by another tap, and for a restored version: nothing is paid.
	c.is("again", c.want("POST", "/v1/ai/nutrition", c.ana, body, 200), mustJSON(got))
	c.is("another tap", c.want("POST", "/v1/ai/nutrition", c.ioana, c.body(askDumplings), 200), mustJSON(got))
	if n := len(c.fake.Requests()); n != 1 {
		t.Errorf("%d requests to the AI", n)
	}
	restored := c.want("POST", "/v1/variants/"+original+"/versions", c.ana, `{"restore": "`+dumplings+`", "current": "`+dumplings+`"}`, 200)
	c.is("restored", at(restored, "nutrition"), mustJSON(c.nutritionNow()))
	c.exec(`delete from public.recipe_version where version = 4`)
	if now := rest(); now != stored {
		t.Errorf("something else changed:\n%s\n%s", stored, now)
	}
}

// A product's own values come first, and what it doesn't say is estimated.
func TestNutritionOfAProduct(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(1, map[int]map[string]any{1: {"kcal": 64, "protein": 3.3, "carbs": 4.8, "fat": 3.5, "saturated_fat": 2.2, "fibre": 0}}))
	c.exec(`update public.product set nutrition = '{"source": "open_food_facts", "per": "100ml", "kcal": 60, "protein": 3, "carbs": 5, "fat": 3, "saturated_fat": 2}' where id = '` + milk + `'`)
	c.cooksWith(`{"name": "Lapte", "quantity": 1, "unit": "l", "allergens": ["milk"], "product_id": "` + milk + `"}`)
	c.is("a product", at(c.nutritionNow(), "per_serving"), `{"kcal": 300, "protein": 15, "carbs": 25, "fat": 15, "saturated_fat": 10}`)
	c.is("isn't an estimate", at(c.nutritionNow(), "estimated"), `false`)
	c.is("source", at(c.nutritionNow(), "ingredients", 0, "source"), `"open_food_facts"`)
	c.is("nothing to ask", at(c.ask("nutrition", askDumplings, 200), "left"), `0`)
	if len(c.fake.Requests()) != 0 {
		t.Error("the AI was asked about a product that says it all")
	}

	c.exec(`update public.product set nutrition = nutrition - 'saturated_fat' where id = '` + milk + `'`)
	c.is("with a gap", at(c.nutritionNow(), "per_serving"), `null`)
	got := at(c.ask("nutrition", askDumplings, 200), "versions", 0, "nutrition")
	c.is("filled", at(got, "per_serving"), `{"kcal": 300, "protein": 15, "carbs": 25, "fat": 15, "saturated_fat": 11}`)
	c.is("is an estimate now", at(got, "estimated"), `true`)
	if n := c.sql(`select nutrition - 'saturated_fat' = nutrition from public.product where id = '` + milk + `'`); n != "true" {
		t.Error("an estimate went into the product, which other households see")
	}
	c.is("still the allergy", at(c.want("GET", "/v1/recipes", c.ioana, "", 200), "recipes", 0, "variants", 0, "current", "checks", 0, "conflicts", 0, "allergen"), `"milk"`)
}

// Every weight comes back as the AI gave it, and what is fried counts as the steps say.
func TestWeightsAndFrying(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(2, map[int]map[string]any{
		1: {"edible_percent": 80, "ml_grams": 0.5, "piece_grams": 10, "clove_grams": 20, "slice_grams": 30, "bunch_grams": 40},
		2: {"kcal": 900, "protein": 0, "carbs": 0, "fat": 100, "saturated_fat": 10, "fibre": 0},
	}))
	var list []string
	for _, unit := range []string{"g", "ml", "pc", "clove", "slice", "bunch"} {
		list = append(list, `{"name": "Ceva", "quantity": 10, "unit": "`+unit+`", "allergens": []}`)
	}
	c.cooksWith(append(list, grams("Ulei"))...)
	c.exec(`update public.recipe_version set content = content || '{"steps": ["Prăjește."]}' where id = '` + dumplings + `'`)
	c.ask("nutrition", askDumplings, 200)
	// 10 g of it, 80% eaten, is 28 kcal: 14 for each of two.
	for i, want := range []string{"14", "7", "140", "280", "420", "560", "243"} {
		c.is(fmt.Sprint("ingredient ", i), at(c.nutritionNow(), "ingredients", i, "kcal"), want)
	}
	c.is("the oil", at(c.nutritionNow(), "ingredients", 6, "left_in_pan"), `true`)
}

// Nobody pays again and again for a food the AI has no good answer for.
func TestAFoodWithoutAnAnswerIsNotAskedAgain(t *testing.T) {
	t.Parallel()
	bad := map[string]any{"kcal": 1464}
	c := newCooks(t, foodsOf(1, map[int]map[string]any{1: bad}), foodsOf(2, nil))
	c.cooksWith(grams("Mirodenii"))
	c.ask("nutrition", askDumplings, 200)
	c.ask("nutrition", askDumplings, 200)
	c.exec(`update public.food_estimate set estimated_at = now() - interval '31 days'`)
	c.ask("nutrition", askDumplings, 200) // old by now, but not worth a request of its own
	if n := len(c.fake.Requests()); n != 1 {
		t.Fatalf("%d requests to the AI", n)
	}
	c.exec(`update public.recipe_version set content = jsonb_insert(content, '{ingredients,0}', '` + grams("Făină") + `') where id = '` + dumplings + `'`)
	got := c.ask("nutrition", askDumplings, 200)
	if asked := c.asked(); asked != inRomanian+"1. Făină\n2. Mirodenii" {
		t.Errorf("asked %q", asked)
	}
	c.is("now it has one", at(got, "versions", 0, "nutrition", "per_serving", "kcal"), `700`)
	if got := c.sql(`select count(*) from public.food_estimate where kcal = 350 and estimated_at > now() - interval '1 hour'`); got != "2" {
		t.Errorf("%s good estimates", got)
	}
}

// A recipe that measures a known food in another way needs a weight nobody asked for. It is asked about once, also on its
// own, and changes nothing that is known.
func TestAWeightThatWasMissing(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(1, nil),
		foodsOf(1, map[int]map[string]any{1: {"kcal": 1464, "piece_grams": 99}}),
		foodsOf(1, map[int]map[string]any{1: {"kcal": 360, "ml_grams": 0.9, "edible_percent": 50, "piece_grams": 150}}),
		foodsOf(1, nil))
	c.cooksWith(grams("Piept de pui"))
	c.ask("nutrition", askDumplings, 200)
	with := func(ingredients ...string) {
		c.exec(`update public.recipe_version set content = content || '{"ingredients": [` + strings.Join(ingredients, ", ") + `]}' where id = '` + dumplings + `'`)
	}
	pieces, slices := `{"name": "Piept de pui", "quantity": 2, "unit": "pc", "allergens": []}`, `{"name": "Piept de pui", "quantity": 2, "unit": "slice", "allergens": []}`
	with(pieces, slices)
	c.is("nobody knows", at(c.nutritionNow(), "ingredients", 0, "missing"), `"no_weight"`)
	c.is("but can ask", at(c.nutritionNow(), "can_ask"), `true`)
	if n := len(c.fake.Requests()); n != 1 {
		t.Fatalf("%d requests: the AI was asked because someone looked", n)
	}
	// An answer that can't be true doesn't use up the one try.
	got := c.ask("nutrition", askDumplings, 200)
	if asked := c.asked(); asked != inRomanian+"1. Piept de pui [pc, slice]" {
		t.Errorf("asked %q", asked)
	}
	c.is("left", at(got, "left"), `1`)
	c.is("can still ask", at(got, "versions", 0, "nutrition", "can_ask"), `true`)
	got = c.ask("nutrition", askDumplings, 200)
	c.is("none left", at(got, "left"), `0`)
	c.is("two pieces", at(got, "versions", 0, "nutrition", "ingredients", 0, "kcal"), `525`) // 300 g, by the first answer
	c.is("no slices", at(got, "versions", 0, "nutrition", "ingredients", 1, "missing"), `"no_weight"`)
	c.is("nothing more to ask", at(got, "versions", 0, "nutrition", "can_ask"), `false`)
	if row := c.sql(`select concat_ws(' ', kcal, edible_percent, ml_grams, piece_grams, asked_units) from public.food_estimate where food = 'piept de pui'`); row != "350.00 100.0 0.500 150.000 {pc,slice}" {
		t.Errorf("stored: %s", row)
	}
	// The slice was asked about, so it isn't again: not alone, and not with a new food.
	c.ask("nutrition", askDumplings, 200)
	if n := len(c.fake.Requests()); n != 3 {
		t.Errorf("%d requests to the AI", n)
	}
	with(slices, `{"name": "Mălai", "quantity": 1, "unit": "cup", "allergens": []}`)
	c.ask("nutrition", askDumplings, 200)
	if asked := c.asked(); asked != inRomanian+"1. Mălai [ml]" {
		t.Errorf("asked %q", asked)
	}
}

// What the answer leaves out was never answered: it can be asked about at once.
func TestAFoodTheAISkipped(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(1, nil), foodsOf(1, nil))
	c.cooksWith(grams("Făină"), grams("Mălai"))
	got := c.ask("nutrition", askDumplings, 200)
	c.is("left", at(got, "left"), `1`)
	c.is("the other", at(got, "versions", 0, "nutrition", "ingredients", 1, "missing"), `"not_estimated"`)
	got = c.ask("nutrition", askDumplings, 200)
	if asked := c.asked(); asked != inRomanian+"1. Mălai" {
		t.Errorf("asked %q", asked)
	}
	c.is("whole", at(got, "versions", 0, "nutrition", "per_serving", "kcal"), `700`)
}

// A slip of the finger, or of the AI, must not keep anyone from their recipes.
func TestAnAmountWithoutEnd(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(1, nil))
	c.cooksWith(`{"name": "Făină", "quantity": 1e308, "unit": "kg", "allergens": []}`)
	c.is("the answer", at(c.ask("nutrition", askDumplings, 200), "versions", 0, "nutrition", "ingredients", 0, "missing"), `"no_weight"`)
	c.is("in the list", at(c.nutritionNow(), "per_serving"), `null`)
}

func TestAFailedRequestSavesNoEstimates(t *testing.T) {
	t.Parallel()
	c := newCooks(t, aitest.Chat(`{"foods": []}`), aitest.Chat(`{"foods": []}`), foodsOf(1, nil))
	c.cooksWith(grams("Făină"))
	c.refused("POST", "/v1/ai/nutrition", c.ana, c.body(askDumplings), 502, "invalid_output")
	if n := c.sql(`select count(*) from public.food_estimate`); n != "0" {
		t.Errorf("%s estimates", n)
	}
	c.is("it can be asked", at(c.nutritionNow(), "ingredients", 0, "missing"), `"not_estimated"`)
}

func TestTwoPeopleEstimateTheSameFood(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 2), make(chan struct{})
	c := newCooks(t, slowly(started, may, foodsOf(2, nil)), slowly(started, may, foodsOf(2, map[int]map[string]any{1: {"kcal": 360}, 2: {"kcal": 340}})))
	c.cooksWith(grams("Făină"), grams("Mălai"))
	got := make([]string, 2)
	var all sync.WaitGroup
	for i, token := range []string{c.ana, c.ioana} {
		body := c.body(askDumplings)
		all.Go(func() { got[i] = mustJSON(c.want("POST", "/v1/ai/nutrition", token, body, 200)) })
	}
	<-started
	<-started
	close(may)
	all.Wait()
	if got[0] != got[1] {
		t.Errorf("different answers:\n%s\n%s", got[0], got[1])
	}
}

// Names stay in the house, and so do the estimates.
func TestWhatTheAIGetsAboutFoods(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(2, nil), foodsOf(1, map[int]map[string]any{1: {"kcal": 340}}))
	c.cooksWith(grams("Făină fără gluten pentru Ana"), grams("Unt"))
	c.exec(`update public.recipe_version set change_note = 'secret note', content = content || '{"steps": ["secret step"]}' where id = '` + dumplings + `'`)
	c.ask("nutrition", askDumplings, 200)
	if asked := c.asked(); asked != inRomanian+"1. Făină fără gluten\n2. Unt" {
		t.Errorf("asked %q", asked)
	}
	raw := mustJSON(c.fake.Requests()[0].Body)
	for _, private := range []string{"Ana", "Ioana", "secret", "vegetarian", "nuts", "Supa"} {
		if strings.Contains(raw, private) {
			t.Errorf("the AI was told %q", private)
		}
	}
	if strings.Contains(c.log.String(), "gluten") {
		t.Error("the log has a food")
	}

	// Bogdan has butter too. He pays for his own and gets his own.
	c.exec(`insert into public.recipe (id, household_id, title) values ('bbbbbbbb-0000-0000-0000-0000000000a1', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'x');
		insert into public.recipe_variant (id, household_id, recipe_id) values ('bbbbbbbb-0000-0000-0000-0000000000a2', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-0000-0000-0000-0000000000a1');
		insert into public.recipe_version (id, household_id, recipe_variant_id, version, content) values ('bbbbbbbb-0000-0000-0000-0000000000a4', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'bbbbbbbb-0000-0000-0000-0000000000a2', 1, '{"servings": 2, "ingredients": [` + grams("Unt") + `]}')`)
	his := func() any {
		return at(c.want("GET", "/v1/recipes", c.bogdan, "", 200), "recipes", 0, "variants", 0, "current", "nutrition", "per_serving")
	}
	c.is("before he asks", his(), `null`)
	c.want("POST", "/v1/ai/nutrition", c.bogdan, c.body(`"version_ids": ["`+dumplings+`", "bbbbbbbb-0000-0000-0000-0000000000a4"]`), 200)
	if asked := c.asked(); asked != inRomanian+"1. Unt" {
		t.Errorf("asked for Bogdan: %q", asked)
	}
	c.is("his butter", at(his(), "kcal"), `340`)
	c.is("Ana's", at(c.nutritionNow(), "per_serving", "kcal"), `700`)
}

func TestFoodName(t *testing.T) {
	members := []allergy.Eater{{Name: "Ana"}, {Name: "Ștefan"}, {Name: "Ana Maria"}, {Name: "Olive"}, {Name: "Member 4"}, {Name: "🙂"}}
	for name, want := range map[string]string{
		"pâine pentru Ana":                    "pâine",
		"pâine pentru Ana Maria, coaptă":      "pâine coaptă",
		"unt pentru ana și Stefan, moale":     "unt moale",
		"bread for Ana & Ștefan":              "bread",
		"bread for Ana, Olive and Ștefan":     "bread",
		"lapte (Ana)":                         "lapte",
		"lapte (Ana Maria) rece":              "lapte rece",
		"Ana's bread":                         "bread",
		"Ana Maria’s bread":                   "bread",
		"olive oil":                           "olive oil",
		"ulei pentru prăjit":                  "ulei pentru prăjit",
		"paste pentru Anabela":                "paste pentru Anabela",
		"făină pentru Ana și ouă":             "făină și ouă",
		"iaurtul lui Mihai și lui Ana":        "iaurtul lui Mihai și", // no Mihai here
		"iaurtul lui Ștefan":                  "iaurtul",
		"iaurtul lui Ștefan și lui Ana, rece": "iaurtul rece",
		"pâine pentru Ana și pentru Ștefan":   "pâine",
		"pâine pentru Ana și pentru prieteni": "pâine și pentru prieteni",
		"pâinea Anei":                         "pâinea Anei",
		"unt pentru":                          "unt pentru",
		"lapte (rece)":                        "lapte (rece)",
		"pentru Ana":                          "?",
		"  lapte   acru ":                     "lapte acru",
	} {
		if got := foodName(name, members); got != want {
			t.Errorf("%q: got %q, want %q", name, got, want)
		}
	}
}

// More than fit into one request: the most used first, and the rest is counted.
func TestManyFoods(t *testing.T) {
	t.Parallel()
	c := newCooks(t, foodsOf(tasks.MaxFoods, nil), foodsOf(tasks.MaxFoods, nil), foodsOf(11, nil))
	var ids, sql []string
	for i := range 3 {
		var list []string
		for j := range 30 {
			list = append(list, grams(fmt.Sprintf("Aliment %d", i*30+j)))
		}
		list = append(list, grams("Făină"))
		id := fmt.Sprintf("aaaaaaaa-0000-0000-0001-%012d", i)
		ids = append(ids, `"`+id+`"`)
		sql = append(sql, fmt.Sprintf(`('%s', '%s', '%s', %d, '{"servings": 2, "ingredients": [%s]}')`, id, wholeHouse, original, 10+i, strings.Join(list, ",")))
	}
	c.exec(`insert into public.recipe_version (id, household_id, recipe_variant_id, version, content) values ` + strings.Join(sql, ","))
	ids[0], ids[1] = ids[1], ids[0] // the answer goes by this order
	list := `"version_ids": [` + strings.Join(ids, ", ") + `]`
	got := c.ask("nutrition", list, 200)
	c.is("left", at(got, "left"), `51`)
	c.is("the order", at(got, "versions", 0, "id"), ids[0])
	c.is("the first is whole", at(got, "versions", 0, "nutrition", "per_serving", "kcal"), `10850`)
	c.is("the last isn't", at(got, "versions", 2, "nutrition", "per_serving"), `null`)
	if !strings.HasPrefix(c.asked(), inRomanian+"1. Făină\n2. Aliment 30\n") {
		t.Errorf("asked %q", c.asked()[:60])
	}
	c.is("fewer", at(c.ask("nutrition", list, 200), "left"), `11`)
	c.is("then the rest", at(c.ask("nutrition", list, 200), "left"), `0`)
}

func TestNutritionRequestsThatArentRight(t *testing.T) {
	t.Parallel()
	c := newCooks(t)
	many := strings.TrimSuffix(strings.Repeat(`"`+version1+`", `, 31), ", ")
	for _, body := range []string{`"version_ids": []`, `"x": 1`, `"version_ids": [null]`, `"version_ids": ["x"]`, `"version_ids": [` + many + `]`} {
		c.refused("POST", "/v1/ai/nutrition", c.ana, c.body(body), 400, "invalid_request")
	}
	c.refused("POST", "/v1/ai/nutrition", c.ana, c.body(`"version_ids": ["`+nowhere+`"]`), 404, "gone")
	// A recipe without ingredients, or one this program can't read, has no numbers and costs nothing.
	c.exec(`update public.recipe_version set content = '{"servings": "x"}' where id = '` + version1 + `'`)
	c.is("nothing to say", c.ask("nutrition", `"version_ids": ["`+version2+`", "`+nowhere+`", "`+version1+`"]`, 200),
		`{"left": 0, "versions": [{"id": "`+version2+`", "nutrition": null}, {"id": "`+version1+`", "nutrition": null}]}`)
}

// The other phones hear of new numbers, and only when there are some.
func TestLiveTellsOfNutrition(t *testing.T) {
	t.Parallel()
	c := &cooks{fake: aitest.New(foodsOf(2, nil))}
	c.homes = newLiveHomes(t, func(a *api, _ *http.Server) { a.gateway = c.fake.Gateway(aitest.Spark) })
	ioana, bogdan := c.follow(c.ioana), c.follow(c.bogdan)
	c.cooksWith(grams("Făină"), grams("Mălai"))
	ioana.next(changedEvent("recipe"))
	c.ask("nutrition", askDumplings, 200)
	ioana.next(changedEvent("recipe"))
	c.ask("nutrition", askDumplings, 200)
	ioana.quiet()
	bogdan.quiet()
}
