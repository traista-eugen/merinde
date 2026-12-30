package allergy

import (
	"bufio"
	"os"
	"slices"
	"strings"
	"testing"
)

// TestLines reads testdata/lines.txt: real ingredients and steps in both languages.
func TestLines(t *testing.T) {
	file, err := os.Open("testdata/lines.txt")
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	check, count := InName, map[string]int{}
	for lines := bufio.NewScanner(file); lines.Scan(); {
		line := lines.Text()
		switch {
		case line == "" || strings.HasPrefix(line, "#"):
			continue
		case line == "[names]":
			continue
		case line == "[steps]":
			check = InStep
			continue
		}
		at := strings.LastIndex(line, ": ")
		text, want := line[:at], line[at+2:]
		var got []string
		for _, a := range check(text) {
			got = append(got, string(a))
		}
		if got == nil {
			got = []string{"-"}
		}
		if got := strings.Join(got, ","); got != want {
			t.Errorf("%q: got %s, want %s", text, got, want)
		}
		count[want]++
	}
	if count["-"] < 100 || len(count) < 20 {
		t.Errorf("only %v were read", count)
	}
}

// An excuse is for one food. Whatever stands next to it, behind a comma, "și", "with"…, keeps its allergens.
func TestAnExcuseNeverReachesTheNextFood(t *testing.T) {
	var foods []string
	for _, a := range All {
		for _, word := range foodWords[a] {
			word = strings.ReplaceAll(word, "$", "")
			foods = append(foods, strings.ReplaceAll(word, "peste", "pește")) // without the diacritic it can be "over"
		}
	}
	excused := []string{
		"paste fără gluten", "gluten-free pasta", "gluten and dairy free bread", "unt vegan", "cașcaval de post", "dairy-free yogurt", "egg-free mayo",
		"făină de orez", "unt de migdale", "coconut milk", "rice noodles", "pasta (gluten-free)", "coconut", "muffin tin", "butterfly", "fără nuci",
		"tăiței din hrișcă fără gluten", "noodles made from rice, gluten-free", "smântână vegetală de soia", "plant-based cashew cheese",
	}
	for i, food := range foods {
		has := InName(food)
		others := []string{foods[(i*7+3)%len(foods)], excused[i%len(excused)], excused[(i/2+5)%len(excused)], excused[(i/3+11)%len(excused)]}
		for _, other := range others {
			for _, text := range []string{
				other + ", " + food, food + ", " + other, other + " și " + food, food + " and " + other, food + " cu " + other, other + " with " + food,
				other + " (" + food + ")", other + "/" + food,
			} {
				got := InName(text)
				for _, a := range has {
					if !slices.Contains(got, a) {
						t.Errorf("%q: %s is lost, got %v", text, a, got)
					}
				}
			}
			for _, step := range []string{"Add the " + other + ", " + food + " and salt.", "Adaugă " + food + " și " + other + ".", "Mix the " + other + " with the " + food + "."} {
				alone := InStep("Add the " + food + ".")
				got := InStep(step)
				for _, a := range alone {
					if !slices.Contains(got, a) {
						t.Errorf("step %q: %s is lost, got %v", step, a, got)
					}
				}
			}
		}
	}
}

// Every excuse, with a food that has what it excuses. Whatever joins the two, it warns.
func TestEveryExcuseBesideARealAllergen(t *testing.T) {
	foods := map[Allergen][]string{
		Gluten: {"pâine", "spaghetti", "flour"}, Milk: {"unt", "cheese", "lapte"}, Eggs: {"ouă", "mayonnaise"}, Fish: {"somon", "tuna"},
		Crustaceans: {"creveți", "prawns"}, Molluscs: {"midii", "squid"}, Soy: {"tofu", "soia"}, Nuts: {"migdale", "walnuts"},
		Peanuts: {"arahide", "satay"}, Celery: {"țelină", "celery"}, Mustard: {"muștar", "mustard"}, Sesame: {"susan", "tahini"},
		Sulphites: {"vin", "wine"}, Lupin: {"lupin"},
	}
	joins := []string{" sau ", " or ", " cu ", " with ", ", ", " și ", " and ", "/", " (", " fără zahăr, "}
	count := 0
	try := func(a Allergen, excuse string, isStep bool) {
		for i, join := range joins {
			food := foods[a][(count+i)%len(foods[a])]
			for _, text := range []string{excuse + join + food, food + join + excuse} {
				if !isStep && !slices.Contains(InName(text), a) {
					t.Errorf("%q: no %s", text, a)
				}
				if step := "Adaugă " + text + "."; !slices.Contains(InStep(step), a) {
					t.Errorf("step %q: no %s", step, a)
				}
			}
		}
		count++
	}
	for _, a := range All {
		for _, text := range lookAlikes[a] {
			text = strings.ReplaceAll(text, "$", "")
			try(a, text, false)
			// Alone it is fine, or it wouldn't be here. And it is needed: with a choice, a phrase warns.
			if slices.Contains(InName(text), a) {
				t.Errorf("%q has %s", text, a)
			}
			if !strings.Contains(text, " ") {
				continue
			}
			for _, other := range []string{" sau normal", " or regular", " / alt fel"} {
				if !slices.Contains(InName(text+other), a) {
					t.Errorf("%q: no %s", text+other, a)
				}
			}
		}
		for _, text := range inSteps[a] {
			try(a, strings.ReplaceAll(text, "$", ""), true)
		}
	}
	for x, a := range plainNames {
		for _, food := range foods[a] {
			for _, text := range []string{food + " fără " + x, food + " without " + x, x + "-free " + food, food + " free from " + x, x + "free " + food} {
				try(a, text, false)
				for _, more := range []string{text + " sau normal", text + " or regular", "with or " + text} {
					if !slices.Contains(InName(more), a) {
						t.Errorf("%q: no %s", more, a)
					}
				}
			}
			if x == "gluten" {
				continue
			}
			for _, narrow := range []string{"praf", "de casă", "crud", "afumat", "powder", "adăugat"} {
				if text := food + " fără " + x + " " + narrow; !slices.Contains(InName(text), a) {
					t.Errorf("%q: no %s", text, a)
				}
			}
			for _, narrow := range []string{"cow", "raw", "smoked", "added"} {
				if text := narrow + " " + x + " free " + food; !slices.Contains(InName(text), a) {
					t.Errorf("%q: no %s", text, a)
				}
			}
		}
	}
	if count < 1000 {
		t.Errorf("only %d excuses", count)
	}
}

func TestEmojiAreRead(t *testing.T) {
	for text, want := range map[string]string{
		"🥜":            "🥜 peanuts,nuts",
		"nuts & 🥚":     "nuts nuts|🥚 eggs",
		"🥛🐟":           "🥛 milk|🐟 fish",
		"🦐 și kiwi":    "🦐 crustaceans|kiwi ?",
		"🧀":            "🧀 milk?",
		"🥝":            "🥝 ?",
		"👩🏽‍🍳":         "👩🏽‍ ?|🍳 eggs?",
		"kiwi🥝, nuci ": "kiwi ?|🥝 ?|nuci nuts",
		"\U0001FAFF":   "\U0001FAFF ?",
		"???":          "??? ?",
		"și ":          "și ?",
		"● nuci\n● ou": "nuci nuts|ou eggs",
		"nuts!!":       "nuts nuts",
		" \u200b\n":    "",
		"":             "",
	} {
		var got []string
		for _, item := range Items(text) {
			var codes []string
			for _, a := range item.Allergens {
				codes = append(codes, string(a))
			}
			one := item.Text + " " + strings.Join(codes, ",")
			if item.Unchecked {
				one += "?"
			}
			got = append(got, one)
		}
		if got := strings.Join(got, "|"); got != want {
			t.Errorf("%q: got %q, want %q", text, got, want)
		}
	}
	got := Check(Dish{Ingredients: []Ingredient{{Name: "ouă"}, {Name: "unt"}}}, []Eater{{ID: "a", Allergies: []string{"🥝", "🍉", "🥚", "🧀"}}})
	if len(got.Conflicts) != 2 || got.Conflicts[0].Allergy != "🥚" || *got.Conflicts[1].Allergen != Milk || len(got.Unchecked) != 3 {
		t.Errorf("got %+v", got)
	}
}

// A look-alike must not hide a keyword it is a part of, as "toasted" once hid "toasted bun".
func TestEveryKeywordWarns(t *testing.T) {
	for _, a := range All {
		for _, keyword := range foodWords[a] {
			if name := strings.ReplaceAll(keyword, "$", ""); !slices.Contains(InName(name), a) {
				t.Errorf("%q: no %s", name, a)
			}
		}
	}
}
