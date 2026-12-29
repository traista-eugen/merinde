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
}

// PlannedMeal is one meal of the plan: a saved recipe or a new one.
type PlannedMeal struct {
	Date  string
	Meal  string
	Saved *SavedRecipe
	New   *Recipe
	// UsesPantry is the pantry food it uses.
	UsesPantry []PantryItem
	// Conflicts: with any, the meal must not be saved.
	Conflicts []allergy.Conflict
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
	Name: "meal-plan", Effort: ai.Medium, System: planSystem, Schema: planSchema(),
	// A full week of new recipes runs to about 17,000 tokens plus thinking.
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
	return ai.Object(
		ai.Prop("days", ai.Array(ai.Object(
			ai.Prop("date", ai.Date()),
			ai.Prop("meals", ai.Array(ai.AnyOf(
				meal(ai.Prop("saved_recipe_ref", ai.Pattern("^r[0-9]+$"))),
				meal(ai.Prop("recipe", recipeSchema(ai.Prop("title", titleSchema), ai.Prop("cover", coverSchema)))),
			), 1, len(Meals))),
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
	list("Plan these meals:", days)
	parts = append(parts, "Servings per meal: "+strconv.Itoa(in.Servings))
	for _, m := range in.Planned {
		line := "- " + weekday(m.Date) + " " + m.Date + " " + m.Meal + ": " + m.Title
		if len(m.Ingredients) > 0 {
			line += " (" + strings.Join(m.Ingredients, ", ") + ")"
		}
		planned = append(planned, line)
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
	parts = append(parts, eatersText(in.Eaters), pantry)

	recipes := slices.Clone(in.Saved)
	slices.SortStableFunc(recipes, func(a, b SavedRecipe) int {
		switch {
		case a.Favourite == b.Favourite:
			return 0
		case a.Favourite:
			return -1
		}
		return 1
	})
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
		saved = append(saved, fmt.Sprintf("[%s] %s%s: %s", ref, recipe.Title, favourite, strings.Join(names, ", ")))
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

type modelMeal struct {
	Meal       string   `json:"meal"`
	UsesPantry []string `json:"uses_pantry"`
	SavedRef   *string  `json:"saved_recipe_ref"`
	Recipe     *struct {
		Title string `json:"title"`
		Cover int    `json:"cover"`
		modelContent
	} `json:"recipe"`
}

// Run plans the meals.
func (in Plan) Run(ctx context.Context, g *ai.Gateway) (Planned, error) {
	call, pantryRefs, savedRefs, err := in.prompt()
	if err != nil {
		return Planned{}, err
	}
	result, err := ai.Run[struct {
		Days []struct {
			Date  string      `json:"date"`
			Meals []modelMeal `json:"meals"`
		} `json:"days"`
		Missing []Missing `json:"missing"`
	}](ctx, g, planTask, call)
	if err != nil {
		return Planned{}, err
	}
	find := func(date, meal string) *modelMeal {
		for _, day := range result.Data.Days {
			if day.Date != date {
				continue
			}
			for i := range day.Meals {
				if day.Meals[i].Meal == meal {
					return &day.Meals[i]
				}
			}
			return nil
		}
		return nil
	}
	checker := allergy.NewChecker(in.Eaters)
	out := Planned{Missing: result.Data.Missing, Unchecked: checker.Check(allergy.Dish{}).Unchecked}
	for _, day := range in.Days {
		for _, name := range day.Meals {
			answer := find(day.Date, name)
			if answer == nil {
				return Planned{}, ai.Invalid("meal-plan: the plan has no %s on %s", name, day.Date)
			}
			meal := PlannedMeal{Date: day.Date, Meal: name}
			for i, ref := range answer.UsesPantry {
				if item, ok := pantryRefs[ref]; ok && !slices.Contains(answer.UsesPantry[:i], ref) {
					meal.UsesPantry = append(meal.UsesPantry, item)
				}
			}
			var dish allergy.Dish
			if answer.SavedRef != nil {
				saved, ok := savedRefs[*answer.SavedRef]
				if !ok {
					return Planned{}, ai.Invalid("meal-plan: %s %s reuses unknown saved recipe %s", day.Date, name, *answer.SavedRef)
				}
				meal.Saved, dish = &saved, saved.Dish
			} else {
				recipe := answer.Recipe
				recipe.settle(pantryRefs, Content{})
				meal.New = &Recipe{Title: recipe.Title, Cover: recipe.Cover, Content: recipe.stored(), Times: recipe.times()}
				dish = recipe.dish()
			}
			meal.Conflicts = checker.Check(dish).Conflicts
			out.Meals = append(out.Meals, meal)
		}
	}
	return out, nil
}
