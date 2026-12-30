package nutrition

import (
	"encoding/json"
	"math"
	"strings"
	"testing"
)

func ptr[T any](v T) *T { return &v }

func some(name string, quantity float64, unit string) Ingredient {
	return Ingredient{Name: name, Quantity: &quantity, Unit: &unit}
}

func of(kcal, protein, carbs, fat, saturated float64, w Weights) Estimate {
	return Estimate{Per100: &Values{kcal, protein, carbs, fat, saturated}, Edible: 100, Weights: w}
}

var (
	known = map[string]Estimate{
		"faina":              of(350, 10, 72, 1, 0.2, Weights{Ml: ptr(0.6)}),
		"ulei":               of(900, 0, 0, 100, 10, Weights{Ml: ptr(0.9)}),
		"untura":             of(900, 0, 0, 100, 40, Weights{Ml: ptr(0.9)}),
		"oua":                {Per100: &Values{140, 12, 1, 10, 3}, Edible: 90, Weights: Weights{Piece: ptr(60.0)}},
		"sare":               of(0, 0, 0, 0, 0, Weights{Ml: ptr(1.2)}),
		"bulion":             of(5, 0.5, 0.5, 0, 0, Weights{Ml: ptr(1.0)}),
		"zeama":              of(6, 0.5, 1, 0, 0, Weights{Ml: ptr(1.0)}),
		"usturoi":            of(140, 6, 28, 0.5, 0.1, Weights{Clove: ptr(5.0), Piece: ptr(50.0)}),
		"paine":              of(260, 8, 50, 3, 0.6, Weights{Slice: ptr(30.0)}),
		"patrunjel":          of(40, 3, 6, 1, 0.1, Weights{Bunch: ptr(60.0)}),
		"pulpe":              {Per100: &Values{200, 20, 0, 13, 4}, Edible: 70},
		"ceva":               {}, // its answer couldn't be true
		"lapte de la vecini": of(65, 3.3, 4.8, 3.5, 2.3, Weights{Ml: ptr(1.03), Piece: ptr(1030.0)}),
	}
	milk = &Label{Source: "open_food_facts", Per: "100ml", Kcal: ptr(64.0), Protein: ptr(3.3), Carbs: ptr(4.8), Fat: ptr(3.5), Saturated: ptr(2.3)}
)

func (in Ingredient) with(l *Label) Ingredient {
	in.Label = l
	return in
}

// What each ingredient adds to a dish for one, with the reason or the source.
func TestIngredients(t *testing.T) {
	partly := *milk
	partly.Saturated = nil
	wrong := *milk
	wrong.Kcal = ptr(268.0) // kJ
	perGram := *milk
	perGram.Per, perGram.Source = "100g", "label"
	for name, c := range map[string]struct {
		in        Ingredient
		kcal      float64 // -1: not counted
		estimated bool
		is        string // the source, or why it is missing
	}{
		"grams":                          {some("Făină", 200, "g"), 700, true, "estimate"},
		"kilos":                          {some("FĂINĂ", 0.2, "kg"), 700, true, "estimate"},
		"a cup weighs less than its ml":  {some("făină", 1, "cup"), 525, true, "estimate"},
		"spoons":                         {some("ulei", 2, "tbsp"), 243, true, "estimate"},
		"teaspoons":                      {some("ulei", 2, "tsp"), 81, true, "estimate"},
		"litres":                         {some("ulei", 0.1, "l"), 810, true, "estimate"},
		"millilitres":                    {some("ulei", 100, "ml"), 810, true, "estimate"},
		"a pinch":                        {some("făină", 4, "pinch"), 7, true, "estimate"},
		"eggs without their shell":       {some("ouă", 2, "pc"), 151, true, "estimate"},
		"cloves":                         {some("usturoi", 2, "clove"), 14, true, "estimate"},
		"a head is not a clove":          {some("usturoi", 1, "pc"), 70, true, "estimate"},
		"slices":                         {some("pâine", 2, "slice"), 156, true, "estimate"},
		"a bunch":                        {some("pătrunjel", 0.5, "bunch"), 12, true, "estimate"},
		"nobody knows its weight":        {some("făină", 1, "pc"), -1, false, "no_weight"},
		"a unit from later":              {some("făină", 1, "can"), -1, false, "no_weight"},
		"salt to taste":                  {Ingredient{Name: "sare"}, 0, true, "estimate"},
		"5 kcal to taste":                {Ingredient{Name: "bulion"}, 0, true, "estimate"},
		"6 kcal to taste":                {Ingredient{Name: "zeamă"}, -1, false, "no_amount"},
		"oil to taste":                   {Ingredient{Name: "ulei"}, -1, false, "no_amount"},
		"nobody asked":                   {some("cartofi", 1, "kg"), -1, false, "not_estimated"},
		"nobody asked, to taste":         {Ingredient{Name: "cimbru"}, -1, false, "not_estimated"},
		"an answer that can't be true":   {some("ceva", 1, "kg"), -1, false, "no_value"},
		"no name":                        {some(" - ", 1, "kg"), -1, false, "no_value"},
		"none of it":                     {some("făină", 0, "g"), 0, true, "estimate"},
		"less than none":                 {some("făină", -5, "g"), 0, true, "estimate"},
		"a product, without an estimate": {some("Lapte", 250, "ml").with(milk), 160, false, "open_food_facts"},
		"a product before the estimate":  {some("lapte de la vecini", 0.25, "l").with(milk), 160, false, "open_food_facts"},
		"a product by weight":            {some("lapte de la vecini", 103, "g").with(milk), 64, true, "open_food_facts"},
		"a product by the piece":         {some("lapte de la vecini", 1, "pc").with(milk), 640, true, "open_food_facts"},
		"a label by weight, in ml":       {some("lapte de la vecini", 100, "ml").with(&perGram), 66, true, "label"},
		"a label by weight, in g":        {some("Lapte", 100, "g").with(&perGram), 64, false, "label"},
		"a product, its weight unknown":  {some("Lapte", 1, "pc").with(milk), -1, false, "not_estimated"},
		"a product with a gap":           {some("lapte de la vecini", 100, "ml").with(&partly), 64, true, "open_food_facts"},
		"a gap nobody can fill yet":      {some("Lapte", 100, "ml").with(&partly), -1, false, "not_estimated"},
		"a gap nobody can fill":          {some("ceva", 100, "ml").with(&partly), -1, false, "no_value"},
		"a product that can't be true":   {some("lapte de la vecini", 100, "g").with(&wrong), 65, true, "estimate"},
		"a label of food with bones":     {some("pulpe", 100, "g").with(&perGram), 45, true, "label"},
		"with bones, by the piece":       {some("pulpe", 1, "pc").with(&perGram), -1, false, "no_weight"},
		"a label, and no good estimate":  {some("ceva", 100, "g").with(&perGram), 64, false, "label"},
		"a million":                      {some("făină", 1e6, "g"), 3500000, true, "estimate"},
		"more than a million":            {some("făină", 1e6+1, "g"), -1, false, "no_weight"},
		"far too much":                   {some("făină", 1e308, "kg"), -1, false, "no_weight"},
		"far too much of a product":      {some("Lapte", 1e308, "l").with(milk), -1, false, "no_weight"},
		"a product to taste":             {Ingredient{Name: "lapte"}.with(milk), -1, false, "no_amount"},
	} {
		f := Of(Dish{Servings: 1, Ingredients: []Ingredient{c.in}}, known)
		line := f.Ingredients[0]
		kcal, is := -1.0, ""
		if line.Kcal != nil {
			kcal = *line.Kcal
		}
		if line.Source != nil {
			is = *line.Source
		}
		if line.Missing != nil {
			is += string(*line.Missing)
		}
		if kcal != c.kcal || line.Estimated != c.estimated || is != c.is {
			t.Errorf("%s: %v kcal, estimated %v, %q, want %+v", name, kcal, line.Estimated, is, c)
		}
		lacks := c.kcal < 0 && name != "6 kcal to taste" && name != "a product to taste"
		if (f.PerServing != nil) != (c.kcal >= 0) || f.Estimated != (c.estimated || lacks) || f.Incomplete != lacks {
			t.Errorf("%s: the dish is %+v", name, f)
		}
		if c.in.NeedsEstimate(known) != (is == "not_estimated") {
			t.Errorf("%s: needs an estimate: %v", name, c.in.NeedsEstimate(known))
		}
	}
}

func TestPerServing(t *testing.T) {
	d := Dish{Servings: 4, Ingredients: []Ingredient{some("făină", 400, "g"), some("ouă", 4, "pc"), some("Lapte", 500, "ml").with(milk), {Name: "ulei"}}}
	f := Of(d, known)
	// Flour 1400 kcal, eggs 216 g × 1.4 = 302.4, milk 320.
	want := Values{Kcal: 506, Protein: 20.6, Carbs: 78.5, Fat: 10.8, Saturated: 4.7}
	if f.PerServing == nil || *f.PerServing != want || !f.Estimated || !f.Incomplete {
		t.Errorf("got %+v, want %+v", f.PerServing, want)
	}
	if *f.Ingredients[0].Kcal != 350 || *f.Ingredients[3].Missing != NoAmount {
		t.Errorf("lines: %+v", f.Ingredients)
	}
	// Twice of everything for twice as many is the same serving.
	double := Dish{Servings: 8}
	for _, in := range d.Ingredients {
		if in.Quantity != nil {
			in.Quantity = ptr(*in.Quantity * 2)
		}
		double.Ingredients = append(double.Ingredients, in)
	}
	if got := Of(double, known); *got.PerServing != want {
		t.Errorf("doubled: %+v", got.PerServing)
	}
	// Without the potatoes a number would only mislead. The lines are there.
	d.Ingredients = append(d.Ingredients, some("cartofi", 1, "kg"))
	if got := Of(d, known); got.PerServing != nil || *got.Ingredients[0].Kcal != 350 {
		t.Errorf("without the potatoes: %+v", got)
	}
	// Only a product: not an estimate.
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("Lapte", 100, "ml").with(milk)}}, nil); got.Estimated || got.Incomplete || got.PerServing.Saturated != 2.3 {
		t.Errorf("only milk: %+v", got)
	}
	// Nothing could be counted: no zero.
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{{Name: "ulei"}}}, known); got.PerServing != nil {
		t.Errorf("only oil to taste: %+v", got)
	}
	// Nor is the salt a dish without calories. A pot of salt water is.
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("sare", 5, "g"), some("pui", 1, "pc")}}, map[string]Estimate{"sare": known["sare"], "pui": of(200, 20, 0, 13, 4, Weights{})}); got.PerServing != nil || !got.Incomplete {
		t.Errorf("salt, and a chicken nobody can weigh: %+v", got)
	}
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("sare", 5, "g")}}, known); got.PerServing == nil || got.Incomplete {
		t.Errorf("only salt: %+v", got)
	}
	// Milk by its label and oil to taste isn't an exact number.
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("Lapte", 100, "ml").with(milk), {Name: "ulei"}}}, known); !got.Estimated || !got.Incomplete || got.PerServing.Kcal != 64 {
		t.Errorf("milk and oil to taste: %+v", got)
	}
	if Of(Dish{Servings: 0, Ingredients: d.Ingredients}, known) != nil || Of(Dish{Servings: 2}, known) != nil {
		t.Error("a dish without servings or ingredients has numbers")
	}
}

// The estimate fills only what the label leaves out, and never with more than there can be.
func TestAGapInALabel(t *testing.T) {
	partly := *milk
	partly.Saturated = nil
	in := some("lapte de la vecini", 100, "ml").with(&partly)
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{in}}, known); *got.PerServing != (Values{64, 3.3, 4.8, 3.5, 2.3}) {
		t.Errorf("got %+v", got.PerServing)
	}
	skimmed := partly
	skimmed.Kcal, skimmed.Fat = ptr(34.0), ptr(0.1)
	in.Label = &skimmed
	if got := Of(Dish{Servings: 1, Ingredients: []Ingredient{in}}, known); got.PerServing.Saturated != 0.1 || got.PerServing.Kcal != 34 {
		t.Errorf("skimmed: %+v", got.PerServing)
	}
}

// "Pepper to taste" stands in nearly every recipe. What it adds doesn't make the number a wrong one; oil does.
func TestToTaste(t *testing.T) {
	estimates := map[string]Estimate{"faina": known["faina"], "piper": of(251, 10, 39, 3, 1, Weights{}), "zahar": of(300, 0, 75, 0, 0, Weights{}), "miere": of(299, 0, 75, 0, 0, Weights{}), "sare": known["sare"]}
	for name, incomplete := range map[string]bool{"piper": false, "miere": false, "zahăr": true} {
		f := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("făină", 100, "g"), {Name: name}}}, estimates)
		if f.Incomplete != incomplete || f.PerServing == nil || f.Ingredients[1].Missing == nil || *f.Ingredients[1].Missing != NoAmount || f.CanAsk {
			t.Errorf("%s to taste: %+v", name, f)
		}
	}
	// It doesn't make an exact number an estimate either.
	if f := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("Lapte", 100, "ml").with(milk), {Name: "piper"}}}, estimates); f.Estimated || f.Incomplete {
		t.Errorf("milk with pepper: %+v", f)
	}
	// Salt, with pepper to taste, is still no dish without calories.
	if f := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("sare", 5, "g"), {Name: "piper"}}}, estimates); f.PerServing != nil {
		t.Errorf("salt and pepper: %+v", f.PerServing)
	}
}

func TestCanAsk(t *testing.T) {
	estimates := map[string]Estimate{"faina": known["faina"], "pui": {Per100: known["pulpe"].Per100, Edible: 100, Asked: []string{"slice"}}, "ceva": {}}
	for name, c := range map[string]struct {
		in   Ingredient
		want bool
	}{
		"counted":        {some("făină", 1, "g"), false},
		"a new food":     {some("mere", 1, "g"), true},
		"a new unit":     {some("pui", 1, "pc"), true},
		"asked before":   {some("pui", 1, "slice"), false},
		"no good answer": {some("ceva", 1, "g"), false},
		"to taste":       {Ingredient{Name: "pui"}, false},
	} {
		if f := Of(Dish{Servings: 1, Ingredients: []Ingredient{some("făină", 1, "g"), c.in, {Name: "ceva"}}}, estimates); f.CanAsk != c.want {
			t.Errorf("%s: %v", name, f.CanAsk)
		}
	}
}

func TestOilForFrying(t *testing.T) {
	oil := *milk
	oil.Kcal, oil.Protein, oil.Carbs, oil.Fat, oil.Saturated = ptr(828.0), ptr(0.0), ptr(0.0), ptr(92.0), ptr(10.0)
	for name, c := range map[string]struct {
		in    Ingredient
		steps []string
		kcal  float64
		left  bool
	}{
		"baked":              {some("ulei", 300, "g"), []string{"Coace totul."}, 1350, false},
		"fried":              {some("ulei", 300, "g"), []string{"Amestecă.", "Prăjește chiftelele."}, 243, true},
		"to fry":             {some("ulei", 300, "g"), []string{"Se prăjesc în ulei încins."}, 243, true},
		"English":            {some("ulei", 300, "g"), []string{"Fry until golden."}, 243, true},
		"deep-fry":           {some("ulei", 300, "g"), []string{"Deep-fry the fish."}, 243, true},
		"in a frying pan":    {some("ulei", 300, "g"), []string{"Toast the nuts in a frying pan."}, 1350, false},
		"while frying":       {some("ulei", 300, "g"), []string{"Turn it while frying."}, 243, true},
		"in an air fryer":    {some("ulei", 300, "g"), []string{"Air-fry in the air fryer."}, 1350, false},
		"with toast":         {some("ulei", 300, "g"), []string{"Bate maioneza. Servește cu pâine prăjită."}, 1350, false},
		"with chips":         {some("ulei", 300, "g"), []string{"Servește cu cartofi prăjiți."}, 1350, false},
		"with fried onions":  {some("ulei", 300, "g"), []string{"Top with fried onions."}, 1350, false},
		"in hot oil":         {some("ulei", 300, "g"), []string{"În ulei încins, prăjiți șnițelele."}, 243, true},
		"in hot oil, bare":   {some("ulei", 300, "g"), []string{"În ulei încins prăjiți șnițelele."}, 243, true},
		"in a pan":           {some("ulei", 300, "g"), []string{"Într-o tigaie, prăjiți ceapa."}, 243, true},
		"shape and fry":      {some("ulei", 300, "g"), []string{"Formați chiftele, prăjiți-le 5 minute."}, 243, true},
		"after potatoes":     {some("ulei", 300, "g"), []string{"Scoateți cartofii, prăjiți ceapa."}, 243, true},
		"with peppers":       {some("ulei", 300, "g"), []string{"Adaugă ardeii prăjiți și cartofii prăjiți."}, 1350, false},
		"heat the oil":       {some("ulei", 300, "g"), []string{"Heat the oil in a frying pan."}, 243, true},
		"a pan, then oil":    {some("ulei", 300, "g"), []string{"In a frying pan, heat the oil."}, 243, true},
		"a pan without oil":  {some("ulei", 300, "g"), []string{"Toast the nuts in a frying pan without oil."}, 1350, false},
		"oil afterwards":     {some("ulei", 300, "g"), []string{"Toast the nuts in a frying pan. Whisk the oil in."}, 1350, false},
		"please fry":         {some("ulei", 300, "g"), []string{"Taie ceapa. Prăjiți-o 5 minute."}, 243, true},
		"cut and fry":        {some("ulei", 300, "g"), []string{"Tăiați și prăjiți ceapa."}, 243, true},
		"oil for frying":     {some("ulei", 300, "g"), []string{"Încinge uleiul pentru prăjit."}, 243, true},
		"in a toaster":       {some("ulei", 300, "g"), []string{"Pune pâinea în prăjitor."}, 1350, false},
		"a cake":             {some("ulei", 300, "g"), []string{"Taie prăjitura."}, 1350, false},
		"named for frying":   {some("ulei pentru prăjit", 300, "g"), nil, -1, false},
		"up to the limit":    {some("ulei", 54, "g"), []string{"Prăjește."}, 243, false},
		"lard":               {some("untură", 300, "g"), []string{"Prăjește."}, 243, true},
		"flour isn't oil":    {some("făină", 300, "g"), []string{"Prăjește."}, 525, false},
		"a bottle by volume": {some("ulei", 300, "ml").with(&oil), []string{"Prăjește."}, 248, true},
	} {
		f := Of(Dish{Servings: 2, Ingredients: []Ingredient{c.in}, Steps: c.steps}, known)
		line, kcal := f.Ingredients[0], -1.0
		if line.Kcal != nil {
			kcal = *line.Kcal
		}
		if kcal != c.kcal || line.LeftInPan != c.left {
			t.Errorf("%s: %v kcal, left in the pan %v, want %v and %v", name, kcal, line.LeftInPan, c.kcal, c.left)
		}
	}
	// What only lies in oil isn't oil, whatever else is fried.
	for name, want := range map[string]bool{
		"ton în ulei": false, "roșii uscate în ulei": false, "tuna in oil": false, "tuna in olive oil, drained": false, "anchovies with oil": false,
		"oil-packed tuna": false, "oil-cured olives": false, "restul de unt": false, "restul de ulei": true, "conservă de ton cu ulei": false, "boiled potatoes": false, "": false,
		"ulei": true, "Uleiul rămas": true, "ulei de măsline": true, "untură de porc": true, "olive oil": true, "Oil for frying": true,
		"vegetable oil, to fry in": true, "lard": true,
	} {
		if got := some(name, 300, "g").isOil(); got != want {
			t.Errorf("%q is oil: %v", name, got)
		}
	}
	// Nuts that come fried don't fry anything.
	nuts := map[string]Estimate{"ulei": known["ulei"], "arahide prajite": known["faina"]}
	if f := Of(Dish{Servings: 2, Ingredients: []Ingredient{some("ulei", 300, "g"), some("arahide prăjite", 100, "g")}}, nuts); f.Ingredients[0].LeftInPan {
		t.Error("the oil counts as for frying because of the nuts")
	}
	english := map[string]Estimate{"oil for fried fish": known["ulei"]}
	if f := Of(Dish{Servings: 2, Ingredients: []Ingredient{some("Oil for fried fish", 300, "g")}}, english); !f.Ingredients[0].LeftInPan {
		t.Error("oil for fried fish counts whole")
	}
	// The name alone says that it is for frying.
	more := map[string]Estimate{"ulei pentru prajit": known["ulei"]}
	if f := Of(Dish{Servings: 2, Ingredients: []Ingredient{some("ulei pentru prăjit", 300, "g")}}, more); !f.Ingredients[0].LeftInPan {
		t.Error("oil for frying counts whole")
	}
}

// What an estimate may say. A label may say everything that is here too, and some more.
func TestPossible(t *testing.T) {
	onLabels := map[string]bool{"US cocoa": true, "US cocoa, no fibre": true, "flour, a digit lost": true, "rice as if cooked": true}
	for name, c := range map[string]struct {
		v              Values
		fibre, alcohol float64
		want           bool
	}{
		"flour":               {Values{364, 10, 76, 1, 0.2}, 3, 0, true},
		"oil":                 {Values{900, 0, 0, 100, 14}, 0, 0, true},
		"lard":                {Values{902, 0, 0, 100, 40}, 0, 0, true},
		"water":               {Values{}, 0, 0, true},
		"bran":                {Values{216, 16, 22, 4, 0.6}, 43, 0, true},
		"psyllium":            {Values{190, 2, 2, 1, 0.2}, 80, 0, true},
		"wine":                {Values{83, 0.1, 2.6, 0, 0}, 0, 10.6, true},
		"spirits, no alcohol": {Values{231, 0, 0, 0, 0}, 0, 0, false},
		"spirits":             {Values{231, 0, 0, 0, 0}, 0, 33, true},
		"kJ":                  {Values{268, 3.3, 4.8, 3.5, 2.3}, 0, 0, false},
		"no calories":         {Values{0, 20, 0, 15, 5}, 0, 0, false},
		"saturated over fat":  {Values{64, 3.3, 4.8, 3.5, 3.6}, 0, 0, false},
		"more than 100 g":     {Values{480, 40, 60, 3, 1}, 0, 0, false},
		"too many calories":   {Values{903, 0, 0, 100, 14}, 0, 0, false},
		"negative":            {Values{64, -1, 5, 5, 2}, 0, 0, false},
		"negative fibre":      {Values{64, 3, 5, 3.5, 2}, -1, 0, false},
		"baking powder":       {Values{53, 0, 27.7, 0, 0}, 0.2, 0, true},
		"erythritol":          {Values{0, 0, 100, 0, 0}, 0, 0, true},
		"sweetener":           {Values{240, 0, 99, 0, 0}, 0, 0, true},
		"US cocoa":            {Values{228, 19.6, 57.9, 13.7, 8.1}, 33, 0, false},
		"US cocoa, no fibre":  {Values{228, 19.6, 57.9, 13.7, 8.1}, 0, 0, false},
		"flour, a digit lost": {Values{36, 10, 76, 1, 0.2}, 3, 0, false},
		"rice as if cooked":   {Values{130, 7, 78, 0.6, 0.1}, 1, 0, false},
		"starch":              {Values{0, 0.3, 90, 0.1, 0}, 0, 0, true}, // can't be told from a sweetener
		"1 g of others":       {Values{0, 0.5, 90, 0.5, 0}, 0, 0, false},
		"cocoa in kJ":         {Values{954, 19.6, 57.9, 13.7, 8.1}, 33, 0, false},
		"baking powder in kJ": {Values{222, 0, 27.7, 0, 0}, 0, 0, false},
		"fat without its own": {Values{300, 0, 0, 80, 10}, 0, 0, false},
		"too much fibre":      {Values{190, 2, 2, 1, 0.2}, 103, 0, false},
		"endless":             {Values{0, 0, math.Inf(1), 0, 0}, 0, 0, false},
		"not a number":        {Values{math.NaN(), 0, 0, 0, 0}, 0, 0, false},
	} {
		if got := Possible(c.v, c.fibre, c.alcohol); got != c.want {
			t.Errorf("%s: %v", name, got)
		}
		l := Label{Kcal: &c.v.Kcal, Protein: &c.v.Protein, Carbs: &c.v.Carbs, Fat: &c.v.Fat, Saturated: &c.v.Saturated, Fibre: &c.fibre, Alcohol: &c.alcohol}
		if _, _, got := l.values(nil); got != (c.want || onLabels[name] || name == "1 g of others") {
			t.Errorf("%s, on a label: %v", name, got)
		}
	}
}

func TestPossibleWeights(t *testing.T) {
	w := Weights{Ml: ptr(1030.0), Piece: ptr(60.0), Clove: ptr(0.0), Slice: ptr(501.0), Bunch: nil}.Possible()
	if w.Ml != nil || w.Piece == nil || *w.Piece != 60 || w.Clove != nil || w.Slice != nil || w.Bunch != nil {
		t.Errorf("got %+v", w)
	}
	w = Weights{Ml: ptr(0.2), Piece: ptr(5000.0), Clove: ptr(50.0), Slice: ptr(1.0), Bunch: ptr(3.0)}.Possible()
	if w.Ml == nil || w.Piece == nil || w.Clove == nil || w.Slice == nil || w.Bunch == nil {
		t.Errorf("the limits themselves: %+v", w)
	}
}

func TestWeightsToAskFor(t *testing.T) {
	perMl := *milk
	for name, c := range map[string]struct {
		in         Ingredient
		all, later string // when it is new, and when it is known without them
	}{
		"grams":            {some("faina", 1, "kg"), "", ""},
		"a pinch":          {some("faina", 1, "pinch"), "", ""},
		"to taste":         {Ingredient{Name: "faina"}, "", ""},
		"a piece":          {some("faina", 1, "pc"), "pc", "pc"},
		"known already":    {some("faina", 1, "tbsp"), "ml", ""},
		"a spoon":          {some("ceapa", 1, "tsp"), "ml", "ml"},
		"asked before":     {some("ceapa", 1, "slice"), "slice", ""},
		"a can":            {some("ceapa", 1, "can"), "", ""},
		"far too many":     {some("ceapa", 1e7, "pc"), "pc", ""},
		"a label in ml":    {some("ceapa", 1, "ml").with(&perMl), "ml", ""},
		"a label by g":     {some("ceapa", 1, "g").with(&perMl), "ml", "ml"},
		"a label by pc":    {some("ceapa", 1, "pc").with(&perMl), "pc ml", "pc ml"},
		"half of it known": {some("usturoi", 1, "pc").with(&perMl), "pc ml", "ml"},
		"no good answer":   {some("ceva", 1, "pc"), "pc", ""},
		"nobody asked it":  {some("altceva", 1, "pc"), "pc", ""},
	} {
		estimates := map[string]Estimate{"faina": known["faina"], "usturoi": known["usturoi"], "ceva": {}, "ceapa": {Per100: known["faina"].Per100, Edible: 90, Asked: []string{"slice"}}}
		if got := strings.Join(c.in.Weights(), " "); got != c.all {
			t.Errorf("%s: %q, want %q", name, got, c.all)
		}
		if got := strings.Join(c.in.NeedsWeights(estimates), " "); got != c.later {
			t.Errorf("%s, later: %q, want %q", name, got, c.later)
		}
	}
}

func TestReadLabel(t *testing.T) {
	for stored, want := range map[string]bool{
		`{"source": "open_food_facts", "per": "100g", "kcal": 64, "newer": {}}`: true,
		`{"source": "label", "per": "100ml"}`:                                   true,
		`{"source": "estimate", "per": "100g", "kcal": 64}`:                     false,
		`{"source": "label", "per": "serving", "kcal": 64}`:                     false,
		`{"source": "label", "per": "100g", "kcal": "64"}`:                      false,
		`{"kcal": 64}`: false, `null`: false, `[]`: false, ``: false,
	} {
		if got := ReadLabel(json.RawMessage(stored)); (got != nil) != want {
			t.Errorf("%s: %+v", stored, got)
		}
	}
}
