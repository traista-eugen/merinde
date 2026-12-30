// Package nutrition works out what one serving of a dish has, from its ingredients. The rules, and why:
// docs/nutrition.md. It has nothing to do with allergies: no check reads it.
package nutrition

import (
	"encoding/json"
	"math"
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
func Possible(v Values, fibre, alcohol float64) bool {
	for _, one := range []float64{v.Kcal, v.Protein, v.Carbs, v.Fat, v.Saturated, fibre, alcohol} {
		if !(one >= 0) { // also what isn't a number
			return false
		}
	}
	if v.Kcal > 902 || v.Saturated > v.Fat || v.Protein+v.Carbs+v.Fat+fibre+alcohol > 102 {
		return false
	}
	sum := 4*v.Protein + 4*v.Carbs + 9*v.Fat + 2*fibre + 7*alcohol
	return math.Abs(v.Kcal-sum) <= max(40, sum/4)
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
	return v, filled, ok && Possible(v, or0(l.Fibre), or0(l.Alcohol))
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
}

// Facts are the nutrition of a dish.
type Facts struct {
	// PerServing is nil as long as something isn't estimated, and when nothing could be counted.
	PerServing *Values `json:"per_serving"`
	Estimated  bool    `json:"estimated"`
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
	counted, waits := false, false
	fried := fries(d)
	for i, in := range d.Ingredients {
		var known *Estimate
		if e, ok := estimates[Key(in.Name)]; ok {
			known = &e
		}
		all, line := in.count(known, d.Servings, fried)
		if line.Missing != nil {
			waits = waits || *line.Missing == NotEstimated
		} else {
			one := all.times(1 / float64(d.Servings))
			kcal := math.Round(one.Kcal)
			line.Kcal = &kcal
			sum, counted = sum.plus(one), true
			facts.Estimated = facts.Estimated || line.Estimated
		}
		facts.Ingredients[i] = line
	}
	if counted && !waits {
		rounded := sum.rounded()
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

// oilPerServing is how much oil for frying counts, in grams: two tablespoons. A rule of thumb.
const oilPerServing = 27

// nothing is a food that has as good as no calories, in any amount: salt, water.
const nothing = 5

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
		return missing(NoAmount)
	}

	quantity := max(*in.Quantity, 0)
	amount, unit := quantity, *in.Unit // in g, ml or what is counted
	switch unit {
	case "kg":
		amount, unit = quantity*1000, "g"
	case "l":
		amount, unit = quantity*1000, "ml"
	case "tsp":
		amount, unit = quantity*5, "ml"
	case "tbsp":
		amount, unit = quantity*15, "ml"
	case "cup":
		amount, unit = quantity*250, "ml"
	case "pinch":
		amount, unit = quantity*0.5, "g"
	}
	var w Weights
	if e != nil {
		w = e.Weights
	}
	// weigh goes from ml or pieces to g, with a weight only the estimate has.
	weigh := func(one *float64) bool {
		if one == nil {
			return false
		}
		amount, line.Estimated = amount**one, true
		return true
	}
	known := true
	switch {
	case perMl && unit == "ml":
	case perMl: // the label counts by volume, and the recipe by weight or pieces
		if unit != "g" {
			known = weigh(map[string]*float64{"pc": w.Piece, "clove": w.Clove, "slice": w.Slice, "bunch": w.Bunch}[unit])
		}
		if known = known && w.Ml != nil; known {
			amount, line.Estimated = amount / *w.Ml, true
		}
	case unit != "g":
		known = weigh(map[string]*float64{"ml": w.Ml, "pc": w.Piece, "clove": w.Clove, "slice": w.Slice, "bunch": w.Bunch}[unit])
	}
	if !known {
		return missing(NoWeight)
	}
	if source == "estimate" { // a package says what is in it without bones
		amount *= e.Edible / 100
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

// isOil: what things are fried in, by the words of its name.
func (in Ingredient) isOil() bool {
	for word := range strings.FieldsSeq(allergy.Normalize(in.Name)) {
		switch word {
		case "ulei", "uleiul", "uleiuri", "oil", "oils", "untura", "lard":
			return true
		}
	}
	return false
}

// fries says whether something is fried: a step or an ingredient's name says so.
func fries(d Dish) bool {
	texts := append([]string{}, d.Steps...)
	for _, in := range d.Ingredients {
		texts = append(texts, in.Name)
	}
	for _, text := range texts {
		for word := range strings.FieldsSeq(allergy.Normalize(text)) {
			if strings.HasPrefix(word, "praj") && !strings.HasPrefix(word, "prajitur") || strings.HasPrefix(word, "fry") || word == "fried" || word == "deepfry" {
				return true
			}
		}
	}
	return false
}
