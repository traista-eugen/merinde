package tasks

import (
	"cmp"
	"context"
	"fmt"
	"math"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// The three recipe tasks: a new recipe (#3), the next version of one (#4) and
// a new variant of one (#5).

// PantryItem is food in the pantry. What is out or used up is never offered.
type PantryItem struct {
	ProductID string
	Name      string
	Quantity  *float64
	Unit      string
	Level     string // have, low, out or ""
	ExpiresOn string // a date or ""
	// Allergens are the product's tags, from its label or a catalogue. They may be worded differently ("en:milk").
	Allergens []string
}

// Ingredient is one as stored in recipe_version.content.
type Ingredient struct {
	Name string `json:"name"`
	// Quantity and Unit are both nil for "to taste".
	Quantity *float64 `json:"quantity"`
	Unit     *string  `json:"unit"`
	// Allergens are EU codes: the model's tags, those the ingredient had
	// before, those of the pantry product, and what its name says.
	Allergens []allergy.Allergen `json:"allergens"`
	// ProductID is the pantry product it uses, if any.
	ProductID *string `json:"product_id"`
}

// Content is recipe_version.content.
type Content struct {
	Servings int `json:"servings"`
	// TotalMinutes is worked out from the step times. In recipes older than those it is the model's guess.
	TotalMinutes int          `json:"total_minutes"`
	Ingredients  []Ingredient `json:"ingredients"`
	Steps        []string     `json:"steps"`
	// Unsure are allergens of an ingredient of the version before that went away without a word. They stay in every
	// later version, and make the check say it can't be sure.
	Unsure []allergy.Allergen `json:"unsure_allergens,omitempty"`
}

// Dish is the content as the allergy check takes it.
func (c Content) Dish() allergy.Dish {
	dish := allergy.Dish{Steps: c.Steps, Unsure: c.Unsure, Ingredients: make([]allergy.Ingredient, len(c.Ingredients))}
	for i, in := range c.Ingredients {
		dish.Ingredients[i] = allergy.Ingredient{Name: in.Name, Allergens: texts(in.Allergens)}
	}
	return dish
}

func texts(allergens []allergy.Allergen) []string {
	out := make([]string, len(allergens))
	for i, a := range allergens {
		out[i] = string(a)
	}
	return out
}

// Recipe is a new recipe: the recipe's own fields and version 1 of its first
// variant.
type Recipe struct {
	Title   string
	Cover   int
	Content Content
	// Times has one for each of the content's steps.
	Times []StepTime
}

// Kitchen is what every recipe task needs to know.
type Kitchen struct {
	Locale    string
	Household string
	// Eaters is everyone eating; their diets and allergies apply. At least one,
	// so the allergy check always has someone to check for.
	Eaters []allergy.Eater
	// Pantry is nil when "Use what's in the pantry" is off.
	Pantry []PantryItem
	// Today is the household's date, for expiry.
	Today string
}

func (k Kitchen) check() error {
	if len(k.Eaters) == 0 {
		return ai.Bad("eaters must list at least one person")
	}
	return checkToday(k.Today)
}

func (k Kitchen) call(parts ...string) ai.Call {
	return ai.Call{Locale: k.Locale, Household: k.Household, Input: ai.Text(strings.Join(parts, "\n\n"))}
}

// CheckServings checks a number of servings.
func CheckServings(n int) error {
	if n < 1 || n > 20 {
		return ai.Bad("servings must be a whole number from 1 to 20")
	}
	return nil
}

// --- What the model returns ---

type modelIngredient struct {
	// FromRef is the ingredient of the version before that this one is. Only asked for in edits and variants.
	FromRef   *string  `json:"from_ref"`
	Name      string   `json:"name"`
	Quantity  *float64 `json:"quantity"`
	Unit      *string  `json:"unit"`
	PantryRef *string  `json:"pantry_ref"`
	Allergens []string `json:"allergens"`
}

type modelContent struct {
	Servings    int               `json:"servings"`
	Ingredients []modelIngredient `json:"ingredients"`
	Steps       []modelStep       `json:"steps"`
	// Removed are the ingredients of the version before that aren't used any more.
	Removed []string `json:"removed"`

	products []*string // of each ingredient
	unsure   []allergy.Allergen
	kept     [][]int // for each ingredient of the version before, which ones it is now
}

// texts are the steps as the cook reads them, and as they are stored and checked for allergens.
func (c modelContent) texts() []string {
	list := make([]string, len(c.Steps))
	for i, step := range c.Steps {
		list[i] = step.Text
	}
	return list
}

// fromSteps are the numbers of the old steps, as the model says it. What makes no sense is sorted out where it is saved,
// next to the texts (private.steps_from in the database).
func (c modelContent) fromSteps() []*int16 {
	list := make([]*int16, len(c.Steps))
	for i, step := range c.Steps {
		if step.FromStep == nil {
			continue
		}
		if n, err := strconv.ParseInt(strings.TrimPrefix(*step.FromStep, "s"), 10, 16); err == nil {
			number := int16(n)
			list[i] = &number
		}
	}
	return list
}

func (c modelContent) times() []StepTime {
	return storedTimes(timesOf(c.Steps), c.texts(), len(c.Ingredients))
}

func (c modelContent) dish() allergy.Dish {
	dish := allergy.Dish{Steps: c.texts(), Unsure: c.unsure, Ingredients: make([]allergy.Ingredient, len(c.Ingredients))}
	for i, in := range c.Ingredients {
		dish.Ingredients[i] = allergy.Ingredient{Name: in.Name, Allergens: in.Allergens}
	}
	return dish
}

// settle finds out what each ingredient is: which pantry product, and which ingredient of the version before. From
// both it gets the allergens they are known to have. The model may leave one out that no word of the name explains
// ("condiment de casă" with celery), and then nobody would be warned.
//
// An ingredient is the one before when the model says so, or by its name, or by its product. Then it has all its tags,
// whatever its new name says. Of one that went away, the tags may go only where nobody can overlook them:
//   - an ingredient that is new or has another name, and shares a word with it, may be it. One that is new gets the tags
//     the old name didn't explain ("amestec de casă" with celery). What it doesn't get is unsure, unless the model
//     says that the old one is removed and the new name that it is without it ("paste" to "paste fără gluten").
//   - if there is none, the allergens are unsure, unless the model says that the ingredient is removed.
func (c *modelContent) settle(refs map[string]PantryItem, before Content) {
	c.products = make([]*string, len(c.Ingredients))
	c.unsure = slices.Clone(before.Unsure)
	c.kept = make([][]int, len(before.Ingredients))
	isNew, sameName := make([]bool, len(c.Ingredients)), make([]bool, len(c.Ingredients))
	add := func(i int, allergens []allergy.Allergen) {
		in := &c.Ingredients[i]
		for _, a := range allergens {
			if !slices.Contains(in.Allergens, string(a)) {
				in.Allergens = append(in.Allergens, string(a))
			}
		}
	}
	for i, in := range c.Ingredients {
		if in.PantryRef != nil { // an unknown one is dropped
			if item, ok := refs[*in.PantryRef]; ok {
				c.products[i] = &item.ProductID
				for _, tag := range item.Allergens {
					add(i, allergy.ForTag(tag))
				}
			}
		}
		pantry := c.products[i]
		isNew[i] = true
		for j, old := range before.Ingredients {
			if !(in.FromRef != nil && *in.FromRef == oldRef(j) || allergy.Normalize(in.Name) == allergy.Normalize(old.Name) ||
				pantry != nil && old.ProductID != nil && *pantry == *old.ProductID) {
				continue
			}
			c.kept[j], isNew[i] = append(c.kept[j], i), false
			sameName[i] = sameName[i] || allergy.Normalize(in.Name) == allergy.Normalize(old.Name)
			add(i, old.Allergens)
			if pantry == nil && old.ProductID != nil {
				c.products[i] = old.ProductID
			}
		}
	}
	unsure := func(a allergy.Allergen) {
		if !slices.Contains(c.unsure, a) {
			c.unsure = append(c.unsure, a)
		}
	}
	for j, old := range before.Ingredients {
		if c.kept[j] != nil {
			continue
		}
		explained := allergy.InName(old.Name)
		removed := slices.Contains(c.Removed, oldRef(j))
		for _, a := range old.Allergens {
			replaced := false
			for i, in := range c.Ingredients {
				if !isNew[i] && sameName[i] || !shareAWord(old.Name, in.Name) {
					continue
				}
				replaced = true
				if isNew[i] && !slices.Contains(explained, a) {
					add(i, []allergy.Allergen{a})
				}
				if !slices.Contains(allergy.Tags(in.Name, c.Ingredients[i].Allergens), a) && !(removed && allergy.IsWithout(in.Name, a)) {
					unsure(a)
				}
			}
			if !replaced && !removed {
				unsure(a)
			}
		}
	}
}

// oldRef is what the prompt calls the ingredient at that place of the version before.
func oldRef(i int) string { return "i" + strconv.Itoa(i+1) }

// shareAWord tells whether two names have a word in common, by its first four letters: "bază de supă", "baza supei".
func shareAWord(a, b string) bool {
	starts := func(name string) (list []string) {
		for word := range strings.FieldsSeq(allergy.Normalize(name)) {
			if letters := []rune(word); len(letters) >= 3 && !saysNothing[word] {
				list = append(list, string(letters[:min(4, len(letters))]))
			}
		}
		return list
	}
	in := starts(b)
	return slices.ContainsFunc(starts(a), func(start string) bool { return slices.Contains(in, start) })
}

// saysNothing are words that two foods share without being the same: "file de somon" and "file de pui", "ulei de susan"
// and "ulei de măsline".
var saysNothing = func() map[string]bool {
	m := map[string]bool{}
	for word := range strings.FieldsSeq(`
		pentru fara din cel cea with without from and the for free
		ulei oil file fillet fillets piept breast pui chicken carne meat pudra powder praf boabe seminte seeds
		proaspat proaspata proaspete fresh dried uscat uscata uscate tocat tocata tocate chopped
		alb alba albe white negru neagra negre black rosu rosie rosii red verde verzi green mic mica mici mare mari
	`) {
		m[word] = true
	}
	return m
}()

// stored turns the settled content into what is saved. What a name says joins the tags.
func (c modelContent) stored() Content {
	total, _ := Schedule(c.times())
	out := Content{
		Servings: c.Servings, TotalMinutes: total, Steps: c.texts(), Unsure: c.unsure, Ingredients: make([]Ingredient, len(c.Ingredients)),
	}
	for i, in := range c.Ingredients {
		out.Ingredients[i] = Ingredient{
			Name: in.Name, Quantity: in.Quantity, Unit: in.Unit, ProductID: c.products[i],
			Allergens: allergy.Tags(in.Name, in.Allergens),
		}
	}
	return out
}

// recipeSchema is the recipe content after some more fields.
func recipeSchema(extra ...ai.Property) *ai.Schema {
	return ai.Object(append(extra, contentFields(nil)...)...)
}

// nextSchema is recipeSchema for a recipe made from another. It says what became of each ingredient of that one.
func nextSchema(extra ...ai.Property) *ai.Schema { return nextSchemaWith(nil, extra...) }

func nextSchemaWith(ofStep []ai.Property, extra ...ai.Property) *ai.Schema {
	ref := ai.Pattern("^i[0-9]+$")
	return ai.Object(slices.Concat(extra, contentFields(ofStep, ai.Prop("from_ref", ref.OrNull())), []ai.Property{ai.Prop("removed", ai.Array(ref, 0, 0))})...)
}

func contentFields(ofStep []ai.Property, ofIngredient ...ai.Property) []ai.Property {
	return []ai.Property{
		ai.Prop("servings", ai.Integer(1, 20)),
		ai.Prop("ingredients", ai.Array(ai.Object(append(ofIngredient,
			ai.Prop("name", ai.String(1, 80)),
			ai.Prop("quantity", ai.Amount().OrNull()),
			ai.Prop("unit", ai.Enum("g", "kg", "ml", "l", "pc", "tsp", "tbsp", "cup", "pinch", "bunch", "clove", "slice").OrNull()),
			ai.Prop("pantry_ref", ai.Pattern("^p[0-9]+$").OrNull()),
			ai.Prop("allergens", ai.Array(ai.Enum(allergy.All...), 0, 0)),
		)...), 1, 40)),
		ai.Prop("steps", ai.Array(ai.Object(slices.Concat(ofStep, []ai.Property{ai.Prop("text", ai.String(1, 400))}, timeFields())...), 1, 15)),
	}
}

var (
	titleSchema = ai.String(1, 80)
	coverSchema = ai.Integer(1, 6)
	noteSchema  = ai.String(1, 160)

	generateTask = ai.Task{
		Name: "recipe-generate", Effort: ai.Low, System: generateSystem,
		MaxTokens: 14_000, // up to 8,800 were measured at medium effort, and the 120 s end at about 16,000
		Schema:    recipeSchema(ai.Prop("title", titleSchema), ai.Prop("cover", coverSchema)),
	}
	editTask = ai.Task{
		Name: "recipe-edit", Effort: ai.Low, MaxTokens: 8_000, System: editSystem,
		Schema: nextSchemaWith([]ai.Property{ai.Prop("from_step", ai.Pattern("^s[0-9]+$").OrNull())}, ai.Prop("change_note", noteSchema)),
	}
	variantTask = ai.Task{
		Name: "recipe-variant", Effort: ai.Low, MaxTokens: 8_000, System: variantSystem,
		Schema: nextSchema(ai.Prop("variant_name", ai.String(1, 40)), ai.Prop("change_note", noteSchema)),
	}
)

// --- The prompt ---

// maxPantryItems keeps prompts bounded; what expires soonest comes first.
const maxPantryItems = 100

// pantryText is the pantry, soonest expiry first, and what each [p…]
// reference stands for. Food past its date is left out, also when the date is
// an estimate: the app calls that expired too.
func pantryText(pantry []PantryItem, today string) (string, map[string]PantryItem) {
	refs := map[string]PantryItem{}
	var items []PantryItem
	for _, item := range pantry {
		// Food that was used up stays as a row with a quantity of 0.
		if item.Level != "out" && (item.Quantity == nil || *item.Quantity > 0) && (item.ExpiresOn == "" || item.ExpiresOn >= today) {
			items = append(items, item)
		}
	}
	slices.SortStableFunc(items, func(a, b PantryItem) int {
		return cmp.Compare(cmp.Or(a.ExpiresOn, "9999-12-31"), cmp.Or(b.ExpiresOn, "9999-12-31"))
	})
	items = items[:min(len(items), maxPantryItems)]
	if len(items) == 0 {
		return "Pantry: not used.", refs
	}
	var b strings.Builder
	fmt.Fprintf(&b, "Pantry, soonest expiry first (today is %s):", today)
	for i, item := range items {
		ref := "p" + strconv.Itoa(i+1)
		refs[ref] = item
		amount := cmp.Or(item.Level, "some")
		if item.Quantity != nil && item.Unit != "" {
			amount = strconv.FormatFloat(*item.Quantity, 'f', -1, 64) + " " + item.Unit
		}
		fmt.Fprintf(&b, "\n[%s] %s: %s", ref, item.Name, amount)
		if item.ExpiresOn != "" {
			b.WriteString(", " + expiryText(item.ExpiresOn, today))
		}
		if allergens := allergy.Tags("", item.Allergens); len(allergens) > 0 {
			b.WriteString(", contains " + strings.Join(texts(allergens), ", "))
		}
	}
	return b.String(), refs
}

func expiryText(expiresOn, today string) string {
	a, errA := time.Parse(time.DateOnly, today)
	b, errB := time.Parse(time.DateOnly, expiresOn)
	if errA != nil || errB != nil {
		return "expires " + expiresOn
	}
	switch days := int(math.Round(b.Sub(a).Hours() / 24)); {
	case days == 0:
		return "expires " + expiresOn + " (today)"
	case days == 1:
		return "expires " + expiresOn + " (in 1 day)"
	default:
		return fmt.Sprintf("expires %s (in %d days)", expiresOn, days)
	}
}

// dietRules says what a diet means where the name alone leaves too much open.
// The names are the app's chips.
var dietRules = []struct{ diet, rule string }{
	{"low saturated fat", "cook with vegetable oil, not butter, lard, palm or coconut fat; lean meat, skinless poultry, fish or legumes, not sausages, bacon or fatty cuts; low-fat dairy, cream and cheese only in small amounts."},
	{"low glycemic index", "legumes, barley, bulgur, buckwheat, brown rice, seeded or multigrain bread and plenty of non-starchy vegetables; not white bread, white rice, juice, or added sugar or honey; potatoes and polenta only in small portions; keep the starchy part small, with protein or fibre next to it, and pasta al dente."},
}

// avoidOf is what these people can't have.
func avoidOf(eaters []allergy.Eater) (avoid []string) {
	add := func(what string) {
		if !slices.Contains(avoid, what) {
			avoid = append(avoid, what)
		}
	}
	for _, eater := range eaters {
		for _, text := range eater.Allergies {
			for _, code := range allergy.For(text) {
				add(string(code))
			}
			// The parts no EU allergen covers go in as typed ("kiwi").
			for _, item := range allergy.Items(text) {
				if item.Unchecked {
					add(item.Text)
				}
			}
		}
	}
	return avoid
}

// eatersText is who is eating, their diets and allergies, what the diets mean
// that need it, and one line of what to avoid.
func eatersText(eaters []allergy.Eater) string {
	var b strings.Builder
	fmt.Fprintf(&b, "Who's eating (%d):", len(eaters))
	for _, eater := range eaters {
		var parts, allergies []string
		if len(eater.Diets) > 0 {
			parts = append(parts, "diets: "+strings.Join(eater.Diets, ", "))
		}
		for _, text := range eater.Allergies {
			if len(allergy.Items(text)) == 0 {
				continue
			}
			codes := texts(allergy.For(text))
			if len(codes) > 0 && strings.Join(codes, ",") != allergy.Normalize(text) {
				text += " (" + strings.Join(codes, ", ") + ")"
			}
			allergies = append(allergies, text)
		}
		if allergies != nil {
			parts = append(parts, "allergic to: "+strings.Join(allergies, ", "))
		}
		fmt.Fprintf(&b, "\n- %s: %s", eater.Name, cmp.Or(strings.Join(parts, "; "), "no diets or allergies"))
	}
	explained := false
	for _, r := range dietRules {
		if slices.ContainsFunc(eaters, func(e allergy.Eater) bool { return slices.Contains(e.Diets, r.diet) }) {
			fmt.Fprintf(&b, "\n%s means: %s", r.diet, r.rule)
			explained = true
		}
	}
	if explained {
		b.WriteString("\nThese only narrow the choice: never use a food they name if anyone's other diet or allergy rules it out.")
	}
	if avoid := avoidOf(eaters); avoid != nil {
		fmt.Fprintf(&b, "\nNever use anything containing: %s.", strings.Join(avoid, ", "))
	}
	return b.String()
}

// contentText is the current version for the edit and variant prompts, with
// the allergens it is known to have and a reference for each ingredient. With
// step times, the steps look like those of the answer. What a step uses is left
// out: those are places in this list of ingredients, and the answer has its own.
// stepRefs gives the steps references too, for a prompt that asks for them.
func contentText(c Content, times []StepTime, stepRefs bool) string {
	total := c.TotalMinutes
	if len(times) > 0 {
		total, _ = Schedule(times)
	}
	type ingredient struct {
		Ref       string             `json:"ref"`
		Name      string             `json:"name"`
		Quantity  *float64           `json:"quantity"`
		Unit      *string            `json:"unit"`
		Allergens []allergy.Allergen `json:"allergens,omitempty"`
	}
	ingredients := make([]ingredient, len(c.Ingredients))
	for i, in := range c.Ingredients {
		ingredients[i] = ingredient{oldRef(i), in.Name, in.Quantity, in.Unit, in.Allergens}
	}
	return compact(struct {
		Servings     int          `json:"servings"`
		TotalMinutes int          `json:"total_minutes"`
		Ingredients  []ingredient `json:"ingredients"`
		Steps        any          `json:"steps"`
	}{c.Servings, total, ingredients, stepsForPrompt(c.Steps, times, stepRefs)})
}

func stepsForPrompt(texts []string, times []StepTime, refs bool) any {
	ref := func(i int) string {
		if !refs {
			return ""
		}
		return "s" + strconv.Itoa(i+1)
	}
	if len(times) != len(texts) {
		if !refs {
			return texts
		}
		type step struct {
			Ref  string `json:"ref"`
			Text string `json:"text"`
		}
		list := make([]step, len(texts))
		for i, text := range texts {
			list[i] = step{ref(i), text}
		}
		return list
	}
	type step struct {
		Ref         string `json:"ref,omitempty"`
		Text        string `json:"text"`
		Name        string `json:"name"`
		Minutes     int    `json:"minutes"`
		HandsOff    bool   `json:"hands_off"`
		During      *int   `json:"during"`
		CookThrough bool   `json:"cook_through"`
	}
	list := make([]step, len(texts))
	for i, t := range times {
		list[i] = step{ref(i), texts[i], t.Name, t.Minutes, t.HandsOff, t.During, t.CookThrough}
	}
	return list
}

// --- The tasks ---

// Generate is what a new recipe is asked with.
type Generate struct {
	Kitchen
	// Request is what the cook typed, e.g. "quick dinner, high protein".
	Request  string
	Servings int
	// Size is how filling a serving should be, or "": see Plan.Sizes.
	Size string
}

// Generated is a new recipe. With conflicts, it must not be saved.
type Generated struct {
	Recipe  Recipe
	Allergy allergy.Result
}

func (in Generate) prompt() (ai.Call, map[string]PantryItem, error) {
	request, err := requestText(in.Request, "request")
	if err != nil {
		return ai.Call{}, nil, err
	}
	if err := cmp.Or(CheckServings(in.Servings), in.check()); err != nil {
		return ai.Call{}, nil, err
	}
	pantry, refs := pantryText(in.Pantry, in.Today)
	parts := []string{"Request: " + request, "Servings: " + strconv.Itoa(in.Servings)}
	if in.Size != "" {
		parts = append(parts, sizeText(in.Size))
	}
	return in.call(append(parts, eatersText(in.Eaters), pantry)...), refs, nil
}

// modelRecipe is a new recipe.
type modelRecipe struct {
	Title string `json:"title"`
	Cover int    `json:"cover"`
	modelContent
}

func (r *modelRecipe) recipe(pantry map[string]PantryItem) *Recipe {
	r.settle(pantry, Content{})
	return &Recipe{Title: r.Title, Cover: r.Cover, Content: r.stored(), Times: r.times()}
}

// Run writes the recipe.
func (in Generate) Run(ctx context.Context, g *ai.Gateway) (Generated, error) {
	call, refs, err := in.prompt()
	if err != nil {
		return Generated{}, err
	}
	result, err := ai.Run[modelRecipe](ctx, g, generateTask, call)
	if err != nil {
		return Generated{}, err
	}
	out := result.Data
	made := out.recipe(refs)
	return Generated{Recipe: *made, Allergy: allergy.Check(out.dish(), in.Eaters)}, nil
}

// Source is a variant at its latest version, to work from.
type Source struct {
	Title       string
	VariantName string
	Content     Content
	// Times is nil for a version that has none yet.
	Times []StepTime
}

func (s Source) text(stepRefs bool) string {
	return "Recipe: " + s.Title + ` (variant "` + s.VariantName + "\")\n\nCurrent version: " + contentText(s.Content, s.Times, stepRefs)
}

// Edit is what a change to a recipe is asked with.
type Edit struct {
	Kitchen
	Recipe Source
	// Change is what the cook typed, e.g. "less salt" or "no oven".
	Change string
}

// Edited is the variant's next version. With conflicts, it must not be saved.
type Edited struct {
	Content Content
	Times   []StepTime
	// FromSteps says for each step which one of the version before it was, from 1, or nil. Not checked yet.
	FromSteps  []*int16
	ChangeNote string
	Allergy    allergy.Result
}

func (in Edit) prompt() (ai.Call, map[string]PantryItem, error) {
	change, err := requestText(in.Change, "change")
	if err == nil {
		err = in.check()
	}
	if err != nil {
		return ai.Call{}, nil, err
	}
	pantry, refs := pantryText(in.Pantry, in.Today)
	return in.call(in.Recipe.text(true), "Change: "+change, eatersText(in.Eaters), pantry), refs, nil
}

// Run applies the change.
func (in Edit) Run(ctx context.Context, g *ai.Gateway) (Edited, error) {
	call, refs, err := in.prompt()
	if err != nil {
		return Edited{}, err
	}
	result, err := ai.Run[struct {
		ChangeNote string `json:"change_note"`
		modelContent
	}](ctx, g, editTask, call)
	if err != nil {
		return Edited{}, err
	}
	out := result.Data
	out.settle(refs, in.Recipe.Content)
	return Edited{
		Content: out.stored(), Times: out.times(), FromSteps: out.fromSteps(), ChangeNote: out.ChangeNote,
		Allergy: allergy.Check(out.dish(), in.Eaters),
	}, nil
}

// Vary is what a new variant is asked with.
type Vary struct {
	Kitchen
	// Recipe is the variant the cook is on. It stays as it is.
	Recipe Source
	// Request is what should differ, e.g. "no eggs". May be "" when Missing
	// has something.
	Request string
	// Missing are ingredients to do without.
	Missing []string
	// Beside is set when both are eaten at the same meal.
	Beside *Beside
}

// modelVariant is a recipe made from another.
type modelVariant struct {
	VariantName string `json:"variant_name"`
	ChangeNote  string `json:"change_note"`
	modelContent
}

// Variant is version 1 of a new variant. With conflicts, it must not be saved.
type Variant struct {
	Name string
	// ChangeNote says how it differs from the source.
	ChangeNote string
	Content    Content
	Times      []StepTime
	Allergy    allergy.Result

	made *modelVariant         // what it was read from
	refs map[string]PantryItem // the pantry it refers to
}

// from is the variant when it is made from that recipe.
func (v *modelVariant) from(before Content, refs map[string]PantryItem, eaters []allergy.Eater) Variant {
	v.settle(refs, before)
	return Variant{
		Name: v.VariantName, ChangeNote: v.ChangeNote, Content: v.stored(), Times: v.times(),
		Allergy: allergy.Check(v.dish(), eaters), made: v, refs: refs,
	}
}

func (in Vary) prompt() (ai.Call, map[string]PantryItem, error) {
	var wanted []string
	if strings.TrimSpace(in.Request) != "" {
		request, err := requestText(in.Request, "request")
		if err != nil {
			return ai.Call{}, nil, err
		}
		wanted = append(wanted, "Wanted: "+request)
	}
	missing := slices.DeleteFunc(slices.Clone(in.Missing), func(m string) bool { return strings.TrimSpace(m) == "" })
	if len(missing) > 0 {
		wanted = append(wanted, "Without: "+strings.Join(missing, ", ")+". Replace them or leave them out.")
	}
	if wanted == nil {
		return ai.Call{}, nil, ai.Bad("request is required")
	}
	if err := in.check(); err != nil {
		return ai.Call{}, nil, err
	}
	pantry, refs := pantryText(in.Pantry, in.Today)
	parts := []string{in.Recipe.text(false), strings.Join(wanted, "\n")}
	if in.Beside != nil {
		parts = append(parts, in.Beside.text())
	}
	return in.call(append(parts, eatersText(in.Eaters), pantry)...), refs, nil
}

// Run writes the variant.
func (in Vary) Run(ctx context.Context, g *ai.Gateway) (Variant, error) {
	call, refs, err := in.prompt()
	if err != nil {
		return Variant{}, err
	}
	result, err := ai.Run[modelVariant](ctx, g, variantTask, call)
	if err != nil {
		return Variant{}, err
	}
	return result.Data.from(in.Recipe.Content, refs, in.Eaters), nil
}
