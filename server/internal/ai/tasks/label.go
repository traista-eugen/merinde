package tasks

import (
	"context"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// Reading a label: a photo of a package becomes its expiry date (#18) and,
// when wanted, the nutrition table per 100 g or ml, for when Open Food Facts
// doesn't know a product (#24).

const (
	maxLabelPhotos = 3
	// The review screen asks "This date has passed. Use it anyway?" for recent
	// ones.
	expiryPastDays   = 366
	expiryFutureDays = 10 * 365
	maxKcal          = 950
)

// ReadLabel is what a label is read with.
type ReadLabel struct {
	Locale    string
	Household string
	// Photos are JPEG, PNG or WebP.
	Photos []ai.Part
	// Today is the user's local date, to refuse dates that can't be right.
	Today string
	// Focus is what to read: "expiry", "nutrition", or "both" or "" for both.
	Focus string
}

// Label is what a label says. What wasn't read or can't be right is nil.
type Label struct {
	Expiry    *Expiry    `json:"expiry"`
	Nutrition *Nutrition `json:"nutrition"`
}

// Expiry is the date until which the food can be eaten.
type Expiry struct {
	// ExpiresOn is the last day of the month when only a month is printed.
	ExpiresOn string `json:"expires_on"`
	// Kind: "use_by" is a safety date, "best_before" a quality date.
	Kind string `json:"kind"`
	// RawText is the date as printed: "EXP 14.11.2026".
	RawText string `json:"raw_text"`
}

// Nutrition is per 100 g, or 100 ml for drinks, as product.nutrition has it.
type Nutrition struct {
	Per     string   `json:"per"`
	Kcal    *float64 `json:"kcal"`
	Fat     *float64 `json:"fat"`
	Carbs   *float64 `json:"carbs"`
	Sugars  *float64 `json:"sugars"`
	Protein *float64 `json:"protein"`
	Salt    *float64 `json:"salt"`
}

var labelTask = ai.Task{
	Name: "label-read", Effort: ai.Low, System: labelSystem,
	MaxTokens: 3000, // thinking shares it; an answer is about 400
	Schema: ai.Object(
		ai.Prop("expiry", ai.Object(
			ai.Prop("expires_on", ai.Date().Describe("YYYY-MM-DD; the last day of the month if only a month is printed.")),
			ai.Prop("kind", ai.Enum("use_by", "best_before", "unknown")),
			ai.Prop("raw_text", ai.String(1, 60)),
		).OrNull().Describe("Null when no expiry date is legible.")),
		ai.Prop("nutrition", ai.Object(
			ai.Prop("per", ai.Enum("100g", "100ml")),
			ai.Prop("kcal", ai.Amount().OrNull().Describe("Energy in kcal per 100 g or 100 ml.")),
			ai.Prop("fat", ai.Amount().OrNull().Describe("Total fat, g.")),
			ai.Prop("carbs", ai.Amount().OrNull().Describe("Total carbohydrates, g.")),
			ai.Prop("sugars", ai.Amount().OrNull().Describe("Of which sugars, g.")),
			ai.Prop("protein", ai.Amount().OrNull().Describe("Protein, g.")),
			ai.Prop("salt", ai.Amount().OrNull().Describe("Salt, g.")),
		).OrNull().Describe("Null when no per-100 nutrition table is visible.")),
	),
}

var labelAsk = map[string]string{
	"":          "Read the expiry date and the nutrition table.",
	"both":      "Read the expiry date and the nutrition table.",
	"expiry":    "Read only the expiry date. Set nutrition to null.",
	"nutrition": "Read only the nutrition table. Set expiry to null.",
}

func (in ReadLabel) prompt() (ai.Call, error) {
	if err := checkToday(in.Today); err != nil {
		return ai.Call{}, err
	}
	ask, ok := labelAsk[in.Focus]
	if !ok {
		return ai.Call{}, ai.Bad("focus must be one of both, expiry, nutrition")
	}
	if err := photos(in.Photos, maxLabelPhotos); err != nil {
		return ai.Call{}, err
	}
	return ai.Call{Locale: in.Locale, Household: in.Household, Input: append(ai.Text(ask), in.Photos...)}, nil
}

// Run reads the label.
func (in ReadLabel) Run(ctx context.Context, g *ai.Gateway) (Label, error) {
	call, err := in.prompt()
	if err != nil {
		return Label{}, err
	}
	result, err := ai.Run[Label](ctx, g, labelTask, call)
	if err != nil {
		return Label{}, err
	}
	return believable(result.Data, in.Today, in.Focus), nil
}

// believable keeps only what was asked for and what can be true: an expiry
// date within a year back and ten years ahead, and a nutrition table whose
// numbers can exist per 100 g. A misread column shows up as an impossible
// number, so the whole table goes rather than one wrong value.
func believable(l Label, today, focus string) Label {
	var out Label
	if e := l.Expiry; e != nil && focus != "nutrition" && ai.IsDate(e.ExpiresOn) &&
		e.ExpiresOn >= addDays(today, -expiryPastDays) && e.ExpiresOn <= addDays(today, expiryFutureDays) {
		kept := *e
		kept.RawText = tidy(e.RawText)
		out.Expiry = &kept
	}
	if l.Nutrition != nil && focus != "expiry" {
		out.Nutrition = believableNutrition(*l.Nutrition)
	}
	return out
}

func believableNutrition(n Nutrition) *Nutrition {
	or0 := func(v *float64) float64 {
		if v == nil {
			return 0
		}
		return *v
	}
	any := false
	for _, v := range []*float64{n.Kcal, n.Fat, n.Carbs, n.Sugars, n.Protein, n.Salt} {
		any = any || v != nil
		if or0(v) < 0 {
			return nil
		}
	}
	// No food holds more than 100 g of a nutrient in 100 g, or more than pure
	// fat's 900 kcal or so. A kJ figure read as kcal is the usual way to break
	// this.
	if !any || or0(n.Kcal) > maxKcal ||
		max(or0(n.Fat), or0(n.Carbs), or0(n.Sugars), or0(n.Protein), or0(n.Salt)) > 100 ||
		n.Sugars != nil && n.Carbs != nil && *n.Sugars > *n.Carbs+0.5 ||
		or0(n.Fat)+or0(n.Carbs)+or0(n.Protein) > 100.5 {
		return nil
	}
	round := func(v *float64) *float64 {
		if v == nil {
			return nil
		}
		rounded := roundTo(*v, 2)
		return &rounded
	}
	return &Nutrition{
		Per: n.Per, Kcal: round(n.Kcal), Fat: round(n.Fat), Carbs: round(n.Carbs),
		Sugars: round(n.Sugars), Protein: round(n.Protein), Salt: round(n.Salt),
	}
}
