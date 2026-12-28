package allergy

import "strings"

// An excuse stops a keyword from warning. There are two kinds, and both are short lists of what we are sure of.
// Anything unusual warns:
//   - "Fără X" and "X-free" (this file) excuse foods of X beside them, when X is a plain name of the allergen and
//     nothing narrows it: "fără lapte", not "fără lapte de vacă" or "fără lapte praf".
//   - Look-alikes (lookalikes.go) are whole phrases: "lapte de cocos".
//
// A choice in the text cancels both ("paste fără gluten sau normale", "rice noodles or regular"). An excuse never
// reaches another allergen or a tag. "Fără lactoză" excuses nothing: lactose-free milk is milk.

// plainNames are the only X. One word each, so a name of two words ("lapte praf", "tree nuts") excuses nothing.
var plainNames = map[string]Allergen{
	"gluten": Gluten,
	"lapte":  Milk, "lactate": Milk, "milk": Milk, "dairy": Milk,
	"oua": Eggs, "ou": Eggs, "eggs": Eggs, "egg": Eggs,
	"peste": Fish, "fish": Fish,
	"crustacee": Crustaceans, "moluste": Molluscs,
	"arahide": Peanuts, "peanuts": Peanuts, "peanut": Peanuts,
	"nuts": Nuts, "nut": Nuts, "nuci": Nuts,
	"soia": Soy, "soya": Soy, "soy": Soy,
	"telina": Celery, "celery": Celery,
	"mustar": Mustard, "mustard": Mustard,
	"susan": Sesame, "sesame": Sesame,
	"sulfiti": Sulphites, "sulphites": Sulphites, "sulfites": Sulphites,
}

// "nuci" is walnuts, or any nuts: granola "fără nuci" may have almonds. So only the word itself doesn't warn.
const onlyItself = "nuci"

// stillFree name the allergen, but "fără X" excuses them all the same: "făină fără gluten", "dairy-free milk".
var stillFree = set("faina", "flour", "ovaz", "oat", "oats", "cereale", "cereals", "lapte", "milk")

var (
	// stops end what an excuse can reach.
	stops = set(strings.Fields(`
		si and cu with plus in on pe la to into onto over under from for the a an your some of then until while by at
		pentru din dupa pana apoi peste langa intre sub spre un o
	`)...)
	// choices leave open which food it is. "/", "&" and "+" do too (split).
	choices = set(strings.Fields(`
		sau or ori fie either regular normal normala normale normali obisnuit obisnuita obisnuite usual clasic clasica clasice alternativ
	`)...)
	// nameChoices do so in a name. In a step they are about something else: "Do not boil the coconut milk".
	nameChoices = set(strings.Fields(`
		not nu isn aren if daca optional optionala optionale optionally preferably preferabil ideally ideal
	`)...)
	// afterOr make "or" no choice between foods: "for 5 minutes or until thick".
	afterOr = set("until", "so", "more", "less", "longer", "overnight", "pana", "mai")
	// glutenOf narrow even gluten: "fără gluten adăugat". Any other word after it only describes the food.
	glutenOf = set("de", "din", "from", "of", "adaugat", "added")
)

// near is how many words an excuse reaches in a step. In a name it is all, up to a gap or a stop.
const near = 2

// findChoices marks the words whose name, or sentence of a step, leaves a choice.
func (w *words) findChoices(isStep bool) {
	start, open := 0, false
	end := func(i int) {
		for ; start < i; start++ {
			w.open[start] = open
		}
		open = false
	}
	w.open = make([]bool, len(w.list))
	for i, word := range w.list {
		if isStep && w.gaps[i] == sentence {
			end(i)
		}
		idiom := (word == "or" || word == "sau") && i+1 < len(w.list) && afterOr[w.list[i+1]]
		if w.gaps[i] == slash || !isStep && nameChoices[word] || choices[word] && !(isStep && idiom) {
			open = true
		}
	}
	end(len(w.list))
}

// findFree fills in own and free.
func (w *words) findFree(isStep bool) {
	w.own, w.free = make([]allergens, len(w.list)), make([]allergens, len(w.list))
	for i, word := range w.list {
		if w.open[i] {
			continue
		}
		switch {
		case word == "fara" || word == "without" || word == "free" && (w.next(i, "from") || w.next(i, "of")):
			x := i + 1
			if word == "free" {
				x++
			}
			if x >= len(w.list) || w.gaps[x] != noGap || plainNames[w.list[x]] == "" || w.narrowedAfter(x) {
				continue
			}
			// In a step "without milk" may well be an order: "beat the butter without milk". "Without gluten" isn't.
			w.excuse(x, w.back(i, isStep), !isStep || w.list[x] == "gluten")
		case word == "free" && i > 0 && w.gaps[i] == noGap && !w.next(i, "range"):
			if plainNames[w.list[i-1]] == "" || w.narrowedBefore(i-1, isStep) || i > 1 && w.list[i-2] == "not" {
				continue
			}
			beside := w.ahead(i+1, isStep)
			if beside == nil && !isStep { // "pasta, gluten-free"
				beside = w.back(i-1, false)
			}
			w.excuse(i-1, beside, true)
		case plainNames[strings.TrimSuffix(word, "free")] != "" && strings.HasSuffix(word, "free"): // "glutenfree"
			w.excuse(i, w.ahead(i+1, isStep), true)
		}
	}
}

func (w words) next(i int, word string) bool {
	return i+1 < len(w.list) && w.gaps[i+1] == noGap && w.list[i+1] == word
}

// narrowedAfter: "fără lapte praf", "fără ouă crude".
func (w words) narrowedAfter(x int) bool {
	if x+1 == len(w.list) || w.gaps[x+1] != noGap {
		return false
	}
	after := w.list[x+1]
	if w.list[x] == "gluten" {
		return glutenOf[after]
	}
	return after != "si" && after != "and" && after != "cu" && after != "with" && after != "pentru" && after != "for"
}

// narrowedBefore: "cow milk free". A step may begin with a verb: "Add dairy-free yogurt".
func (w words) narrowedBefore(x int, isStep bool) bool {
	return w.list[x] != "gluten" && x > 0 && w.gaps[x] == noGap && !stops[w.list[x-1]] &&
		!(isStep && (x == 1 || w.gaps[x-1] == sentence))
}

// back lists the words before i, up to a gap or a stop. Right before i a gap may stand: "paste (fără gluten)".
func (w words) back(i int, isStep bool) (all []int) {
	if isStep && w.gaps[i] != noGap {
		return nil
	}
	for i--; i >= 0 && !stops[w.list[i]] && !(isStep && len(all) == near); i-- {
		all = append(all, i)
		if w.gaps[i] != noGap {
			break
		}
	}
	return all
}

// ahead lists the words from i on, up to a gap or a stop.
func (w words) ahead(i int, isStep bool) (all []int) {
	for ; i < len(w.list) && w.gaps[i] == noGap && !stops[w.list[i]] && !(isStep && len(all) == near); i++ {
		all = append(all, i)
	}
	return all
}

// excuse: the name at x doesn't warn, and if reaches the foods beside it don't either.
func (w *words) excuse(x int, beside []int, reaches bool) {
	name := w.list[x]
	if plainNames[name] == "" {
		name = strings.TrimSuffix(name, "free")
	}
	bit := bits[plainNames[name]]
	w.own[x] |= bit
	if !reaches || name == onlyItself {
		return
	}
	for _, i := range beside {
		w.free[i] |= bit
	}
}

// IsWithout tells whether the name would warn for the allergen if it weren't for an excuse: "paste fără gluten",
// "lapte de cocos".
func IsWithout(name string, a Allergen) bool {
	w := readName(name)
	if len(allergenWords(w, a, false, false)) > 0 {
		return false
	}
	w.literal = true
	return len(allergenWords(w, a, false, false)) > 0
}
