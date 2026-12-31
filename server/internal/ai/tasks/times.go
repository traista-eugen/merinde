package tasks

import (
	"context"
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// Step times (#110): how long each step takes, whether the cook has to stay with it, and what can be done meanwhile.
// The model gives them with every recipe it writes. For a recipe saved before there were any, Time asks for them alone.

// StepTime is one step as stored in recipe_version.step_times, in the order of the content's steps.
type StepTime struct {
	// Name is what its timer is called, such as "Roast".
	Name    string `json:"name"`
	Minutes int    `json:"minutes"`
	// HandsOff: it runs on its own, in the oven or while it rests.
	HandsOff bool `json:"hands_off"`
	// During is the number of the hands-off step it is done alongside, from 1, or nil.
	During *int `json:"during"`
	// Uses are the numbers of the ingredients it needs, from 1.
	Uses []int `json:"uses"`
	// CookThrough: raw meat, fish or eggs are cooked in it.
	CookThrough bool `json:"cook_through"`
}

// Schedule works out how long a dish takes, and how much of that is work. A step starts when everything before it has
// ended. One that is done during another starts with that one, or when what is already done alongside it has ended.
func Schedule(steps []StepTime) (total, handsOn int) {
	starts := make([]int, len(steps))
	busy := make([]int, len(steps)) // until when something is done alongside this step
	for i, step := range steps {
		start := total
		during := -1
		if step.During != nil && *step.During >= 1 && *step.During <= i {
			during = *step.During - 1
			start = max(starts[during], busy[during])
		}
		end := start + step.Minutes
		starts[i] = start
		if during >= 0 {
			busy[during] = end
		}
		total = max(total, end)
		if !step.HandsOff {
			handsOn += step.Minutes
		}
	}
	return total, handsOn
}

// --- What the model returns ---

type modelTime struct {
	Name        string    `json:"name"`
	Minutes     float64   `json:"minutes"` // like during and uses: any whole number, however large
	HandsOff    bool      `json:"hands_off"`
	During      *float64  `json:"during"`
	Uses        []float64 `json:"uses"`
	CookThrough bool      `json:"cook_through"`
}

type modelStep struct {
	// FromStep is the step of the version before that this one is. Only asked for in edits.
	FromStep *string `json:"from_step"`
	Text     string  `json:"text"`
	modelTime
}

const (
	maxName    = 40      // characters
	maxMinutes = 24 * 60 // for one step
)

// timeFields have no limits: an answer outside them would be thrown away whole. storedTimes keeps to them instead.
func timeFields() []ai.Property {
	return []ai.Property{
		ai.Prop("name", ai.String(0, 0)),
		ai.Prop("minutes", ai.Whole()),
		ai.Prop("hands_off", ai.Bool()),
		ai.Prop("during", ai.Whole().OrNull()),
		ai.Prop("uses", ai.Array(ai.Whole(), 0, 0)),
		ai.Prop("cook_through", ai.Bool()),
	}
}

// storedTimes are the times as they are saved, for the texts of the steps. One wrong value doesn't throw away a whole
// week's plan: names and minutes are brought within their limits, numbers of ingredients that don't exist are dropped,
// and so is a during that can't be. A step may only be
// done during the nearest one before it that isn't itself done during another, and that one must run on its own. With
// looser rules the cook would be in two places at once, and the start would come too late. Without its during the dish
// takes longer on paper, so the start comes earlier.
func storedTimes(steps []modelTime, texts []string, ingredients int) []StepTime {
	list := make([]StepTime, len(steps))
	main := -1 // the nearest step before this one that isn't done during another
	for i, step := range steps {
		uses := []int{}
		for _, n := range step.Uses {
			if n >= 1 && n <= float64(ingredients) && !slices.Contains(uses, int(n)) {
				uses = append(uses, int(n))
			}
		}
		name := tidy(step.Name)
		if name == "" { // a timer needs one
			words := strings.Fields(texts[i])
			name = strings.Join(words[:min(3, len(words))], " ")
		}
		if letters := []rune(name); len(letters) > maxName {
			name = tidy(string(letters[:maxName]))
		}
		minutes := int(min(max(step.Minutes, 1), maxMinutes))
		list[i] = StepTime{name, minutes, step.HandsOff, nil, uses, step.CookThrough}
		if main >= 0 && list[main].HandsOff && step.During != nil && *step.During == float64(main+1) {
			during := main + 1
			list[i].During = &during
		} else {
			main = i
		}
	}
	return list
}

func timesOf(steps []modelStep) []modelTime {
	list := make([]modelTime, len(steps))
	for i, step := range steps {
		list[i] = step.modelTime
	}
	return list
}

// --- Times for a saved recipe ---

// timesTask asks for exactly as many times as the recipe has steps.
func timesTask(steps int) ai.Task {
	return ai.Task{
		Name: "recipe-times", Effort: ai.Low, MaxTokens: 4_000, System: timesSystem,
		Schema: ai.Object(ai.Prop("steps", ai.Array(ai.Object(timeFields()...), steps, steps))),
	}
}

// Time asks for the times of a recipe that has none. The recipe itself stays as it is.
type Time struct {
	Locale    string
	Household string
	Recipe    Source
}

func (in Time) prompt() ai.Call {
	c := in.Recipe.Content
	var b strings.Builder
	fmt.Fprintf(&b, "Recipe: %s\nServings: %d", in.Recipe.Title, c.Servings)
	if c.TotalMinutes > 0 {
		fmt.Fprintf(&b, "\nTotal so far, which may leave out marinating or resting: %d minutes", c.TotalMinutes)
	}
	b.WriteString("\n\nIngredients:")
	for i, ingredient := range c.Ingredients {
		fmt.Fprintf(&b, "\n%d. %s", i+1, ingredient.Name)
		if ingredient.Quantity != nil && ingredient.Unit != nil {
			b.WriteString(", " + strconv.FormatFloat(*ingredient.Quantity, 'f', -1, 64) + " " + *ingredient.Unit)
		}
	}
	b.WriteString("\n\nSteps:")
	for i, step := range c.Steps {
		fmt.Fprintf(&b, "\n%d. %s", i+1, step)
	}
	return ai.Call{Locale: in.Locale, Household: in.Household, Input: ai.Text(b.String())}
}

// Run gives one time per step.
func (in Time) Run(ctx context.Context, g *ai.Gateway) ([]StepTime, error) {
	steps := len(in.Recipe.Content.Steps)
	if steps == 0 {
		return nil, ai.Bad("The recipe has no steps")
	}
	result, err := ai.Run[struct {
		Steps []modelTime `json:"steps"`
	}](ctx, g, timesTask(steps), in.prompt())
	if err != nil {
		return nil, err
	}
	return storedTimes(result.Data.Steps, in.Recipe.Content.Steps, len(in.Recipe.Content.Ingredients)), nil
}
