package tasks

import (
	"context"
	"unicode/utf8"

	"strings"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// Reading a list: a free text ("2 kg cartofi, 6 ouă, nu mai avem lapte")
// becomes pantry items to add (#8) and corrections (#32), or shopping list
// items (#13). The same task serves typed and dictated text.

const (
	maxListText  = 4000
	maxListItems = 60
	// maxEstimate: an estimated expiry further out than this isn't believable.
	maxEstimate = 3 * 365
)

// ReadList is what a list is read with.
type ReadList struct {
	Locale    string
	Household string
	// Text is what the user typed, or what speech-to-text heard.
	Text string
	// Today is the user's local date; estimated expiry dates count from it.
	Today string
	// Shopping: things to buy, where soap is as good an item as milk.
	Shopping bool
}

// ListItem is one food, or one thing to buy.
type ListItem struct {
	Name string `json:"name"`
	// IsFood is false for household goods, which only a shopping list has.
	IsFood bool `json:"is_food"`
	// Action is what happened, as in change_pantry(): add, used, thrown_away,
	// or set for what is left.
	Action string `json:"action"`
	// Quantity and Unit are both nil when the amount is only a rough level.
	Quantity *float64 `json:"quantity"`
	Unit     *string  `json:"unit"`
	// Level (have, low, out) is set only when there is no quantity.
	Level     *string `json:"level"`
	ExpiresOn *string `json:"expires_on"`
	// ExpiryEstimated is true when ExpiresOn is a guess, not a date someone
	// said.
	ExpiryEstimated bool `json:"expiry_estimated"`
}

var pantryTask = ai.Task{
	Name: "pantry-parse", Effort: ai.Low, System: pantrySystem,
	MaxTokens: 6000, // thinking shares it; a short list is about 800
	Schema: ai.Object(ai.Prop("items", ai.Array(ai.Object(
		ai.Prop("name", ai.String(1, 80).Describe("The food's plain name, without amounts.")),
		ai.Prop("is_food", ai.Bool().Describe("True when people eat or drink it.")),
		ai.Prop("action", ai.Enum("add", "used", "thrown_away", "set").Describe(
			"add: it came in or is at home. used: eaten, cooked or finished. thrown_away: wasted. set: this is what is left.")),
		ai.Prop("quantity", ai.Amount().OrNull().Describe("How much, in `unit`. Null when the user gave no number.")),
		ai.Prop("unit", ai.Enum("g", "kg", "ml", "l", "pc").OrNull().Describe("Null when quantity is null.")),
		ai.Prop("level", ai.Enum("have", "low", "out").OrNull().Describe(
			"Rough amount; only when quantity and unit are null, otherwise null.")),
		ai.Prop("expires_on", ai.Date().OrNull().Describe("Stated or estimated expiry date, YYYY-MM-DD.")),
		ai.Prop("expiry_estimated", ai.Bool().Describe(
			"True when expires_on is your estimate, false when the user stated it or it is null.")),
	), 0, maxListItems))),
}

func (in ReadList) prompt() (ai.Call, error) {
	if err := checkToday(in.Today); err != nil {
		return ai.Call{}, err
	}
	text := strings.TrimSpace(in.Text)
	if text == "" {
		return ai.Call{}, ai.Bad("The list is empty")
	}
	if utf8.RuneCountInString(text) > maxListText {
		return ai.Call{}, ai.Bad("The list is too long: at most %d characters", maxListText)
	}
	note := ""
	if in.Shopping {
		note = " The note is a shopping list."
	}
	// A JSON string keeps quotes and line breaks in the text from looking like
	// part of the instructions.
	return ai.Call{Locale: in.Locale, Household: in.Household, Input: ai.Text(
		"Today is " + in.Today + "." + note + "\n\nThe list, as a JSON string:\n" + compact(text),
	)}, nil
}

// Run reads the list.
func (in ReadList) Run(ctx context.Context, g *ai.Gateway) ([]ListItem, error) {
	call, err := in.prompt()
	if err != nil {
		return nil, err
	}
	result, err := ai.Run[struct {
		Items []ListItem `json:"items"`
	}](ctx, g, pantryTask, call)
	if err != nil {
		return nil, err
	}
	return repairList(result.Data.Items, in.Today, in.Shopping), nil
}

// repairList repairs what the schema can't rule out, so the app gets items it
// can store as they are: an amount is either a number with a unit or a level,
// an estimated expiry is in the future, and only a shopping list has things
// that aren't food.
func repairList(items []ListItem, today string, shopping bool) []ListItem {
	latest := addDays(today, maxEstimate)
	repaired := []ListItem{}
	for _, item := range items {
		if item.Name = tidy(item.Name); item.Name == "" || !item.IsFood && !shopping {
			continue
		}
		gone := item.Action == "used" || item.Action == "thrown_away"
		level := func(name string) *string { return &name }
		switch {
		case item.Quantity != nil && *item.Quantity > 0:
			// A number alone means a count ("3 mere").
			if item.Level = nil; item.Unit == nil {
				item.Unit = level("pc")
			}
		case item.Quantity != nil || gone:
			// "0 lapte" means none left; without an amount, all of it is gone.
			item.Quantity, item.Unit, item.Level = nil, nil, level("out")
		default: // a unit alone is no amount
			if item.Unit = nil; item.Level == nil {
				item.Level = level("have")
			}
		}
		if gone || !item.IsFood ||
			item.ExpiresOn != nil && item.ExpiryEstimated && (*item.ExpiresOn < today || *item.ExpiresOn > latest) {
			item.ExpiresOn = nil
		}
		item.ExpiryEstimated = item.ExpiryEstimated && item.ExpiresOn != nil
		repaired = append(repaired, item)
	}
	return repaired
}
