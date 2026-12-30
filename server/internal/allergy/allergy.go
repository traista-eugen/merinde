// Package allergy checks food against the allergies of the people eating it
// (#28). It is the only list of rules: apps show its result and have none of
// their own.
//
// The AI model tags allergens and is told to avoid them, but a recipe or plan
// is only safe to save when this check finds no conflict for anyone eating. It
// flags an ingredient when its tags or a Romanian or English keyword in its
// name match someone's allergy, and a step when it names an allergen no
// ingredient explained.
//
// It fails safe: an allergy that maps to none of the 14 EU allergens can't be
// checked against tags, so it is reported as unchecked instead of passing.
// Where a name or a step is unclear, it warns. What may be excused is in
// freefrom.go ("fără gluten") and lookalikes.go ("lapte de cocos").
// testdata/lines.txt has real lines with what must and must not warn.
//
// What member.allergies holds is in docs/architecture.md ("Allergy codes").
package allergy

import (
	"cmp"
	"math"
	"regexp"
	"slices"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// Allergen is one of the 14 allergens EU law requires on labels (Regulation
// 1169/2011, Annex II).
type Allergen string

const (
	Gluten      Allergen = "gluten"
	Crustaceans Allergen = "crustaceans"
	Eggs        Allergen = "eggs"
	Fish        Allergen = "fish"
	Peanuts     Allergen = "peanuts"
	Soy         Allergen = "soy"
	Milk        Allergen = "milk"
	Nuts        Allergen = "nuts"
	Celery      Allergen = "celery"
	Mustard     Allergen = "mustard"
	Sesame      Allergen = "sesame"
	Sulphites   Allergen = "sulphites"
	Lupin       Allergen = "lupin"
	Molluscs    Allergen = "molluscs"
)

// All lists the allergens in the order results use.
var All = []Allergen{
	Gluten, Crustaceans, Eggs, Fish, Peanuts, Soy, Milk, Nuts, Celery, Mustard, Sesame, Sulphites, Lupin, Molluscs,
}

// Eater is someone eating the dish.
type Eater struct {
	// ID is the member's user id. Two people may have the same name, so
	// results are kept apart by both.
	ID    string
	Name  string
	Diets []string
	// Allergies are EU codes (what the app's chips store) or the text typed
	// under "Other" ("kiwi"). Other wordings ("Lactose intolerance", "lapte de
	// vacă") are mapped by keyword.
	Allergies []string
	// Portion is how many servings they eat of a dish. 0 is not set, which counts as 1.
	Portion float64
}

// MaxServings is the most a recipe is written or planned for.
const MaxServings = 20

// Servings is what to cook for these people: their portions together, rounded up to a whole serving.
func Servings(eaters []Eater) int {
	all := 0.0 // quarters, so the sum is exact
	for _, e := range eaters {
		all += cmp.Or(e.Portion, 1)
	}
	return min(max(int(math.Ceil(all)), 1), MaxServings)
}

// Ingredient is what the check needs of an ingredient.
type Ingredient struct {
	Name string
	// Allergens are tags from the model, a stored recipe or a catalogue.
	Allergens []string
}

// Dish is what is checked.
type Dish struct {
	Ingredients []Ingredient
	Steps       []string
	// Unsure are allergens an earlier version had in an ingredient, when nobody can say what became of it. For
	// whoever can't have them they are unchecked.
	Unsure []Allergen
}

// Conflict is an ingredient or a step that goes against someone's allergy.
type Conflict struct {
	PersonID string `json:"personId"`
	Person   string `json:"person"`
	// Allergy is as the member stored it.
	Allergy string `json:"allergy"`
	// Allergen is the EU allergen behind it; nil for a free-text allergy.
	Allergen *Allergen `json:"allergen"`
	// Ingredient is its name, or the step's text when found by "step".
	Ingredient string `json:"ingredient"`
	// FoundBy has "tag" (an allergen tag), "keyword" (a word in the name) or
	// "step" (a word in a step, for an allergen no ingredient conflicts on).
	FoundBy []string `json:"foundBy"`
	// Index is the place of the ingredient, or of the step when found by
	// "step".
	Index int `json:"-"`
}

// InStep tells whether Index counts steps.
func (c Conflict) InStep() bool { return slices.Contains(c.FoundBy, "step") }

// Unchecked is an allergy the check can't cover: show it, never treat it as
// passed.
type Unchecked struct {
	PersonID string `json:"personId"`
	Person   string `json:"person"`
	// Allergy is as typed, or the unmapped part of it: "kiwi" out of "kiwi și
	// nuci".
	Allergy string `json:"allergy"`
}

// Result is the whole check. A dish is safe without a warning only when both
// lists are empty.
type Result struct {
	Conflicts []Conflict
	// Unchecked are the allergies, or parts of one, that no EU allergen fully
	// accounts for. Their own words are still matched, but that can't be
	// relied on ("kiwi" won't find "fruit salad"), so the app must tell the
	// cook to check.
	Unchecked []Unchecked
}

// Item is one allergy named in a member's allergy text.
type Item struct {
	// Text is as typed, e.g. "kiwi" out of "kiwi și nuci".
	Text string
	// Allergens are the EU allergens it names.
	Allergens []Allergen
	// Terms are its other words and phrases, matched as they are.
	Terms []string
	// Unchecked is true unless every word names an EU allergen or is grammar.
	Unchecked bool
}

// Check checks a dish for everyone eating.
func Check(dish Dish, eaters []Eater) Result {
	return NewChecker(eaters).Check(dish)
}

// Checker holds the eaters' allergies worked out once, for checking many
// dishes.
type Checker struct {
	allergies []personAllergy
	// wanted are the allergens someone has. Looking for others takes time
	// for nothing.
	wanted    []Allergen
	unchecked []Unchecked
}

type personAllergy struct {
	eater   Eater
	allergy string
	items   []checkedItem
}

type checkedItem struct {
	Item
	key   string
	terms []keyword
}

// NewChecker reads the eaters' allergies.
func NewChecker(eaters []Eater) *Checker {
	c := &Checker{unchecked: []Unchecked{}}
	for _, eater := range eaters {
		seen := map[string]bool{}
		for _, text := range eater.Allergies {
			entry := personAllergy{eater: eater, allergy: text}
			for _, item := range Items(text) {
				checked := checkedItem{Item: item, key: Normalize(item.Text)}
				if checked.key == "" { // an emoji
					checked.key = item.Text
				}
				for _, term := range item.Terms {
					checked.terms = append(checked.terms, newKeyword(term))
				}
				entry.items = append(entry.items, checked)
				if item.Unchecked && !seen[checked.key] {
					seen[checked.key] = true
					c.unchecked = append(c.unchecked, Unchecked{eater.ID, eater.Name, item.Text})
				}
			}
			c.allergies = append(c.allergies, entry)
		}
	}
	for _, a := range All {
		if slices.ContainsFunc(c.allergies, func(p personAllergy) bool {
			return slices.ContainsFunc(p.items, func(i checkedItem) bool { return slices.Contains(i.Allergens, a) })
		}) {
			c.wanted = append(c.wanted, a)
		}
	}
	return c
}

// Check finds every ingredient, and every step naming an allergen no
// ingredient already conflicts on, that goes against an allergy.
func (c *Checker) Check(dish Dish) Result {
	result := Result{Conflicts: []Conflict{}, Unchecked: c.unchecked}
	if len(c.allergies) == 0 {
		return result
	}
	type place struct {
		person, name, what string
		isStep             bool
		index              int
	}
	seen := map[place]bool{}
	// Person and allergen (or free-text term) already found in an ingredient.
	explained := map[[3]string]bool{}
	check := func(index int, text string, w words, tags map[Allergen]bool, isStep bool) {
		byWords := map[Allergen]bool{}
		for _, a := range allergensInWords(w, c.wanted, isStep) {
			byWords[a] = true
		}
		add := func(p personAllergy, allergen *Allergen, what string, foundBy ...string) {
			key := place{p.eater.ID, p.eater.Name, what, isStep, index}
			if seen[key] {
				return
			}
			seen[key] = true
			result.Conflicts = append(result.Conflicts, Conflict{
				PersonID: p.eater.ID, Person: p.eater.Name, Allergy: p.allergy,
				Allergen: allergen, Ingredient: text, FoundBy: foundBy, Index: index,
			})
		}
		for _, p := range c.allergies {
			for _, item := range p.items {
				for _, allergen := range item.Allergens {
					key := [3]string{p.eater.ID, p.eater.Name, string(allergen)}
					var foundBy []string
					if isStep {
						if byWords[allergen] && !explained[key] {
							foundBy = append(foundBy, "step")
						}
					} else {
						if tags[allergen] {
							foundBy = append(foundBy, "tag")
						}
						if byWords[allergen] {
							foundBy = append(foundBy, "keyword")
						}
						if foundBy != nil {
							explained[key] = true
						}
					}
					if foundBy != nil {
						add(p, &allergen, string(allergen), foundBy...)
					}
				}
				// Free text: the allergy's own words are the keywords.
				for _, term := range item.terms {
					key := [3]string{p.eater.ID, p.eater.Name, term.text}
					if isStep && explained[key] || !term.in(w.list) {
						continue
					}
					by := "step"
					if !isStep {
						by = "keyword"
						explained[key] = true
					}
					add(p, nil, item.key, by)
				}
			}
		}
	}

	usesDiacritics := slices.ContainsFunc(dish.Steps, hasRomanianDiacritics)
	for _, i := range dish.Ingredients {
		usesDiacritics = usesDiacritics || hasRomanianDiacritics(i.Name)
	}
	for at, i := range dish.Ingredients {
		tags := map[Allergen]bool{}
		for _, tag := range i.Allergens {
			for _, a := range ForTag(tag) {
				tags[a] = true
			}
		}
		check(at, i.Name, readName(i.Name), tags, false)
	}
	for at, step := range dish.Steps {
		check(at, step, readStep(step, usesDiacritics), nil, true)
	}
	for _, p := range c.allergies {
		for _, item := range p.items {
			if slices.ContainsFunc(item.Allergens, func(a Allergen) bool {
				return slices.Contains(dish.Unsure, a) && !explained[[3]string{p.eater.ID, p.eater.Name, string(a)}]
			}) && !slices.ContainsFunc(result.Unchecked, func(u Unchecked) bool {
				return u.PersonID == p.eater.ID && u.Person == p.eater.Name && u.Allergy == item.Text
			}) {
				// The list is shared by every dish, so this one gets its own.
				result.Unchecked = append(slices.Clip(result.Unchecked), Unchecked{p.eater.ID, p.eater.Name, item.Text})
			}
		}
	}
	return result
}

// Normalize lower-cases a text, removes diacritics (ș→s, ă→a…) and separates
// the words by single spaces.
func Normalize(text string) string {
	var b strings.Builder
	space := false
	for _, r := range norm.NFD.String(text) {
		if unicode.Is(unicode.M, r) {
			continue
		}
		if !unicode.IsLetter(r) && !unicode.IsNumber(r) {
			space = b.Len() > 0
			continue
		}
		if space {
			b.WriteByte(' ')
			space = false
		}
		r = unicode.ToLower(r)
		if r == 'ς' {
			r = 'σ' // the same letter, at the end of a word
		}
		b.WriteRune(r)
	}
	return b.String()
}

// InName lists the EU allergens an ingredient name points to, by keyword.
func InName(name string) []Allergen {
	return allergensInWords(readName(name), All, false)
}

// InStep lists the EU allergens a recipe step names, by keyword. Looser than
// names only for words that name what the recipe itself makes ("aluat",
// "tort") and for "peste" meaning "over".
func InStep(step string) []Allergen {
	return allergensInWords(readStep(step, hasRomanianDiacritics(step)), All, true)
}

func allergensInWords(w words, wanted []Allergen, inStep bool) []Allergen {
	found := []Allergen{}
	for _, a := range wanted {
		if len(allergenWords(w, a, inStep, false)) > 0 {
			found = append(found, a)
		}
	}
	return found
}

func hasRomanianDiacritics(text string) bool {
	return strings.ContainsAny(norm.NFC.String(text), "ăâîșşțţĂÂÎȘŞȚŢ")
}

var (
	// What separates two allergies typed in one text: any punctuation, a dash
	// with a space beside it, a new line, or "și", "sau", "and", "or". A hyphen
	// or apostrophe inside a word stays ("tree-nuts", "za'atar").
	separators = regexp.MustCompile(`(?i)[^\p{L}\p{N}\p{M}\s\p{Z}'’-]+|[\s\p{Z}]-+|-+[\s\p{Z}]|\n+|[\s\p{Z}]+(?:și|şi|si|sau|and|or)[\s\p{Z}]+`)
	// A joining word left at the start of a part, as in "lapte (și fructe)".
	joiningWord = regexp.MustCompile(`(?i)^[\s\p{Z}]*(?:și|şi|si|sau|and|or)[\s\p{Z}]+`)
	possessive  = regexp.MustCompile(`(?i)['’]s(\P{L}|$)`)
	tagLanguage = regexp.MustCompile(`(?i)^\s*[a-z]{2,3}:`)
)

// Items splits a member's allergy text into the allergies it names and maps
// each: "kiwi și nuci" is kiwi (free text, unchecked) and nuts. Within one
// item, any word that no EU allergen accounts for makes the item unchecked and
// is matched on its own ("kiwi nuci" → nuts, plus the term "kiwi"). A food
// that only contains an allergen ("chocolate") adds that allergen and stays a
// term too. An emoji is an allergy like any other: read when it is clear, else
// unchecked. Only a blank text has no items.
func Items(allergy string) []Item {
	items := []Item{}
	for _, p := range pictures(allergy) {
		if p.emoji {
			items = append(items, emojiItem(p.text))
			continue
		}
		for _, text := range separators.Split(p.text, -1) {
			text = strings.TrimSpace(joiningWord.ReplaceAllString(text, ""))
			if Normalize(text) != "" {
				items = append(items, newItem(text))
			}
		}
	}
	if len(items) == 0 {
		if text := strings.TrimFunc(allergy, invisible); text != "" {
			items = append(items, Item{Text: text, Allergens: []Allergen{}, Terms: []string{}, Unchecked: true})
		}
	}
	return items
}

func newItem(text string) Item {
	// "cow's milk" is "cow milk".
	words := strings.Split(Normalize(possessive.ReplaceAllString(text, "$1")), " ")
	w := listed(words)
	if whole := Allergen(strings.Join(words, " ")); slices.Contains(All, whole) {
		return Item{Text: text, Allergens: []Allergen{whole}, Terms: []string{}}
	}
	item := Item{Text: text, Allergens: []Allergen{}, Terms: []string{}}
	covered, hits := map[int]bool{}, map[int]bool{}
	type span struct{ start, length int }
	var lookalikes []span
	for _, a := range All {
		for _, phrase := range notPhrases[a] {
			for _, start := range phrase.starts(words) {
				lookalikes = append(lookalikes, span{start, len(phrase.parts)})
				for k := range phrase.parts {
					covered[start+k] = true
				}
			}
		}
		// Any keyword adds its allergen; only a word that names the allergen
		// accounts for the text. "chocolate" is milk and still a term.
		if len(allergenWords(w, a, false, false)) > 0 {
			item.Allergens = append(item.Allergens, a)
		}
		for i := range allergenWords(w, a, false, true) {
			hits[i], covered[i] = true, true
		}
	}
	add := func(term string) {
		if !slices.Contains(item.Terms, term) {
			item.Terms = append(item.Terms, term)
		}
	}
	for i, word := range words {
		if !covered[i] && !grammar[word] {
			add(word)
		}
	}
	// A look-alike phrase that no allergen accounts for is an allergy of its
	// own, matched whole: "nucă de cocos" isn't tree nuts, and the "lapte de
	// cocos" in "arahide lapte de cocos" isn't milk. "unt de arahide" is
	// accounted for: its "arahide" is peanuts.
	for _, s := range lookalikes {
		accounted := false
		for k := range s.length {
			accounted = accounted || hits[s.start+k]
		}
		if !accounted {
			add(strings.Join(words[s.start:s.start+s.length], " "))
		}
	}
	item.Unchecked = len(item.Terms) > 0 || len(item.Allergens) == 0
	return item
}

// For lists the EU allergens behind a member's allergy text: an EU code, or
// any wording that names one or more. Empty means free text only. Use Items to
// also get the parts that map to nothing.
func For(allergy string) []Allergen {
	return allergensOf(Items(allergy))
}

func allergensOf(items []Item) []Allergen {
	found := []Allergen{}
	for _, a := range All {
		if slices.ContainsFunc(items, func(i Item) bool { return slices.Contains(i.Allergens, a) }) {
			found = append(found, a)
		}
	}
	return found
}

// ForTag lists the EU allergens an ingredient's tag stands for. The model's
// tags are EU codes; a catalogue's may be worded differently ("en:milk",
// "egg", "tree nuts"), so they are mapped like an allergy text.
func ForTag(tag string) []Allergen {
	if a := Allergen(tag); slices.Contains(All, a) {
		return []Allergen{a}
	}
	return For(tagLanguage.ReplaceAllString(tag, ""))
}

// Tags joins an ingredient's own tags with what its name says, as EU codes in
// the order of All.
func Tags(name string, tags []string) []Allergen {
	found := InName(name)
	for _, tag := range tags {
		found = append(found, ForTag(tag)...)
	}
	joined := []Allergen{}
	for _, a := range All {
		if slices.Contains(found, a) {
			joined = append(joined, a)
		}
	}
	return joined
}
