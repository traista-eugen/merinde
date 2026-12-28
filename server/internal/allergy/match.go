package allergy

import (
	"strings"
	"unicode/utf8"
)

// lookAlikes are phrases removed before matching one allergen, because they
// contain a keyword but not the allergen.
var lookAlikes = map[Allergen][]string{
	Gluten: append(notPasta(), list(`
		blat de lucru, faina de migdale, faina de porumb, faina de orez, faina de cocos,
		faina de naut, almond flour, corn flour, rice flour, coconut flour, chickpea flour,
		tortilla de porumb, corn tortilla, pitaya
	`)...),
	Milk: list(`
		lapte de cocos, coconut milk, coconut cream, crema de cocos, lapte de migdale, almond milk,
		bean curd, lapte de soia, soy milk, lapte de ovaz, oat milk, lapte de orez, rice milk,
		unt de arahide, peanut butter, unt de cacao, cocoa butter, butternut
	`),
	Nuts:    list(`alune de pamant, nuca de cocos, nuci de cocos`),
	Peanuts: list(`alune de padure`),
}

// notPasta lists the "pastă de …" that isn't pasta. Any other "pastă de"
// counts as pasta ("pastă de casă"), so an unknown paste warns.
func notPasta() []string {
	var phrases []string
	for _, of := range list(`
		tomate, rosii, ardei, bulion, curry, chili, harissa, usturoi, ghimbir, susan, arahide,
		migdale, alune, fistic, nuci, caju, masline, hamsii, ansoa, peste, creveti, ton, somon,
		ficat, miso, soia, tamarind, cacao, vanilie, trufe, ciuperci, wasabi, hrean, mustar,
		curmale, zahar, dinti
	`) {
		phrases = append(phrases, "pasta$ de "+of, "pastei$ de "+of)
	}
	for _, of := range list(`
		tomato, curry, chili, chilli, miso, shrimp, anchovy, almond, tahini, sesame, garlic,
		ginger, harissa, tamarind, vanilla, date, bean, olive, peanut, truffle
	`) {
		phrases = append(phrases, of+" paste$")
	}
	return phrases
}

// notInSteps are keywords skipped in steps because they name what the recipe
// itself makes from its ingredients, which are checked on their own:
// "frământă aluatul" of a gluten-free bread, "coace tortul". Things a recipe
// usually buys (biscuiți, înghețată, toast, pizza, omletă) are not here: a
// step naming them warns.
var notInSteps = set(list(`
	aluat, dough, batter$, crumble$, blat, chec$, tort$, tarta$, tarte$, tartei$, tartele$, cake,
	placinta, prajitura, clatita$, clatite$, clatitei$, clatitele$, clatitelor$
`)...)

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
	"soymilk", "oatmilk", "almondmilk", "coconutmilk", "ricemilk",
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
	text       string
	parts      []part
	naming     bool // names the allergen itself
	notInSteps bool
}

type part struct {
	base  string
	exact bool   // matches only itself and its articled forms
	one   string // the singular of a listed plural, or ""
	stem  string // without the final vowel, or ""
}

func newKeyword(text string) keyword {
	k := keyword{text: text, notInSteps: notInSteps[text]}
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
	// notByStart has the same phrases by their first two letters.
	notByStart = map[Allergen]map[string][]keyword{}
)

func init() {
	for _, a := range All {
		names := append([]string{string(a)}, allergyNames[a]...)
		naming := set(append(names, namingWords[a]...)...)
		byStart := map[string][]keyword{}
		for _, text := range append(names, foodWords[a]...) {
			k := newKeyword(text)
			k.naming = naming[text]
			byStart[text[:2]] = append(byStart[text[:2]], k)
		}
		keywords[a] = byStart
		notByStart[a] = map[string][]keyword{}
		for _, text := range lookAlikes[a] {
			phrase := newKeyword(text)
			notPhrases[a] = append(notPhrases[a], phrase)
			notByStart[a][text[:2]] = append(notByStart[a][text[:2]], phrase)
		}
	}
}

// allergenWords finds the positions of the words that point to the allergen.
// With namingOnly, just the words that name the allergen itself.
func allergenWords(words []string, a Allergen, inStep, namingOnly bool) map[int]bool {
	var hits map[int]bool
	hit := func(i int) {
		if hits == nil {
			hits = map[int]bool{}
		}
		hits[i] = true
	}
	left := words
	for start, word := range words {
		if len(word) < 2 {
			continue
		}
		for _, phrase := range notByStart[a][word[:2]] {
			if !phrase.at(words, start) {
				continue
			}
			if &left[0] == &words[0] {
				left = append([]string(nil), words...)
			}
			for k := range phrase.parts {
				left[start+k] = "" // a blank matches nothing
			}
		}
	}
	for i, word := range left {
		if len(word) < 2 {
			continue
		}
		for _, k := range keywords[a][word[:2]] {
			if inStep && k.notInSteps || namingOnly && !k.naming || !k.at(left, i) {
				continue
			}
			for j := range k.parts {
				hit(i + j)
			}
		}
		if namingOnly {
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
