package tasks

import (
	"cmp"
	"context"
	"errors"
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
	// timeForMeals is what asking for the meals left out needs. With less left it would mostly be paid for nothing.
	timeForMeals = 30 * time.Second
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
	// Sizes are how filling each meal should be: light, medium or hearty. Without a word the prompt says nothing of it.
	// Never add who it is for or a number: it comes from calorie goals, which nobody else may know.
	Sizes map[string]string
}

// PlannedMeal is one meal of the plan: its shared dish, and those that some have instead.
type PlannedMeal struct {
	Date string
	Meal string
	PlannedDish
	Own []PlannedDish
	// Failed: a dish is missing, so the meal must not be saved. Slow: because there was no time for it.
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
	), 0, len(Meals))
}

// planOf is a plan with this many of these a day. An empty day is only allowed where the meals left out are asked for
// again; elsewhere the gateway asks again for the whole plan.
func planOf(meal *ai.Schema, fewest, most int) *ai.Schema {
	return ai.Object(
		ai.Prop("days", ai.Array(ai.Object(
			ai.Prop("date", ai.Date()),
			ai.Prop("meals", ai.Array(meal, fewest, most)),
		), 1, 2*maxPlanDays)), // some models write a day in two pieces, or an empty one: no reason to lose the rest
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
	sized := false
	for _, day := range in.Days {
		meals := make([]string, len(day.Meals))
		for i, meal := range day.Meals {
			meals[i] = meal + sizeNote(in.Sizes[meal])
			sized = sized || in.Sizes[meal] != ""
		}
		days = append(days, "- "+weekday(day.Date)+" "+day.Date+": "+strings.Join(meals, ", "))
	}
	if groups == nil {
		list("Plan these meals:", days)
		parts = append(parts, "Servings per meal: "+strconv.Itoa(in.Servings))
	} else {
		var lines []string
		sized = false
		for _, t := range tables {
			lines = append(lines, t.text())
			sized = sized || slices.ContainsFunc(t.sizes, func(size string) bool { return size != "" })
		}
		list("Plan these meals, each dish for its group:", lines)
	}
	if sized {
		parts = append(parts, "Light, medium or hearty next to a dish or meal is how filling a serving should be. "+sizeRule)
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

// sizeRule goes with every word on how filling a dish should be.
const sizeRule = "Allergies and diets come first, then what was asked for, and only then this. It is only for you: don't mention it in your answer."

// sizeNote is the word after a dish or a meal, if there is one.
func sizeNote(size string) string {
	if size == "" {
		return ""
	}
	return " (" + size + ")"
}

// sizeText is the same for a dish alone.
func sizeText(size string) string {
	return "How filling a serving should be: " + size + ". " + sizeRule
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
		// No answer yet: some models write a day in two pieces.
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
	out := Planned{Missing: result.Data.Missing, Unchecked: allergy.NewChecker(in.Eaters).Check(allergy.Dish{}).Unchecked}
	var lacking []int
	for _, day := range in.Days {
		for _, name := range day.Meals {
			meal := in.read(result.Data, day.Date, name, pantryRefs, savedRefs)
			if meal.Failed {
				lacking = append(lacking, len(out.Meals))
			}
			out.Meals = append(out.Meals, meal)
		}
	}
	err = in.askAgain(ctx, g, started, &out, lacking)
	if !slices.ContainsFunc(out.Meals, func(m PlannedMeal) bool { return !m.Failed }) {
		if err == nil {
			err = ai.Invalid("meal-plan: the plan has none of the meals")
		}
		return Planned{}, err
	}
	return out, nil
}

// read is one meal of the answer. It has Failed when the model left it out, or took a saved recipe that isn't there.
func (in Plan) read(answer modelPlan, date, name string, pantry map[string]PantryItem, saved map[string]SavedRecipe) PlannedMeal {
	meal := PlannedMeal{Date: date, Meal: name}
	made := answer.find(date, name, "")
	switch {
	case made == nil:
		meal.Failed = true
		return meal
	case made.SavedRef != nil:
		recipe, ok := saved[*made.SavedRef]
		if !ok {
			meal.Failed = true
			return meal
		}
		meal.Saved = &recipe
	default:
		meal.New = made.Recipe.recipe(pantry)
	}
	meal.UsesPantry = made.pantry(pantry)
	meal.Conflicts = allergy.NewChecker(in.Eaters).Check(meal.Dish()).Conflicts
	return meal
}

// askAgain asks once more for the meals the model left out, and only for those: the others are paid for and stay, also
// when this fails (#152). The error is only for a plan that has nothing else.
func (in Plan) askAgain(ctx context.Context, g *ai.Gateway, started time.Time, out *Planned, lacking []int) error {
	if len(lacking) == 0 {
		return nil
	}
	g.Log.WarnContext(ctx, "ai: the plan lacks meals", "task", planTask.Name, "lacking", len(lacking), "of", len(out.Meals))
	slow := func() {
		for _, i := range lacking {
			out.Meals[i].Slow = true
		}
	}
	left := g.Limit() - time.Since(started)
	if left < min(timeForMeals, g.Limit()/4) {
		slow()
		return nil
	}
	all := slices.Clone(out.Meals)
	for i := range all { // pantryLeft counts per eater, and nothing for a meal that won't be saved
		all[i].Eaters, all[i].Unsuited = in.Eaters, len(all[i].Conflicts) > 0
	}
	rest := in
	rest.Days, rest.Planned, rest.Pantry = nil, slices.Clone(in.Planned), in.pantryLeft(all)
	for i, meal := range out.Meals {
		if !slices.Contains(lacking, i) {
			// No ingredients: what they use is off the pantry already.
			rest.Planned = append(rest.Planned, FixedMeal{Date: meal.Date, Meal: meal.Meal, Title: meal.Title(0)})
			continue
		}
		if last := len(rest.Days) - 1; last >= 0 && rest.Days[last].Date == meal.Date {
			rest.Days[last].Meals = append(rest.Days[last].Meals, meal.Meal)
		} else {
			rest.Days = append(rest.Days, PlanDay{Date: meal.Date, Meals: []string{meal.Meal}})
		}
	}
	call, pantryRefs, savedRefs, err := rest.prompt()
	var result ai.Result[modelPlan]
	if err == nil {
		result, err = ai.Run[modelPlan](ctx, g.Within(left), planTask, call)
	}
	if err != nil {
		text := "unknown"
		if failure, ok := errors.AsType[*ai.Error](err); ok {
			text = failure.LogText()
			if failure.Code == ai.Timeout {
				slow()
			}
		}
		g.Log.WarnContext(ctx, "ai: the lacking meals failed", "task", planTask.Name, "error", text)
		return err
	}
	for _, i := range lacking {
		out.Meals[i] = in.read(result.Data, out.Meals[i].Date, out.Meals[i].Meal, pantryRefs, savedRefs)
	}
	out.Missing = append(out.Missing, result.Data.Missing...)
	return nil
}
