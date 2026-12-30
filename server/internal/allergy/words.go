package allergy

import (
	"slices"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// words is a name or a step, ready for matching.
type words struct {
	list []string // normalized; "" matches nothing
	// gaps says what stands before each word. A phrase never reaches over a gap: "coconut, milk" isn't coconut milk.
	gaps []gap
	// own and free are what "fără gluten" or "dairy-free" does here (freefrom.go), one bit per allergen: own for its
	// own words, free for the words it speaks of. nil when there is no such phrase.
	own, free []allergens
	// open says of each word whether a choice stands in its name or sentence. Then nothing about it is excused.
	open []bool
	// isList is a name that lists several foods ("&", "și"), which look-alikes don't survive either.
	isList bool
	// literal reads the words without any excuse.
	literal bool
}

type gap byte

const (
	noGap    gap = iota
	comma        // or a bracket, dash…
	slash        // like "or"
	sentence     // a full stop, a new line…
)

// allergens is a set, one bit per place in All.
type allergens uint16

var bits = func() map[Allergen]allergens {
	m := map[Allergen]allergens{}
	for i, a := range All {
		m[a] = 1 << i
	}
	return m
}()

func isWord(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r) || unicode.Is(unicode.M, r)
}

// split cuts a text into words as they are spelled, lower case, with the gaps before them.
func split(text string) (spelled []string, gaps []gap) {
	var word strings.Builder
	before, spaced := noGap, true
	end := func() {
		if word.Len() > 0 {
			spelled, gaps = append(spelled, word.String()), append(gaps, before)
			word.Reset()
			before = noGap
		}
	}
	runes := []rune(strings.ToLower(norm.NFC.String(text)))
	for i, r := range runes {
		if isWord(r) {
			word.WriteRune(r)
			spaced = false
			continue
		}
		end()
		switch {
		case r == '\n' || strings.ContainsRune(".!?;:", r):
			before = sentence
		case unicode.IsSpace(r) || strings.ContainsRune(`'’"„”“`, r) || unicode.Is(unicode.Cf, r):
		case r == '&' || r == '+': // like "and"
			spelled, gaps, before = append(spelled, "and"), append(gaps, before), noGap
		case (r == '/' || r == '|') && !(i+1 < len(runes) && unicode.IsNumber(runes[i+1])): // not "1/2"
			before = max(before, slash)
		case strings.ContainsRune("-‐‑", r) && !spaced && i+1 < len(runes) && isWord(runes[i+1]):
			// "gluten-free"
		default:
			before = max(before, comma)
		}
		spaced = true
	}
	end()
	return spelled, gaps
}

func normalized(spelled string) string {
	if spelled == "rosé" { // the wine, not the flower
		return "rosewine"
	}
	return Normalize(spelled)
}

func readName(name string) words {
	spelled, gaps := split(name)
	w := words{list: make([]string, len(spelled)), gaps: gaps}
	for i, s := range spelled {
		w.list[i] = normalized(s)
	}
	w.isList = slices.ContainsFunc(w.list, func(word string) bool { return word == "si" || word == "and" || word == "plus" })
	w.findChoices(false)
	w.findFree(false)
	return w
}

// readStep reads a step. "peste" is the one word whose meaning hangs on a diacritic: "pește" is fish, "peste" is
// "over". It is judged on the original spelling:
//   - spelled "pește": fish, always;
//   - spelled "peste" in a text that uses diacritics: "over", dropped;
//   - spelled "peste" in a text without diacritics: can't tell, so it is fish,
//     unless a number or "noapte" follows ("peste 10 minute"). A false
//     warning is the safe side.
func readStep(step string, usesDiacritics bool) words {
	spelled, gaps := split(step)
	w := words{list: make([]string, len(spelled)), gaps: gaps}
	for i, s := range spelled {
		time := i+1 < len(spelled) && gaps[i+1] == noGap &&
			(spelled[i+1][0] >= '0' && spelled[i+1][0] <= '9' || spelled[i+1] == "noapte")
		if s == "peste" && (usesDiacritics || time) || isVerbCream(spelled, gaps, i) {
			continue
		}
		w.list[i] = normalized(s)
	}
	w.findChoices(true)
	w.findFree(true)
	return w
}

// isVerbCream finds "Cream the sugar with the oil". Only where a clause begins: in "whisk the eggs and cream
// together" it is the food.
func isVerbCream(spelled []string, gaps []gap, i int) bool {
	next := func(n int, any ...string) bool {
		return i+n < len(spelled) && gaps[i+n] == noGap && slices.Contains(any, spelled[i+n])
	}
	if spelled[i] != "cream" || i > 0 && gaps[i] == noGap && spelled[i-1] != "then" {
		return false
	}
	begins := i == 0 || gaps[i] == sentence
	return next(1, "the", "your") || next(1, "together") && (begins || next(2, "the", "your"))
}

// listed is for an allergy text: "fără gluten" is how some people type a gluten allergy, so nothing is excused.
func listed(list []string) words { return words{list: list} }

// toastedBreads are what is bread after "toasted", though the word alone warns of nothing: "bun" is good in Romanian.
// Other breads have keywords.
var toastedBreads = set(strings.Fields(`bun buns roll rolls bap baps barm barms sub subs hoagie hoagies crumb crumbs`)...)

// isToastedBread: "toasted" isn't toast in "toasted walnuts", but it is in "toasted bun" and "toasted sesame seed buns", unless
// they are gluten-free.
func (w words) isToastedBread(i int) bool {
	if w.list[i] != "toasted" {
		return false
	}
	for i++; i < len(w.list) && (w.gaps == nil || w.gaps[i] == noGap); i++ {
		if toastedBreads[w.list[i]] && (w.free == nil || w.free[i]&bits[Gluten] == 0) {
			return true
		}
		if stops[w.list[i]] { // after the breads, as "sub" is under in Romanian
			break
		}
	}
	return false
}

// sure tells whether the look-alike phrase of n words at i can be believed.
func (w words) sure(i, n int) bool {
	return w.gaps == nil || !w.isList && !w.open[i] && !slices.ContainsFunc(w.gaps[i+1:i+n], func(g gap) bool { return g != noGap })
}
