package tasks

import (
	"cmp"
	"context"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// The meal plan (#11): meals for the chosen days, using the food that expires
// soonest first. Each meal reuses a saved recipe or comes with a new one.

// Meals are the meals of a day, in order.
var Meals = []string{"breakfast", "lunch", "dinner", "snack"}

const (
	maxPlanDays     = 7
	maxSavedRecipes = 50
)

// PlanDay is a day with the meals to plan.
type PlanDay struct {
	Date  string
	Meals []string
}

// SavedRecipe is a variant the plan may reuse.
type SavedRecipe struct {
	VariantID string
	Title     string
	Favourite bool
	Dish      allergy.Dish
	// Source is the same to make a variant from. Only needed for separate food.
	Source Source
}

// FixedMeal is a meal that is in the plan already and stays.
type FixedMeal struct {
	Date  string
	Meal  string
	Title string
	// Ingredients are what it uses, so the new meals don't count on the same
	// food.
	Ingredients []string
}

func (m FixedMeal) text() string {
	line := "- " + weekday(m.Date) + " " + m.Date + " " + m.Meal + ": " + m.Title
	if len(m.Ingredients) > 0 {
		line += " (" + strings.Join(m.Ingredients, ", ") + ")"
	}
	return line
}

// Plan is what a meal plan is asked with.
type Plan struct {
	Kitchen
	// Days are 1 to 7 days, each with the meals to plan.
	Days             []PlanDay
	Servings         int
	Saved            []SavedRecipe
	PreferFavourites bool
	// Planned are meals around the ones to plan.
	Planned []FixedMeal
	// Avoid are dishes that are being replaced, so they don't come back.
	Avoid []string
	// Request is a wish, e.g. "light dinners", or "".
	Request string
	// Separate are the meals at which some eat something else. Then every dish is for its own number of people, not for
	// Servings.
	Separate []SeparateMeal
}

// PlannedMeal is one meal of the plan: its shared dish, and those that some have instead.
type PlannedMeal struct {
	Date string
	Meal string
	PlannedDish
	Own []PlannedDish
	// Failed: a dish is missing, so the meal must not be saved. Only in a plan with separate food, but there also a meal
	// at which everyone eats the same. Slow: because there was no time for it.
	Failed, Slow bool
}

// PlannedDish is a saved recipe, a new one, or the shared dish of the meal changed for others.
type PlannedDish struct {
	Saved   *SavedRecipe
	New     *Recipe
	Changed *Variant
	// UsesPantry is the pantry food it uses.
	UsesPantry []PantryItem
	// Conflicts: with any, the meal must not be saved.
	Conflicts []allergy.Conflict
	// Eaters and Unsuited are only there with separate food. Unsuited: it has conflicts, or an allergen that one of its
	// eaters can't have may be in it.
	Eaters   []allergy.Eater
	Unsuited bool
}

// Missing is something to buy, only in units a shopping list can hold.
type Missing struct {
	Name     string   `json:"name"`
	Quantity *float64 `json:"quantity"`
	Unit     *string  `json:"unit"`
}

// Planned is the plan, in the order of the days and meals asked for.
type Planned struct {
	Meals     []PlannedMeal
	Missing   []Missing
	Unchecked []allergy.Unchecked
}

var planTask = ai.Task{
	Name: "meal-plan", Effort: ai.Low, System: planSystem, Schema: planSchema(),
	// Low effort, as 14 meals took more than the 120 s at medium. They were measured at up to 13,000 tokens.
	MaxTokens: 32_000,
}

func planSchema() *ai.Schema {
	meal := func(kind ai.Property) *ai.Schema {
		return ai.Object(
			ai.Prop("meal", ai.Enum(Meals...)),
			ai.Prop("uses_pantry", ai.Array(ai.Pattern("^p[0-9]+$"), 0, 0)),
			kind,
		)
	}
	return planOf(ai.AnyOf(
		meal(ai.Prop("saved_recipe_ref", ai.Pattern("^r[0-9]+$"))),
		meal(ai.Prop("recipe", recipeSchema(ai.Prop("title", titleSchema), ai.Prop("cover", coverSchema)))),
	), len(Meals))
}

// planOf is a plan with up to so many of these a day.
func planOf(meal *ai.Schema, perDay int) *ai.Schema {
	return ai.Object(
		ai.Prop("days", ai.Array(ai.Object(
			ai.Prop("date", ai.Date()),
			ai.Prop("meals", ai.Array(meal, 1, perDay)),
		), 1, maxPlanDays)),
		ai.Prop("missing", ai.Array(ai.Object(
			ai.Prop("name", ai.String(1, 80)),
			ai.Prop("quantity", ai.Amount().OrNull()),
			ai.Prop("unit", ai.Enum("g", "kg", "ml", "l", "pc").OrNull()),
		), 0, 0)),
	)
}

func (in Plan) check() error {
	if len(in.Days) < 1 || len(in.Days) > maxPlanDays {
		return ai.Bad("days must list 1 to %d days", maxPlanDays)
	}
	seen := map[string]bool{}
	for _, day := range in.Days {
		if !ai.IsDate(day.Date) {
			return ai.Bad("a day must be a date like 2026-10-30")
		}
		if seen[day.Date] {
			return ai.Bad("%s is listed twice", day.Date)
		}
		seen[day.Date] = true
		for i, meal := range day.Meals {
			if !slices.Contains(Meals, meal) || slices.Contains(day.Meals[:i], meal) {
				return ai.Bad("meals must be some of %s, each once a day", strings.Join(Meals, ", "))
			}
		}
		if len(day.Meals) == 0 {
			return ai.Bad("%s has no meals to plan", day.Date)
		}
	}
	return cmp.Or(CheckServings(in.Servings), in.Kitchen.check())
}

func (in Plan) prompt() (call ai.Call, pantryRefs map[string]PantryItem, savedRefs map[string]SavedRecipe, err error) {
	return in.promptFor(nil, nil)
}

// promptFor is the prompt with the groups of a plan with separate food, or without any.
func (in Plan) promptFor(tables []table, groups []*group) (call ai.Call, pantryRefs map[string]PantryItem, savedRefs map[string]SavedRecipe, err error) {
	if err := in.check(); err != nil {
		return call, nil, nil, err
	}
	var parts []string
	list := func(title string, lines []string) {
		if lines != nil {
			parts = append(parts, title+"\n"+strings.Join(lines, "\n"))
		}
	}
	var days, planned []string
	for _, day := range in.Days {
		days = append(days, "- "+weekday(day.Date)+" "+day.Date+": "+strings.Join(day.Meals, ", "))
	}
	if groups == nil {
		list("Plan these meals:", days)
		parts = append(parts, "Servings per meal: "+strconv.Itoa(in.Servings))
	} else {
		var lines []string
		for _, t := range tables {
			lines = append(lines, t.text())
		}
		list("Plan these meals, each dish for its group:", lines)
	}
	for _, m := range in.Planned {
		planned = append(planned, m.text())
	}
	list("Already planned, not to be changed:", planned)
	if len(in.Avoid) > 0 {
		parts = append(parts, "Not wanted: "+strings.Join(in.Avoid, "; "))
	}
	if strings.TrimSpace(in.Request) != "" {
		request, err := requestText(in.Request, "request")
		if err != nil {
			return call, nil, nil, err
		}
		parts = append(parts, "Request: "+request)
	}
	pantry, pantryRefs := pantryText(in.Pantry, in.Today)
	recipes := slices.Clone(in.Saved)
	if groups == nil {
		parts = append(parts, eatersText(in.Eaters), pantry)
	} else {
		parts = append(parts, groupsText(groups), pantry)
	}
	slices.SortStableFunc(recipes, func(a, b SavedRecipe) int {
		switch {
		case a.Favourite == b.Favourite:
			return 0
		case a.Favourite:
			return -1
		}
		return 1
	})
	notFor := make([]string, len(recipes))
	if groups != nil {
		recipes, notFor = offered(recipes, groups)
	}
	savedRefs = map[string]SavedRecipe{}
	var saved []string
	for i, recipe := range recipes[:min(len(recipes), maxSavedRecipes)] {
		ref := "r" + strconv.Itoa(i+1)
		savedRefs[ref] = recipe
		favourite := ""
		if recipe.Favourite {
			favourite = ", favourite"
		}
		names := make([]string, len(recipe.Dish.Ingredients))
		for j, ingredient := range recipe.Dish.Ingredients {
			names[j] = ingredient.Name
		}
		saved = append(saved, fmt.Sprintf("[%s] %s%s: %s", ref, recipe.Title, favourite+notFor[i], strings.Join(names, ", ")))
	}
	switch {
	case saved == nil:
		parts = append(parts, "Saved recipes: none, so write new ones.")
	case in.PreferFavourites:
		list("Saved recipes (prefer favourites):", saved)
	default:
		list("Saved recipes:", saved)
	}
	return in.call(parts...), pantryRefs, savedRefs, nil
}

func weekday(date string) string {
	day, err := time.Parse(time.DateOnly, date)
	if err != nil {
		return ""
	}
	return day.Weekday().String()
}

type modelPlan struct {
	Days []struct {
		Date  string      `json:"date"`
		Meals []modelMeal `json:"meals"`
	} `json:"days"`
	Missing []Missing `json:"missing"`
}

// modelMeal is a meal, or with separate food a dish of one.
type modelMeal struct {
	Meal       string       `json:"meal"`
	Group      string       `json:"group"` // "" without separate food
	UsesPantry []string     `json:"uses_pantry"`
	SavedRef   *string      `json:"saved_recipe_ref"`
	Recipe     *modelRecipe `json:"recipe"`
	// SharedChanged is the new shared dish of the meal for other people, and ChangeSaved what to change when that is a
	// saved one.
	SharedChanged *modelVariant `json:"shared_changed"`
	ChangeSaved   *string       `json:"change_saved"`
}

func (p modelPlan) find(date, meal, group string) *modelMeal {
	for _, day := range p.Days {
		if day.Date != date {
			continue
		}
		for i := range day.Meals {
			if day.Meals[i].Meal == meal && day.Meals[i].Group == group {
				return &day.Meals[i]
			}
		}
		return nil
	}
	return nil
}

// pantry is the food behind its references.
func (m modelMeal) pantry(refs map[string]PantryItem) (list []PantryItem) {
	for i, ref := range m.UsesPantry {
		if item, ok := refs[ref]; ok && !slices.Contains(m.UsesPantry[:i], ref) {
			list = append(list, item)
		}
	}
	return list
}

// Run plans the meals.
func (in Plan) Run(ctx context.Context, g *ai.Gateway) (Planned, error) {
	started := time.Now()
	task := planTask
	var tables []table
	var groups []*group
	if len(in.Separate) > 0 {
		task = separateTask
		var err error
		if tables, groups, err = in.tables(); err != nil {
			return Planned{}, err
		}
	}
	call, pantryRefs, savedRefs, err := in.promptFor(tables, groups)
	if err != nil {
		return Planned{}, err
	}
	result, err := ai.Run[modelPlan](ctx, g, task, call)
	if err != nil {
		return Planned{}, err
	}
	if groups != nil {
		return in.separately(ctx, g, started, tables, result.Data, pantryRefs, savedRefs), nil
	}
	checker := allergy.NewChecker(in.Eaters)
	out := Planned{Missing: result.Data.Missing, Unchecked: checker.Check(allergy.Dish{}).Unchecked}
	for _, day := range in.Days {
		for _, name := range day.Meals {
			answer := result.Data.find(day.Date, name, "")
			if answer == nil {
				return Planned{}, ai.Invalid("meal-plan: the plan has no %s on %s", name, day.Date)
			}
			meal := PlannedMeal{Date: day.Date, Meal: name}
			meal.UsesPantry = answer.pantry(pantryRefs)
			if answer.SavedRef != nil {
				saved, ok := savedRefs[*answer.SavedRef]
				if !ok {
					return Planned{}, ai.Invalid("meal-plan: %s %s reuses unknown saved recipe %s", day.Date, name, *answer.SavedRef)
				}
				meal.Saved = &saved
			} else {
				meal.New = answer.Recipe.recipe(pantryRefs)
			}
			meal.Conflicts = checker.Check(meal.Dish()).Conflicts
			out.Meals = append(out.Meals, meal)
		}
	}
	return out, nil
}
