package allergy

import (
	"bufio"
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"
)

// testdata/cases.jsonl holds every call the tests of the old TypeScript rules
// made, with its result: one JSON object a line, under the old test's name.

type eaterJSON struct {
	Name      string   `json:"name"`
	Diets     []string `json:"diets"`
	Allergies []string `json:"allergies"`
}

func eaters(in []eaterJSON) []Eater {
	out := make([]Eater, len(in))
	for i, e := range in {
		out[i] = Eater{Name: e.Name, Diets: e.Diets, Allergies: e.Allergies}
	}
	return out
}

func parse[T any](t *testing.T, raw json.RawMessage) T {
	t.Helper()
	var v T
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &v); err != nil {
			t.Fatal(err)
		}
	}
	return v
}

// withoutPlace drops what the Go result doesn't have or adds: the meal is the
// caller's business, and people have ids.
func plain(t *testing.T, v any) any {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var out any
	if err := json.Unmarshal(raw, &out); err != nil {
		t.Fatal(err)
	}
	var walk func(any)
	walk = func(v any) {
		switch v := v.(type) {
		case []any:
			for _, x := range v {
				walk(x)
			}
		case map[string]any:
			delete(v, "where")
			delete(v, "personId")
			for _, x := range v {
				walk(x)
			}
		}
	}
	walk(out)
	return out
}

// changed are the old cases that have another result on purpose since the review of #107.
var changed = map[string][]Allergen{
	"Lasa la frigider peste noapte.": {},
	// Foods that usually contain more than the old rules said.
	"prăjitură": {Gluten, Eggs, Milk}, "prăjituri": {Gluten, Eggs, Milk}, "prajituri": {Gluten, Eggs, Milk}, "tortul": {Gluten, Eggs, Milk},
	"vafe": {Gluten, Eggs, Milk}, "pancake mix": {Gluten, Eggs, Milk}, "muffin": {Gluten, Eggs, Milk}, "brownie": {Gluten, Eggs, Milk},
	"brânzoaică": {Gluten, Eggs, Milk}, "pască": {Gluten, Eggs, Milk}, "șnițel": {Gluten, Eggs}, "Adaugă besamel.": {Gluten, Milk},
	"pesto": {Milk, Nuts}, "musli": {Gluten, Nuts}, "granola": {Gluten, Nuts}, "nougat": {Eggs, Nuts}, "frangipane": {Eggs, Milk, Nuts}, "dukkah": {Nuts, Sesame},
	"sos olandez": {Eggs, Milk}, "crème brûlée": {Eggs, Milk}, "béarnaise": {Eggs, Milk}, "cremă de zahăr ars": {Eggs, Milk}, "cremă de vanilie": {Eggs, Milk},
	"remoulade": {Eggs, Mustard}, "crab sticks": {Gluten, Crustaceans, Eggs, Fish}, "bețișoare de crab": {Gluten, Crustaceans, Eggs, Fish},
	// "Fără X" excuses the foods that usually contain X.
	"macaroane fără ou": {Gluten},
	// A verb.
	"Toast the seeds until golden.": {},
}

func TestOldCases(t *testing.T) {
	file, err := os.Open("testdata/cases.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	lines := bufio.NewScanner(file)
	lines.Buffer(nil, 1<<20)
	byTest := map[string][][]byte{}
	var names []string
	for lines.Scan() {
		line := append([]byte(nil), lines.Bytes()...)
		name := parse[struct{ Test string }](t, line).Test
		if byTest[name] == nil {
			names = append(names, name)
		}
		byTest[name] = append(byTest[name], line)
	}
	if err := lines.Err(); err != nil || len(names) < 25 {
		t.Fatalf("%d old tests, %v", len(names), err)
	}
	for _, name := range names {
		t.Run(name, func(t *testing.T) {
			for _, line := range byTest[name] {
				replay(t, line)
			}
		})
	}
}

func replay(t *testing.T, line []byte) {
	t.Helper()
	c := parse[struct {
		Call string
		Args []json.RawMessage
		Want any
	}](t, line)
	text := func() string { return parse[string](t, c.Args[0]) }
	ingredients := func(raw json.RawMessage) []Ingredient { return parse[[]Ingredient](t, raw) }
	var got any
	switch c.Call {
	case "allergensFor":
		got = For(text())
	case "allergensInName":
		got = InName(text())
	case "allergensInStep":
		got = InStep(text())
	case "tagAllergens":
		got = ForTag(text())
	case "allergyItems":
		type item struct {
			Text      string     `json:"text"`
			Allergens []Allergen `json:"allergens"`
			Terms     []string   `json:"terms"`
			Unchecked bool       `json:"unchecked"`
		}
		items := []item{}
		for _, i := range Items(text()) {
			items = append(items, item(i))
		}
		got = items
	case "findUncheckedAllergies":
		got = Check(Dish{}, eaters(parse[[]eaterJSON](t, c.Args[0]))).Unchecked
	case "findAllergyConflicts":
		dish := Dish{Ingredients: ingredients(c.Args[0])}
		if len(c.Args) > 3 {
			dish.Steps = parse[[]string](t, c.Args[3])
		}
		got = Check(dish, eaters(parse[[]eaterJSON](t, c.Args[1]))).Conflicts
	case "checkAllergies":
		dish := parse[Dish](t, c.Args[0])
		result := Check(dish, eaters(parse[[]eaterJSON](t, c.Args[1])))
		got = map[string]any{"conflicts": result.Conflicts, "unchecked": result.Unchecked}
	default:
		t.Fatalf("no counterpart for %s", c.Call)
	}
	if c.Call == "allergensInName" || c.Call == "allergensInStep" {
		if now, ok := changed[text()]; ok {
			c.Want = now
		}
	}
	if got, want := plain(t, got), plain(t, c.Want); !reflect.DeepEqual(got, want) {
		t.Errorf("%s(%s)\n got %v\nwant %v", c.Call, joined(c.Args), got, want)
	}
}

func joined(args []json.RawMessage) string {
	var b strings.Builder
	for _, a := range args {
		b.Write(a)
		b.WriteByte(' ')
	}
	return b.String()
}

func TestTwoPeopleWithOneNameAreKeptApart(t *testing.T) {
	got := Check(Dish{Ingredients: []Ingredient{{Name: "unt"}}}, []Eater{
		{ID: "a", Name: "Member", Allergies: []string{"milk"}},
		{ID: "b", Name: "Member", Allergies: []string{"milk", "kiwi"}},
	})
	if len(got.Conflicts) != 2 || got.Conflicts[0].PersonID != "a" || got.Conflicts[1].PersonID != "b" {
		t.Errorf("conflicts: %+v", got.Conflicts)
	}
	if len(got.Unchecked) != 1 || got.Unchecked[0].PersonID != "b" {
		t.Errorf("unchecked: %+v", got.Unchecked)
	}
}

func TestTagsJoinsStoredTagsWithTheName(t *testing.T) {
	got := Tags("bază pentru supă cu unt", []string{"celery", "en:milk", "nonsense"})
	if want := []Allergen{Milk, Celery}; !reflect.DeepEqual(got, want) {
		t.Errorf("got %v, want %v", got, want)
	}
}

func BenchmarkCheck(b *testing.B) {
	dish := Dish{Steps: []string{
		"Călește ceapa tocată în ulei la foc mic, amestecând des, circa 10 minute.",
		"Adaugă spanacul spălat și lasă-l să scadă, apoi stinge focul și pune mărarul.",
		"Întinde foile în tavă, unge-le cu ulei și pune umplutura între ele.",
		"Coace la 180 de grade, 40 de minute, până se rumenește deasupra.",
	}}
	for _, n := range []string{"spanac", "ceapă roșie", "ouă", "foi de plăcintă", "ulei de măsline", "mărar", "sare", "piper negru"} {
		dish.Ingredients = append(dish.Ingredients, Ingredient{Name: n})
	}
	checker := NewChecker([]Eater{{Name: "Ana", Allergies: []string{"milk", "kiwi"}}, {Name: "Dan", Allergies: []string{"nuts"}}})
	for b.Loop() {
		checker.Check(dish)
	}
}
