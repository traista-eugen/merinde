package allergy

import (
	"slices"
	"strings"
	"unicode/utf8"
)

// allergyNames are names for an EU allergen that aren't a food word
// themselves: chip names, medical terms, group names. They map a member's
// allergy text ("Shellfish allergy", "boală celiacă") and also match in an
// ingredient or a step ("mixed shellfish", "dairy").
var allergyNames = map[Allergen][]string{
	Gluten:      list(`gluten, celiac, coeliac, celiachie, boala celiaca, celiac disease, coeliac disease, cereale, cereals`),
	Crustaceans: list(`crustacean, crustacee, shellfish, seafood, fructe de mare`),
	Molluscs:    list(`mollusc, mollusk, moluste, shellfish, seafood, fructe de mare`),
	Milk:        list(`dairy, lactate, lapte de vaca, cow milk, cows milk`),
	Nuts:        list(`tree nut, tree nuts`),
	Sulphites:   list(`sulfit`),
}

// compoundEndings are the ends of English compounds: a word ending in one of
// these counts too, with or without a plural "s" ("flatbread", "swordfish",
// "buttermilk", "shortcakes"), unless it is in notCompounds.
var compoundEndings = map[Allergen][]string{
	Gluten: {"bread", "dough", "cake", "toast"},
	Fish:   {"fish"},
	Milk:   {"milk"},
}

var notCompounds = set(
	// Crustaceans or molluscs, which have their own keywords.
	"shellfish", "crayfish", "crawfish", "cuttlefish", "jellyfish", "starfish",
	// Plant drinks.
	"soymilk", "soyamilk", "oatmilk", "almondmilk", "coconutmilk", "ricemilk", "cashewmilk", "hazelnutmilk", "nutmilk",
	// Offal.
	"sweetbread",
)

// endings are what may follow a keyword's stem: Romanian singular, plural,
// articled and genitive endings, plus "-eturi" and "-ică".
var endings = set(list(`
	a, e, i, ea, ei, ia, ie, ii, ele, ile, iei, iile, iilor, elui, elor, ilor, eturi, eturile,
	eturilor, ica, uri, urile, urilor
`)...)

// articles are the only endings a short or "$" keyword takes ("tonul",
// "vinului", "checuri").
var articles = set("ul", "ului", "uri", "urile", "urilor")

const minStem = 4

// grammar holds the only words of an allergy text that are dropped without a
// trace: grammar, and the words for "allergy" itself.
var grammar = set(strings.Fields(`
	a al cu de din la pe in un o the an to of for from with in on
	alergie alergii alergic alergica alergeni intoleranta
	allergy allergies allergic intolerance intolerant
`)...)

func set(words ...string) map[string]bool {
	m := make(map[string]bool, len(words))
	for _, w := range words {
		m[w] = true
	}
	return m
}

// keyword is one keyword or phrase, ready for matching.
type keyword struct {
	text         string
	parts        []part
	naming       bool // names the allergen itself
	notInSteps   bool
	stillFree    bool // "fără X" excuses it though it names X
	wholeInSteps bool
}

type part struct {
	base  string
	exact bool   // matches only itself and its articled forms
	one   string // the singular of a listed plural, or ""
	stem  string // without the final vowel, or ""
}

func newKeyword(text string) keyword {
	k := keyword{text: text, notInSteps: notInSteps[text], stillFree: stillFree[text], wholeInSteps: wholeInSteps[text]}
	for word := range strings.SplitSeq(text, " ") {
		base, dollar := strings.CutSuffix(word, "$")
		p := part{base: base}
		letters := utf8.RuneCountInString(base)
		if p.exact = dollar || letters < 4; !p.exact {
			if letters >= 5 && strings.HasSuffix(base, "s") {
				p.one = base[:len(base)-1]
			}
			if letters > minStem && strings.ContainsRune("aeiou", rune(base[len(base)-1])) {
				p.stem = base[:len(base)-1]
			}
		}
		k.parts = append(k.parts, p)
	}
	return k
}

func (p part) matches(word string) bool {
	rest, starts := strings.CutPrefix(word, p.base)
	if p.exact {
		return starts && (rest == "" || articles[rest])
	}
	if starts || p.one != "" && word == p.one {
		return true
	}
	if p.stem == "" {
		return false
	}
	rest, starts = strings.CutPrefix(word, p.stem)
	return starts && endings[rest]
}

func (k keyword) at(words []string, i int) bool {
	if i+len(k.parts) > len(words) {
		return false
	}
	for j, p := range k.parts {
		if !p.matches(words[i+j]) {
			return false
		}
	}
	return true
}

// starts lists every index where all the keyword's words match.
func (k keyword) starts(words []string) []int {
	var found []int
	for i := range words {
		if k.at(words, i) {
			found = append(found, i)
		}
	}
	return found
}

func (k keyword) in(words []string) bool { return len(k.starts(words)) > 0 }

var (
	// keywords has each allergen's keywords by the first two letters of their
	// first word, which every word they match starts with. A household's
	// recipes are checked on every load, so this must be quick.
	keywords   = map[Allergen]map[string][]keyword{}
	notPhrases = map[Allergen][]keyword{}
	// notByStart has the same phrases by their first two letters, and stepsByStart those that count only in steps.
	notByStart, stepsByStart = map[Allergen]map[string][]keyword{}, map[Allergen]map[string][]keyword{}
)

// beginning is the first two letters of a text's first word, or its only one.
func beginning(text string) string {
	if len(text) < 2 || text[1] == ' ' {
		return text[:1]
	}
	return text[:2]
}

// compile runs after the lists are complete.
func compile() {
	for _, a := range All {
		names := append([]string{string(a)}, allergyNames[a]...)
		naming := set(append(names, namingWords[a]...)...)
		byStart := map[string][]keyword{}
		for _, text := range append(names, foodWords[a]...) {
			k := newKeyword(text)
			k.naming = naming[text]
			byStart[beginning(text)] = append(byStart[beginning(text)], k)
		}
		keywords[a] = byStart
		notByStart[a], stepsByStart[a] = map[string][]keyword{}, map[string][]keyword{}
		for _, text := range inSteps[a] {
			stepsByStart[a][beginning(text)] = append(stepsByStart[a][beginning(text)], newKeyword(text))
		}
		for _, text := range lookAlikes[a] {
			phrase := newKeyword(text)
			notPhrases[a] = append(notPhrases[a], phrase)
			notByStart[a][beginning(text)] = append(notByStart[a][beginning(text)], phrase)
		}
	}
}

// allergenWords finds the positions of the words that point to the allergen.
// With namingOnly, just the words that name the allergen itself.
func allergenWords(w words, a Allergen, inStep, namingOnly bool) map[int]bool {
	var hits map[int]bool
	hit := func(i int) {
		if hits == nil {
			hits = map[int]bool{}
		}
		hits[i] = true
	}
	bit := bits[a]
	left := w.list
	drop := func(i int) {
		if &left[0] == &w.list[0] {
			left = append([]string(nil), w.list...)
		}
		left[i] = "" // matches nothing
	}
	for start, word := range w.list {
		if word == "" || w.literal {
			continue
		}
		if w.own != nil && w.own[start]&bit != 0 {
			drop(start)
		}
		for _, phrase := range notByStart[a][beginning(word)] {
			if n := len(phrase.parts); phrase.at(w.list, start) && (n == 1 && !w.isToastedBread(start) || n > 1 && w.sure(start, n)) {
				for k := range n {
					drop(start + k)
				}
			}
		}
		if !inStep {
			continue
		}
		for _, phrase := range stepsByStart[a][beginning(word)] {
			if phrase.at(w.list, start) && !slices.ContainsFunc(w.gaps[start+1:start+len(phrase.parts)], func(g gap) bool { return g != noGap }) {
				for k := range phrase.parts {
					drop(start + k)
				}
			}
		}
	}
	excused := func(i, n int) bool {
		if w.free == nil || w.literal {
			return false
		}
		for _, free := range w.free[i : i+n] {
			if free&bit == 0 {
				return false
			}
		}
		return true
	}
	for i, word := range left {
		if word == "" {
			continue
		}
		for _, k := range keywords[a][beginning(word)] {
			switch {
			case inStep && k.notInSteps, namingOnly && !k.naming, !k.at(left, i):
			case inStep && k.wholeInSteps && word != k.text && word != k.text+"s":
			case (!k.naming || k.stillFree) && excused(i, len(k.parts)):
			default:
				for j := range k.parts {
					hit(i + j)
				}
			}
		}
		if namingOnly || excused(i, 1) || inStep && notInSteps[strings.TrimSuffix(word, "s")] {
			continue
		}
		for _, ending := range compoundEndings[a] {
			one := strings.TrimSuffix(word, "s")
			if len(word) > len(ending)+1 && (strings.HasSuffix(word, ending) || strings.HasSuffix(one, ending)) &&
				!notCompounds[one] {
				hit(i)
			}
		}
	}
	return hits
}
