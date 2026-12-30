// Package nutrition works out what one serving of a dish has, from its ingredients. The rules, and why:
// docs/nutrition.md. It has nothing to do with allergies: no check reads it.
package nutrition

import (
	"encoding/json"
	"iter"
	"math"
	"slices"
	"strings"

	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// Values are of 100 g or 100 ml of a food, or of one serving of a dish. All in grams but Kcal.
type Values struct {
	Kcal    float64 `json:"kcal"`
	Protein float64 `json:"protein"`
	Carbs   float64 `json:"carbs"`
	Fat     float64 `json:"fat"`
	// Saturated is a part of Fat.
	Saturated float64 `json:"saturated_fat"`
}

func (v Values) times(factor float64) Values {
	return Values{v.Kcal * factor, v.Protein * factor, v.Carbs * factor, v.Fat * factor, v.Saturated * factor}
}

func (v Values) plus(w Values) Values {
	return Values{v.Kcal + w.Kcal, v.Protein + w.Protein, v.Carbs + w.Carbs, v.Fat + w.Fat, v.Saturated + w.Saturated}
}

func (v Values) rounded() Values {
	g := func(grams float64) float64 { return math.Round(grams*10) / 10 }
	return Values{math.Round(v.Kcal), g(v.Protein), g(v.Carbs), g(v.Fat), g(v.Saturated)}
}

// Possible says whether 100 g of a food can have these values, so that a number from the wrong column, or kJ read as
// kcal, isn't used. Fibre and alcohol have calories too; without them the calories may seem a little high.
//
// Carbs may have few calories or none in what is hardly anything else: a sweetener, baking powder.
func Possible(v Values, fibre, alcohol float64) bool {
	return possible(v, fibre, alcohol, v.Protein+v.Fat < 1)
}

// possible is Possible, with carbs that needn't have calories. For any label they needn't: some count the fibre of
// cocoa as carbs.
func possible(v Values, fibre, alcohol float64, emptyCarbs bool) bool {
	for _, one := range []float64{v.Kcal, v.Protein, v.Carbs, v.Fat, v.Saturated, fibre, alcohol} {
		if !(one >= 0) { // also what isn't a number
			return false
		}
	}
	if v.Kcal > 902 || v.Saturated > v.Fat || v.Protein+v.Carbs+v.Fat+alcohol > 102 || fibre > 102 {
		return false
	}
	least := 4*v.Protein + 4*v.Carbs + 9*v.Fat + 7*alcohol
	most := least + 2*fibre
	if emptyCarbs {
		least -= 4 * v.Carbs
	}
	return v.Kcal >= least-max(40, least/4) && v.Kcal <= most+max(40, most/4)
}

// Weights are what one of a unit weighs, in grams. Nil: nobody knows, or there is no such thing as a slice of it.
type Weights struct {
	Ml    *float64 `json:"ml"`
	Piece *float64 `json:"piece"`
	Clove *float64 `json:"clove"`
	Slice *float64 `json:"slice"`
	Bunch *float64 `json:"bunch"`
}

// Possible keeps the weights that can be true.
func (w Weights) Possible() Weights {
	between := func(grams *float64, least, most float64) *float64 {
		if grams == nil || !(*grams >= least && *grams <= most) {
			return nil
		}
		return grams
	}
	return Weights{
		between(w.Ml, 0.2, 2), between(w.Piece, 0.1, 5000), between(w.Clove, 0.05, 50), between(w.Slice, 1, 500), between(w.Bunch, 3, 1000),
	}
}

// Estimate is what the AI said about a food.
type Estimate struct {
	// Per100 is nil when its answer couldn't be true. The food isn't asked about again for a while.
	Per100 *Values
	// Edible is how much of the food is eaten, in percent: less than 100 with bones, shell or peel.
	Edible  float64
	Weights Weights
	// Asked are the units whose weight a recipe needed when the AI was asked: ml, pc, clove, slice, bunch. A weight that
	// is nil and in here isn't asked about again.
	Asked []string
}

// of is the weight of one of a unit.
func (w Weights) of(unit string) *float64 {
	return map[string]*float64{"ml": w.Ml, "pc": w.Piece, "clove": w.Clove, "slice": w.Slice, "bunch": w.Bunch}[unit]
}

// Label is product.nutrition: what a package says of 100 g, or of 100 ml. A nil value isn't on it.
type Label struct {
	Source    string   `json:"source"` // open_food_facts or label
	Per       string   `json:"per"`    // 100g or 100ml
	Kcal      *float64 `json:"kcal"`
	Protein   *float64 `json:"protein"`
	Carbs     *float64 `json:"carbs"`
	Fat       *float64 `json:"fat"`
	Saturated *float64 `json:"saturated_fat"`
	Fibre     *float64 `json:"fibre"`
	Alcohol   *float64 `json:"alcohol"`
}

// ReadLabel reads a stored label: nil when there is none, or none that can be used.
func ReadLabel(stored json.RawMessage) *Label {
	var l *Label
	if json.Unmarshal(stored, &l) != nil || l == nil {
		return nil
	}
	if l.Source != "open_food_facts" && l.Source != "label" || l.Per != "100g" && l.Per != "100ml" {
		return nil
	}
	return l
}

// values are the label's, with the gaps filled from the estimate. ok: they can be used. filled: the estimate was needed.
func (l *Label) values(e *Estimate) (v Values, filled, ok bool) {
	var other Values
	if e != nil && e.Per100 != nil {
		other = *e.Per100
	}
	ok = true
	take := func(own *float64, estimated float64) float64 {
		if own != nil {
			return *own
		}
		filled = true
		ok = ok && e != nil && e.Per100 != nil
		return estimated
	}
	v = Values{
		Kcal: take(l.Kcal, other.Kcal), Protein: take(l.Protein, other.Protein), Carbs: take(l.Carbs, other.Carbs), Fat: take(l.Fat, other.Fat),
	}
	v.Saturated = take(l.Saturated, min(other.Saturated, v.Fat))
	or0 := func(n *float64) float64 {
		if n == nil {
			return 0
		}
		return *n
	}
	return v, filled, ok && possible(v, or0(l.Fibre), or0(l.Alcohol), true)
}

// Key is the name under which a food is known. "" is no food.
func Key(name string) string {
	key := allergy.Normalize(name)
	if len(key) > MaxKey {
		return ""
	}
	return key
}

// MaxKey is how long a key may be, in bytes.
const MaxKey = 200

// Ingredient is one line of a recipe.
type Ingredient struct {
	Name string
	// Quantity and Unit are both nil for "to taste".
	Quantity *float64
	Unit     *string
	// Label is that of the product it uses, or nil.
	Label *Label
}

// Dish is a recipe as written.
type Dish struct {
	Servings    int
	Ingredients []Ingredient
	Steps       []string
}

// Missing says why an ingredient isn't counted.
type Missing string

const (
	NoAmount     Missing = "no_amount"
	NoWeight     Missing = "no_weight"
	NoValue      Missing = "no_value"
	NotEstimated Missing = "not_estimated"
)

// Line is what an ingredient adds to one serving.
type Line struct {
	// Source is open_food_facts, label or estimate. Nil for one that isn't counted.
	Source *string `json:"source"`
	// Estimated: the values, some of them, or the weight.
	Estimated bool `json:"estimated"`
	// Kcal is of one serving of the dish. Nil when it isn't counted.
	Kcal *float64 `json:"kcal"`
	// LeftInPan: it is oil for frying, and only a part of it counts.
	LeftInPan bool     `json:"left_in_pan"`
	Missing   *Missing `json:"missing"`
	// little: it is missing, but nobody uses enough of it to matter.
	little bool
}

// Facts are the nutrition of a dish.
type Facts struct {
	// PerServing is nil as long as something isn't estimated, and when nothing with calories could be counted.
	PerServing *Values `json:"per_serving"`
	// Estimated: something in it is an estimate, or it is incomplete.
	Estimated bool `json:"estimated"`
	// Incomplete: an ingredient that matters isn't counted, so there is more in it than the numbers say.
	Incomplete bool `json:"incomplete"`
	// CanAsk: asking the AI could still tell something that is missing.
	CanAsk bool `json:"can_ask"`
	// Ingredients has one line for each, in their order.
	Ingredients []Line `json:"ingredients"`
}

// Of works out a dish. Estimates are by Key; a food that isn't in them hasn't been asked about. Nil for a dish
// without servings or ingredients.
func Of(d Dish, estimates map[string]Estimate) *Facts {
	if d.Servings < 1 || len(d.Ingredients) == 0 {
		return nil
	}
	facts := &Facts{Ingredients: make([]Line, len(d.Ingredients))}
	var sum Values
	waits, whole := false, true
	fried := fries(d)
	for i, in := range d.Ingredients {
		var known *Estimate
		if e, ok := estimates[Key(in.Name)]; ok {
			known = &e
		}
		all, line := in.count(known, d.Servings, fried)
		if line.Missing != nil {
			waits = waits || *line.Missing == NotEstimated
			whole = false
			if !line.little {
				facts.Incomplete, facts.Estimated = true, true
			}
			facts.CanAsk = facts.CanAsk || waits || len(in.NeedsWeights(estimates)) > 0
		} else {
			one := all.times(1 / float64(d.Servings))
			kcal := math.Round(one.Kcal)
			line.Kcal = &kcal
			sum = sum.plus(one)
			facts.Estimated = facts.Estimated || line.Estimated
		}
		facts.Ingredients[i] = line
	}
	rounded := sum.rounded()
	// The salt alone, next to a chicken nobody can weigh, isn't a dish without calories.
	if !waits && (rounded.Kcal > 0 || whole) {
		facts.PerServing = &rounded
	}
	return facts
}

// NeedsEstimate says whether an ingredient can't be counted until someone asks for its estimate.
func (in Ingredient) NeedsEstimate(estimates map[string]Estimate) bool {
	key := Key(in.Name)
	if _, ok := estimates[key]; ok || key == "" {
		return false
	}
	_, line := in.count(nil, 1, false)
	return line.Missing != nil && *line.Missing == NotEstimated
}

// Weights are the units whose weight it takes to count an ingredient.
func (in Ingredient) Weights() []string {
	if in.Quantity == nil || in.Unit == nil {
		return nil
	}
	_, unit := measure(*in.Quantity, *in.Unit)
	list := weightsFor(unit, false)
	if in.Label != nil && in.Label.Per == "100ml" { // and the others in case the label can't be used
		for _, one := range weightsFor(unit, true) {
			if !slices.Contains(list, one) {
				list = append(list, one)
			}
		}
	}
	return list
}

// NeedsWeights are the units that keep a known food from being counted, and that nobody has asked about.
func (in Ingredient) NeedsWeights(estimates map[string]Estimate) []string {
	e, ok := estimates[Key(in.Name)]
	if !ok {
		return nil
	}
	if _, line := in.count(&e, 1, false); line.Missing == nil || *line.Missing != NoWeight || *in.Quantity > mostOfAnything {
		return nil
	}
	return slices.DeleteFunc(in.Weights(), func(unit string) bool { return e.Weights.of(unit) != nil || slices.Contains(e.Asked, unit) })
}

// measure turns kitchen measures into g and ml. Pieces and the like stay.
func measure(quantity float64, unit string) (float64, string) {
	switch unit {
	case "kg":
		return quantity * 1000, "g"
	case "l":
		return quantity * 1000, "ml"
	case "tsp":
		return quantity * 5, "ml"
	case "tbsp":
		return quantity * 15, "ml"
	case "cup":
		return quantity * 250, "ml"
	case "pinch":
		return quantity * 0.5, "g"
	}
	return quantity, unit
}

// weightsFor are the weights that lead from a unit to grams, or to ml when a label counts by volume. Nil for a unit
// nobody can weigh too.
func weightsFor(unit string, perMl bool) []string {
	var list []string
	if slices.Contains([]string{"pc", "clove", "slice", "bunch"}, unit) || unit == "ml" && !perMl {
		list = append(list, unit)
	}
	if perMl && unit != "ml" {
		list = append(list, "ml")
	}
	return list
}

// mostOfAnything is more than anybody cooks, in any unit. What is above it is a slip.
const mostOfAnything = 1e6

// oilPerServing is how much oil for frying counts, in grams: two tablespoons. A rule of thumb.
const oilPerServing = 27

// nothing is a food that has as good as no calories, in any amount: salt, water.
const nothing = 5

// rich is a food of which "to taste" can be a lot, in kcal per 100 g: oil, butter, sugar. Not pepper or parsley. A rule
// of thumb.
const rich = 300

// count gives what all of the ingredient has.
func (in Ingredient) count(e *Estimate, servings int, fried bool) (Values, Line) {
	missing := func(why Missing) (Values, Line) {
		// Without an estimate there is none to be had for a name that is no food.
		if e == nil && why != NoAmount && Key(in.Name) != "" {
			why = NotEstimated
		}
		return Values{}, Line{Missing: &why}
	}
	source, estimated, per100, perMl := "estimate", true, Values{}, false
	usable := false
	if in.Label != nil {
		if v, filled, ok := in.Label.values(e); ok {
			source, estimated, per100, perMl, usable = in.Label.Source, filled, v, in.Label.Per == "100ml", true
		}
	}
	if !usable {
		if e == nil || e.Per100 == nil {
			return missing(NoValue)
		}
		per100 = *e.Per100
	}
	line := Line{Source: &source, Estimated: estimated}
	if in.Quantity == nil || in.Unit == nil {
		if per100.Kcal <= nothing {
			return Values{}, line
		}
		_, line := missing(NoAmount)
		line.little = per100.Kcal < rich
		return Values{}, line
	}

	if *in.Quantity > mostOfAnything {
		why := NoWeight
		return Values{}, Line{Missing: &why}
	}
	amount, unit := measure(max(*in.Quantity, 0), *in.Unit) // in g, ml or what is counted
	var w Weights
	if e != nil {
		w = e.Weights
	}
	known := unit == "g" || unit == "ml" || len(weightsFor(unit, false)) > 0
	for _, one := range weightsFor(unit, perMl) {
		grams := w.of(one)
		if grams == nil {
			known = false
			break
		}
		if perMl && one == "ml" {
			amount /= *grams
		} else {
			amount *= *grams
		}
		line.Estimated = true
	}
	if !known {
		return missing(NoWeight)
	}
	// Bones and shells: a label is about what is eaten too. Without an estimate nobody knows, and all of it counts.
	if e != nil && e.Per100 != nil && e.Edible < 100 {
		amount *= e.Edible / 100
		line.Estimated = true
	}
	most := oilPerServing * float64(servings)
	if perMl {
		most = 30 * float64(servings) // the same in ml
	}
	if fried && in.isOil() && amount > most {
		amount, line.LeftInPan = most, true
	}
	return per100.times(amount / 100), line
}

// isOil: the food itself is what things are fried in. Tuna in oil isn't.
func (in Ingredient) isOil() bool {
	words := strings.Fields(strings.TrimPrefix(allergy.Normalize(in.Name), "restul de "))
	if len(words) == 0 {
		return false
	}
	switch words[0] {
	case "ulei", "uleiul", "uleiuri", "untura":
		return true
	}
	for i, word := range words {
		switch word {
		case "in", "with":
			return false
		case "oil", "oils", "lard":
			return i+1 == len(words) || words[i+1] != "packed" && words[i+1] != "cured"
		}
	}
	return false
}

// fries says whether something is fried in this recipe: a step does it, or its oil is there for that. Food that comes
// fried, such as "pâine prăjită" or "fried onions", doesn't say so.
func fries(d Dish) bool {
	for _, in := range d.Ingredients {
		if in.isOil() && saysFry(in.Name, true) {
			return true
		}
	}
	return slices.ContainsFunc(d.Steps, func(step string) bool { return saysFry(step, false) || heatsOil(step) })
}

// friedFoods are what "prăjiți" describes when it follows them. Anywhere else it tells the cook to fry.
var friedFoods = []string{"cartofi", "cartofii", "ardei", "ardeii", "carnati", "carnatii", "creveti", "crevetii"}

func saysFry(text string, evenFried bool) bool {
	for words := range parts(text, ".!?;:,\n") {
		at := func(i int) string {
			if i < 0 || i >= len(words) {
				return ""
			}
			return words[i]
		}
		for i, word := range words {
			before := at(i - 1)
			fry := false
			switch {
			case word == "prajit", word == "prajita", word == "prajite", word == "fried":
				fry = evenFried || before == "pentru" || before == "la" // "ulei pentru prăjit"
			case word == "prajiti":
				fry = evenFried || !slices.Contains(friedFoods, before)
			case strings.HasPrefix(word, "praj"):
				fry = !strings.HasPrefix(word, "prajit") // a cake, or a toaster
			case word == "fry", word == "deepfry":
				fry = before != "air"
			case word == "frying":
				fry = before != "air" && at(i+1) != "pan"
			}
			if fry {
				return true
			}
		}
	}
	return false
}

// heatsOil: "Heat the oil in a frying pan". A pan without oil toasts something.
func heatsOil(text string) bool {
	for words := range parts(text, ".!?;:\n") {
		sentence := " " + strings.Join(words, " ") + " "
		oil := slices.IndexFunc(words, func(word string) bool { return word == "oil" || word == "lard" })
		if oil < 0 || !strings.Contains(sentence, " frying pan ") {
			continue
		}
		if oil == 0 || words[oil-1] != "without" && words[oil-1] != "no" {
			return true
		}
	}
	return false
}

// parts are the words between some signs.
func parts(text, signs string) iter.Seq[[]string] {
	return func(yield func([]string) bool) {
		for part := range strings.FieldsFuncSeq(text, func(r rune) bool { return strings.ContainsRune(signs, r) }) {
			if !yield(strings.Fields(allergy.Normalize(part))) {
				return
			}
		}
	}
}
