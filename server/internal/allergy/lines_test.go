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
