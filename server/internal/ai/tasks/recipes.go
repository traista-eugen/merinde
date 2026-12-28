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
}

// Ingredient is one as stored in recipe_version.content.
type Ingredient struct {
	Name string `json:"name"`
	// Quantity and Unit are both nil for "to taste".
	Quantity *float64 `json:"quantity"`
	Unit     *string  `json:"unit"`
	// Allergens are EU codes: the model's tags, those the ingredient had
	// before, and what its name says.
	Allergens []allergy.Allergen `json:"allergens"`
	// ProductID is the pantry product it uses, if any.
	ProductID *string `json:"product_id"`
}

// Content is recipe_version.content.
type Content struct {
	Servings     int          `json:"servings"`
	TotalMinutes int          `json:"total_minutes"`
	Ingredients  []Ingredient `json:"ingredients"`
	Steps        []string     `json:"steps"`
}

// Dish is the content as the allergy check takes it.
func (c Content) Dish() allergy.Dish {
	dish := allergy.Dish{Steps: c.Steps, Ingredients: make([]allergy.Ingredient, len(c.Ingredients))}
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
	Name      string   `json:"name"`
	Quantity  *float64 `json:"quantity"`
	Unit      *string  `json:"unit"`
	PantryRef *string  `json:"pantry_ref"`
	Allergens []string `json:"allergens"`
}

type modelContent struct {
	Servings     int               `json:"servings"`
	TotalMinutes int               `json:"total_minutes"`
	Ingredients  []modelIngredient `json:"ingredients"`
	Steps        []string          `json:"steps"`
}

func (c modelContent) dish() allergy.Dish {
	dish := allergy.Dish{Steps: c.Steps, Ingredients: make([]allergy.Ingredient, len(c.Ingredients))}
	for i, in := range c.Ingredients {
		dish.Ingredients[i] = allergy.Ingredient{Name: in.Name, Allergens: in.Allergens}
	}
	return dish
}

// keepTags gives an ingredient that was there before, by name, the allergens
// it had: the model may leave out a tag that no word of the name explains
// ("bază pentru supă" with celery), and then nobody would be warned.
func (c modelContent) keepTags(before Content) {
	had := map[string][]allergy.Allergen{}
	for _, in := range before.Ingredients {
		name := allergy.Normalize(in.Name)
		had[name] = append(had[name], in.Allergens...)
	}
	for i, in := range c.Ingredients {
		for _, a := range had[allergy.Normalize(in.Name)] {
			if !slices.Contains(in.Allergens, string(a)) {
				c.Ingredients[i].Allergens = append(c.Ingredients[i].Allergens, string(a))
			}
		}
	}
}

// stored turns the model's content into stored content: pantry references
// become product ids (unknown ones are dropped), product ids carry over from
// the version before by ingredient name, and what a name says joins the tags.
func (c modelContent) stored(refs map[string]PantryItem, before Content) Content {
	products := map[string]*string{}
	for _, in := range before.Ingredients {
		products[allergy.Normalize(in.Name)] = in.ProductID
	}
	out := Content{Servings: c.Servings, TotalMinutes: c.TotalMinutes, Steps: c.Steps, Ingredients: make([]Ingredient, len(c.Ingredients))}
	for i, in := range c.Ingredients {
		product := products[allergy.Normalize(in.Name)]
		if in.PantryRef != nil {
			if item, ok := refs[*in.PantryRef]; ok {
				product = &item.ProductID
			}
		}
		out.Ingredients[i] = Ingredient{
			Name: in.Name, Quantity: in.Quantity, Unit: in.Unit, ProductID: product,
			Allergens: allergy.Tags(in.Name, in.Allergens),
		}
	}
	return out
}

// recipeSchema is the recipe content after some more fields.
func recipeSchema(extra ...ai.Property) *ai.Schema {
	return ai.Object(append(extra,
		ai.Prop("servings", ai.Integer(1, 20)),
		ai.Prop("total_minutes", ai.Integer(1, 1440)),
		ai.Prop("ingredients", ai.Array(ai.Object(
			ai.Prop("name", ai.String(1, 80)),
			ai.Prop("quantity", ai.Amount().OrNull()),
			ai.Prop("unit", ai.Enum("g", "kg", "ml", "l", "pc", "tsp", "tbsp", "cup", "pinch", "bunch", "clove", "slice").OrNull()),
			ai.Prop("pantry_ref", ai.Pattern("^p[0-9]+$").OrNull()),
			ai.Prop("allergens", ai.Array(ai.Enum(allergy.All...), 0, 0)),
		), 1, 40)),
		ai.Prop("steps", ai.Array(ai.String(1, 400), 1, 15)),
	)...)
}

var (
	titleSchema = ai.String(1, 80)
	coverSchema = ai.Integer(1, 6)
	noteSchema  = ai.String(1, 160)

	generateTask = ai.Task{
		Name: "recipe-generate", Effort: ai.Medium, MaxTokens: 8_000, System: generateSystem,
		Schema: recipeSchema(ai.Prop("title", titleSchema), ai.Prop("cover", coverSchema)),
	}
	editTask = ai.Task{
		Name: "recipe-edit", Effort: ai.Low, MaxTokens: 6_000, System: editSystem,
		Schema: recipeSchema(ai.Prop("change_note", noteSchema)),
	}
	variantTask = ai.Task{
		Name: "recipe-variant", Effort: ai.Low, MaxTokens: 6_000, System: variantSystem,
		Schema: recipeSchema(ai.Prop("variant_name", ai.String(1, 40)), ai.Prop("change_note", noteSchema)),
	}
)

// --- The prompt ---

// maxPantryItems keeps prompts bounded; what expires soonest comes first.
const maxPantryItems = 100

// pantryText is the pantry, soonest expiry first, and what each [p…]
// reference stands for.
func pantryText(pantry []PantryItem, today string) (string, map[string]PantryItem) {
	refs := map[string]PantryItem{}
	var items []PantryItem
	for _, item := range pantry {
		// Food that was used up stays as a row with a quantity of 0.
		if item.Level != "out" && (item.Quantity == nil || *item.Quantity > 0) {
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
	case days < 0:
		return "expired " + expiresOn
	case days == 0:
		return "expires " + expiresOn + " (today)"
	case days == 1:
		return "expires " + expiresOn + " (in 1 day)"
	default:
		return fmt.Sprintf("expires %s (in %d days)", expiresOn, days)
	}
}

// eatersText is who is eating, their diets and allergies, and one line of what
// to avoid.
func eatersText(eaters []allergy.Eater) string {
	var avoid []string
	add := func(what string) {
		if !slices.Contains(avoid, what) {
			avoid = append(avoid, what)
		}
	}
	var b strings.Builder
	fmt.Fprintf(&b, "Who's eating (%d):", len(eaters))
	for _, eater := range eaters {
		var parts, allergies []string
		if len(eater.Diets) > 0 {
			parts = append(parts, "diets: "+strings.Join(eater.Diets, ", "))
		}
		for _, text := range eater.Allergies {
			if allergy.Normalize(text) == "" {
				continue
			}
			codes := texts(allergy.For(text))
			for _, code := range codes {
				add(code)
			}
			// The parts no EU allergen covers go in as typed ("kiwi").
			for _, item := range allergy.Items(text) {
				if item.Unchecked {
					add(item.Text)
				}
			}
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
	if avoid != nil {
		fmt.Fprintf(&b, "\nNever use anything containing: %s.", strings.Join(avoid, ", "))
	}
	return b.String()
}

// contentText is the current version for the edit and variant prompts, with
// the allergens it is known to have.
func contentText(c Content) string {
	type ingredient struct {
		Name      string             `json:"name"`
		Quantity  *float64           `json:"quantity"`
		Unit      *string            `json:"unit"`
		Allergens []allergy.Allergen `json:"allergens,omitempty"`
	}
	ingredients := make([]ingredient, len(c.Ingredients))
	for i, in := range c.Ingredients {
		ingredients[i] = ingredient{in.Name, in.Quantity, in.Unit, in.Allergens}
	}
	return compact(struct {
		Servings     int          `json:"servings"`
		TotalMinutes int          `json:"total_minutes"`
		Ingredients  []ingredient `json:"ingredients"`
		Steps        []string     `json:"steps"`
	}{c.Servings, c.TotalMinutes, ingredients, c.Steps})
}

// --- The tasks ---

// Generate is what a new recipe is asked with.
type Generate struct {
	Kitchen
	// Request is what the cook typed, e.g. "quick dinner, high protein".
	Request  string
	Servings int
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
	return in.call("Request: "+request, "Servings: "+strconv.Itoa(in.Servings), eatersText(in.Eaters), pantry), refs, nil
}

// Run writes the recipe.
func (in Generate) Run(ctx context.Context, g *ai.Gateway) (Generated, error) {
	call, refs, err := in.prompt()
	if err != nil {
		return Generated{}, err
	}
	result, err := ai.Run[struct {
		Title string `json:"title"`
		Cover int    `json:"cover"`
		modelContent
	}](ctx, g, generateTask, call)
	if err != nil {
		return Generated{}, err
	}
	out := result.Data
	return Generated{
		Recipe:  Recipe{Title: out.Title, Cover: out.Cover, Content: out.stored(refs, Content{})},
		Allergy: allergy.Check(out.dish(), in.Eaters),
	}, nil
}

// Source is a variant at its latest version, to work from.
type Source struct {
	Title       string
	VariantName string
	Content     Content
}

func (s Source) text() string {
	return "Recipe: " + s.Title + ` (variant "` + s.VariantName + "\")\n\nCurrent version: " + contentText(s.Content)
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
	Content    Content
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
	return in.call(in.Recipe.text(), "Change: "+change, eatersText(in.Eaters), pantry), refs, nil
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
	out.keepTags(in.Recipe.Content)
	return Edited{
		Content: out.stored(refs, in.Recipe.Content), ChangeNote: out.ChangeNote,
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
}

// Variant is version 1 of a new variant. With conflicts, it must not be saved.
type Variant struct {
	Name string
	// ChangeNote says how it differs from the source.
	ChangeNote string
	Content    Content
	Allergy    allergy.Result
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
	return in.call(in.Recipe.text(), strings.Join(wanted, "\n"), eatersText(in.Eaters), pantry), refs, nil
}

// Run writes the variant.
func (in Vary) Run(ctx context.Context, g *ai.Gateway) (Variant, error) {
	call, refs, err := in.prompt()
	if err != nil {
		return Variant{}, err
	}
	result, err := ai.Run[struct {
		VariantName string `json:"variant_name"`
		ChangeNote  string `json:"change_note"`
		modelContent
	}](ctx, g, variantTask, call)
	if err != nil {
		return Variant{}, err
	}
	out := result.Data
	out.keepTags(in.Recipe.Content)
	return Variant{
		Name: out.VariantName, ChangeNote: out.ChangeNote, Content: out.stored(refs, in.Recipe.Content),
		Allergy: allergy.Check(out.dish(), in.Eaters),
	}, nil
}
