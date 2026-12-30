package tasks

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/panics"
)

// Separate food at the same meal (#133): a dish for each group of people who eat together. A plan without any keeps
// its own prompt and schema.

const (
	// MaxDishes is how many a plan can have, over all its meals.
	MaxDishes = 28
	// MaxOwn is how many dishes a meal can have besides the shared one.
	MaxOwn = 2
	// atOnce is how many changes of saved recipes are written at the same time.
	atOnce = 4
	// leastTime is what a change needs. With less left it isn't asked for, as it would be paid for nothing.
	leastTime = 15 * time.Second
)

// SeparateMeal is a meal of the plan at which some eat something else.
type SeparateMeal struct {
	Date string
	Meal string
	// Wish is for the shared dish, on top of the plan's request. May be "".
	Wish string
	// Size is like those of Plan.Sizes, for the shared dish.
	Size string
	Own  []OwnDish
}

// OwnDish is a dish for some of the eaters. The others have the shared one.
type OwnDish struct {
	Eaters []allergy.Eater
	Wish   string
	Size   string
}

// Suits says whether a dish may be planned for these people: nothing in it goes against an allergy, and nobody is
// unsure about one they have.
func Suits(eaters []allergy.Eater) func(allergy.Dish) bool {
	checker := allergy.NewChecker(eaters)
	cantHave := map[allergy.Allergen]bool{}
	for _, e := range eaters {
		for _, text := range e.Allergies {
			for _, a := range allergy.For(text) {
				cantHave[a] = true
			}
		}
	}
	return func(dish allergy.Dish) bool {
		return len(checker.Check(dish).Conflicts) == 0 &&
			!slices.ContainsFunc(dish.Unsure, func(a allergy.Allergen) bool { return cantHave[a] })
	}
}

// group is people who eat together at one meal or more.
type group struct {
	ref    string
	eaters []allergy.Eater
	suits  func(allergy.Dish) bool
}

func (g *group) servings() int { return allergy.Servings(g.eaters) }

// table is a meal with a group for each of its dishes, the shared one first.
type table struct {
	date, meal string
	groups     []*group
	wishes     []string
	sizes      []string
}

// tables works out who eats together at each meal.
func (in Plan) tables() ([]table, []*group, error) {
	separate := map[[2]string]SeparateMeal{}
	for _, m := range in.Separate {
		at := [2]string{m.Date, m.Meal}
		if _, twice := separate[at]; twice || !slices.ContainsFunc(in.Days, func(d PlanDay) bool {
			return d.Date == m.Date && slices.Contains(d.Meals, m.Meal)
		}) {
			return nil, nil, ai.Bad("separate food must be at a meal to plan, listed once")
		}
		if len(m.Own) > MaxOwn {
			return nil, nil, ai.Bad("a meal has at most %d own dishes", MaxOwn)
		}
		separate[at] = m
	}
	var all []*group
	together := func(eaters []allergy.Eater) *group {
		same := func(a, b allergy.Eater) bool { return a.ID == b.ID }
		for _, g := range all {
			if slices.EqualFunc(g.eaters, eaters, same) {
				return g
			}
		}
		g := &group{"g" + strconv.Itoa(len(all)+1), eaters, Suits(eaters)}
		all = append(all, g)
		return g
	}
	var tables []table
	dishes := 0
	for _, day := range in.Days {
		for _, meal := range day.Meals {
			m, ok := separate[[2]string{day.Date, meal}]
			if !ok {
				m.Size = in.Sizes[meal]
			}
			// In the order of the household, so that the same people are the same group.
			rest := slices.Clone(in.Eaters)
			own := make([][]allergy.Eater, len(m.Own))
			for i, dish := range m.Own {
				rest = slices.DeleteFunc(rest, func(e allergy.Eater) bool {
					is := slices.ContainsFunc(dish.Eaters, func(o allergy.Eater) bool { return o.ID == e.ID })
					if is {
						own[i] = append(own[i], e)
					}
					return is
				})
				if len(own[i]) == 0 || len(own[i]) != len(dish.Eaters) {
					return nil, nil, ai.Bad("an own dish must be for eaters who have no other one")
				}
			}
			if len(rest) == 0 {
				return nil, nil, ai.Bad("someone must eat the shared dish")
			}
			t := table{date: day.Date, meal: meal, groups: []*group{together(rest)}, wishes: []string{m.Wish}, sizes: []string{m.Size}}
			for i, dish := range m.Own {
				t.groups, t.wishes, t.sizes = append(t.groups, together(own[i])), append(t.wishes, dish.Wish), append(t.sizes, dish.Size)
			}
			for i, wish := range t.wishes {
				if strings.TrimSpace(wish) != "" {
					text, err := requestText(wish, "wish")
					if err != nil {
						return nil, nil, err
					}
					t.wishes[i] = tidy(text) // it is on a line of its own
				}
			}
			dishes += len(t.groups)
			tables = append(tables, t)
		}
	}
	if dishes > MaxDishes {
		return nil, nil, ai.Bad("a plan has at most %d dishes", MaxDishes)
	}
	return tables, all, nil
}

func (t table) text() string {
	line := "- " + weekday(t.date) + " " + t.date + " " + t.meal + ":"
	for i, g := range t.groups {
		kind := " shared dish for "
		if i > 0 {
			kind = "; own dish for "
		}
		line += kind + g.ref + sizeNote(t.sizes[i])
		if wish := strings.TrimSpace(t.wishes[i]); wish != "" {
			line += ` (wish: "` + wish + `")`
		}
	}
	return line
}

func groupsText(groups []*group) string {
	list := make([]string, len(groups))
	for i, g := range groups {
		list[i] = "[" + g.ref + "] Servings: " + strconv.Itoa(g.servings()) + ". " + eatersText(g.eaters)
	}
	return strings.Join(list, "\n\n")
}

var separateTask = ai.Task{
	Name: planTask.Name, Effort: planTask.Effort, System: separateSystem, Schema: separateSchema(), MaxTokens: planTask.MaxTokens,
}

func separateSchema() *ai.Schema {
	dish := func(kind ai.Property) *ai.Schema {
		return ai.Object(
			ai.Prop("meal", ai.Enum(Meals...)),
			ai.Prop("group", ai.Pattern("^g[0-9]+$")),
			ai.Prop("uses_pantry", ai.Array(ai.Pattern("^p[0-9]+$"), 0, 0)),
			kind,
		)
	}
	return planOf(ai.AnyOf(
		dish(ai.Prop("saved_recipe_ref", ai.Pattern("^r[0-9]+$"))),
		dish(ai.Prop("recipe", recipeSchema(ai.Prop("title", titleSchema), ai.Prop("cover", coverSchema)))),
		dish(ai.Prop("shared_changed", nextSchema(ai.Prop("variant_name", ai.String(1, 40)), ai.Prop("change_note", noteSchema)))),
		dish(ai.Prop("change_saved", ai.String(1, 300))),
	), 1, len(Meals)*(1+MaxOwn))
}

// change is a dish that a second request has to write: the shared one of its meal, for other people.
type change struct {
	meal, own int // places in the plan
	what      string
}

// separately reads the answer for a plan with groups. A meal that can't be planned whole has Failed, also one without own
// dishes, and costs none of the others. started is when the plan was asked for: everything together has the time of one task.
func (in Plan) separately(ctx context.Context, g *ai.Gateway, started time.Time, tables []table, answer modelPlan, pantry map[string]PantryItem, saved map[string]SavedRecipe) Planned {
	out := Planned{Missing: answer.Missing, Unchecked: allergy.NewChecker(in.Eaters).Check(allergy.Dish{}).Unchecked}
	var changes []change
	for at, t := range tables {
		meal := PlannedMeal{Date: t.date, Meal: t.meal, Own: make([]PlannedDish, len(t.groups)-1)}
		var later []change
		for i, group := range t.groups {
			to := &meal.PlannedDish
			if i > 0 {
				to = &meal.Own[i-1]
			}
			to.Eaters = group.eaters
			made := answer.find(t.date, t.meal, group.ref)
			if made == nil {
				meal.Failed = true
				g.Log.WarnContext(ctx, "ai: a planned meal lacks a dish", "task", planTask.Name)
				break
			}
			to.UsesPantry = made.pantry(pantry)
			switch {
			case made.SavedRef != nil:
				// Where everyone eats the same, one that isn't for them is no answer: other plans don't even offer it.
				if recipe, ok := saved[*made.SavedRef]; ok && (len(t.groups) > 1 || group.suits(recipe.Dish)) {
					to.Saved = &recipe
				} else {
					meal.Failed = true
				}
			case made.Recipe != nil:
				to.New = made.Recipe.recipe(pantry)
			case i == 0: // there is nothing it could be a change of
				meal.Failed = true
			case made.SharedChanged != nil && meal.New != nil:
				v := made.SharedChanged.from(meal.New.Content, pantry, group.eaters)
				to.Changed = &v
			case made.SharedChanged != nil:
				// The model saw only the names of a saved recipe's ingredients, so what it made of it isn't used.
				later = append(later, change{at, i - 1, wanted(made.SharedChanged.ChangeNote)})
				continue
			default:
				later = append(later, change{at, i - 1, wanted(*made.ChangeSaved)})
				continue
			}
			if meal.Failed {
				break
			}
		}
		meal.check(t)
		// Nothing is paid for a meal that can't be saved.
		if !meal.Failed && !meal.breaksAnAllergy() {
			changes = append(changes, later...)
		}
		out.Meals = append(out.Meals, meal)
	}
	in.writeChanges(ctx, g, started, tables, &out, changes)
	return out
}

// wanted is what a change is about, if the model left it blank.
func wanted(text string) string {
	return cmp.Or(tidy(text), "Make it suit everyone eating.")
}

// check looks for what an eater can't have, once the dishes agree on what is in them.
func (m *PlannedMeal) check(t table) {
	m.shareTags()
	for i, d := range m.Dishes() {
		dish := d.Dish()
		d.Conflicts, d.Unsuited = allergy.Check(dish, t.groups[i].eaters).Conflicts, !t.groups[i].suits(dish)
	}
}

// shareTags gives a new shared dish the allergens that the model tagged only in a change of it, for an ingredient that is
// in both. Then the changes are read again, as another one may have that ingredient too, or have lost it.
func (m *PlannedMeal) shareTags() {
	if m.New == nil {
		return
	}
	shared := m.New.Content.Ingredients
	for _, own := range m.Own {
		if own.Changed == nil {
			continue
		}
		for j, places := range own.Changed.made.kept {
			for _, i := range places {
				made := own.Changed.Content.Ingredients[i]
				for _, a := range made.Allergens {
					// Not the milk of the cream that takes its place to "lapte de cocos". But a tag that the other name doesn't
					// explain, such as one from a label, may be true of both.
					excused := allergy.IsWithout(shared[j].Name, a) && slices.Contains(allergy.InName(made.Name), a)
					if !excused && !slices.Contains(shared[j].Allergens, a) {
						shared[j].Allergens = append(shared[j].Allergens, a)
					}
				}
			}
		}
	}
	for i := range m.Own {
		if own := &m.Own[i]; own.Changed != nil {
			v := own.Changed.made.from(m.New.Content, own.Changed.refs, own.Eaters)
			own.Changed = &v
		}
	}
}

// Dish is what the allergy check reads.
func (d *PlannedDish) Dish() allergy.Dish {
	switch {
	case d.Saved != nil:
		return d.Saved.Dish
	case d.New != nil:
		return d.New.Content.Dish()
	case d.Changed != nil:
		return d.Changed.Content.Dish()
	}
	return allergy.Dish{}
}

// Dishes are all dishes of the meal, the shared one first.
func (m *PlannedMeal) Dishes() []*PlannedDish {
	list := []*PlannedDish{&m.PlannedDish}
	for i := range m.Own {
		list = append(list, &m.Own[i])
	}
	return list
}

// Title is what the dish at that place is called, the shared one being 0.
func (m *PlannedMeal) Title(place int) string {
	switch dish := m.Dishes()[place]; {
	case dish.Saved != nil:
		return dish.Saved.Title
	case dish.New != nil:
		return dish.New.Title
	case dish.Changed != nil && place > 0:
		return m.Title(0) + " (" + dish.Changed.Name + ")"
	}
	return ""
}

func (m *PlannedMeal) breaksAnAllergy() bool {
	return slices.ContainsFunc(m.Dishes(), func(d *PlannedDish) bool { return d.Unsuited })
}

// writeChanges asks recipe-variant for the dishes that are a saved recipe, changed.
func (in Plan) writeChanges(ctx context.Context, g *ai.Gateway, started time.Time, tables []table, out *Planned, changes []change) {
	if len(changes) == 0 {
		return
	}
	left := in.pantryLeft(out.Meals)
	failed := make([]bool, len(out.Meals))
	made, slow := make([]*Variant, len(changes)), make([]bool, len(changes))
	var mu sync.Mutex // for failed
	var running sync.WaitGroup
	free := make(chan struct{}, atOnce)
	for i, c := range changes {
		free <- struct{}{}
		mu.Lock()
		over := failed[c.meal] // the rest of the meal is no use any more
		mu.Unlock()
		if over {
			<-free
			continue
		}
		running.Go(func() {
			defer func() {
				if p := recover(); p != nil { // nobody else would catch it here, and the server would stop
					g.Log.ErrorContext(ctx, "panic", "at", panics.Place())
				}
				if made[i] == nil {
					mu.Lock()
					failed[c.meal] = true
					mu.Unlock()
				}
				<-free
			}()
			time := g.Limit() - time.Since(started)
			if time < min(leastTime, g.Limit()/8) {
				g.Log.WarnContext(ctx, "ai: no time left for a changed dish", "task", variantTask.Name)
				slow[i] = true
				return
			}
			v, err := in.vary(tables[c.meal], c, &out.Meals[c.meal], left).Run(ctx, g.Within(time))
			if err != nil {
				text := "unknown"
				if failure, ok := errors.AsType[*ai.Error](err); ok {
					text, slow[i] = failure.LogText(), failure.Code == ai.Timeout
				}
				g.Log.WarnContext(ctx, "ai: a changed dish failed", "task", variantTask.Name, "error", text)
				return
			}
			made[i] = &v
		})
	}
	running.Wait()
	for i, c := range changes {
		meal := &out.Meals[c.meal]
		meal.Own[c.own].Changed = made[i]
		meal.Failed, meal.Slow = meal.Failed || made[i] == nil, meal.Slow || slow[i]
	}
	for i := range out.Meals {
		out.Meals[i].check(tables[i])
	}
}

// vary is the second request for a dish.
func (in Plan) vary(t table, c change, meal *PlannedMeal, pantry []PantryItem) Vary {
	mine := t.groups[c.own+1]
	kitchen := in.Kitchen
	kitchen.Eaters, kitchen.Pantry = mine.eaters, pantry
	v := Vary{Kitchen: kitchen, Request: c.what, Beside: &Beside{Servings: mine.servings(), Wish: t.wishes[c.own+1], Size: t.sizes[c.own+1]}}
	for _, m := range in.Planned {
		if len(m.Ingredients) > 0 {
			v.Beside.Planned = append(v.Beside.Planned, m)
		}
	}
	for _, other := range t.groups {
		if other != mine {
			v.Beside.Others = append(v.Beside.Others, other.eaters...)
		}
	}
	if meal.Saved != nil {
		v.Recipe = meal.Saved.Source
	} else {
		v.Recipe = Source{Title: meal.New.Title, VariantName: "Original", Content: meal.New.Content, Times: meal.New.Times}
	}
	return v
}

// Beside is for a variant that is eaten at the same meal as the recipe it is made from.
type Beside struct {
	Servings int
	Wish     string
	Size     string
	// Others are who eats something else at that meal.
	Others []allergy.Eater
	// Planned are meals that use the same pantry.
	Planned []FixedMeal
}

func (b Beside) text() string {
	text := "Servings: " + strconv.Itoa(b.Servings) + ", whatever the current version is for."
	if wish := strings.TrimSpace(b.Wish); wish != "" {
		text += "\nTheir wish: " + tidy(wish)
	}
	if b.Size != "" {
		text += "\n" + sizeText(b.Size)
	}
	text += "\nThis variant is eaten at the same meal as the current version, which others get. Keep as much of the ingredients and the work the same as you can." +
		"\n" + apart
	if avoid := avoidOf(b.Others); avoid != nil {
		text += " The others must never get: " + strings.Join(avoid, ", ") + "."
	}
	text += "\nDon't write anyone's name in the variant.\n" + asData
	if b.Planned != nil {
		text += "\n\nAlready planned. The food these meals use isn't there for this one:"
		for _, m := range b.Planned {
			text += "\n" + m.text()
		}
	}
	return text
}

// pantryLeft is the pantry without what the plan's dishes use, so that a change doesn't count on it again. What nobody
// can work out counts as used up, other than a staple there is enough of, and what a dish that still has to be written
// was meant to use. A meal that won't be saved uses nothing.
func (in Plan) pantryLeft(meals []PlannedMeal) []PantryItem {
	type use struct {
		amount  float64 // in g, ml or pieces
		unit    string
		unknown bool
	}
	uses := map[string]*use{}
	waiting := map[string]bool{}
	add := func(product string, quantity *float64, unit string, times float64) {
		u := uses[product]
		if u == nil {
			u = &use{}
			uses[product] = u
		}
		amount, base := 0.0, ""
		if quantity != nil {
			amount, base = inBase(*quantity*times, unit)
		}
		if base == "" || u.unit != "" && u.unit != base {
			u.unknown = true
		}
		u.amount, u.unit = u.amount+amount, cmp.Or(u.unit, base)
	}
	for i := range meals {
		if meals[i].Failed || meals[i].breaksAnAllergy() {
			continue
		}
		for _, dish := range meals[i].Dishes() {
			var c Content
			times := 1.0
			switch {
			case dish.Saved != nil:
				if c = dish.Saved.Source.Content; c.Servings > 0 { // it is cooked for this many
					times = float64(allergy.Servings(dish.Eaters)) / float64(c.Servings)
				}
			case dish.New != nil:
				c = dish.New.Content
			case dish.Changed != nil:
				c = dish.Changed.Content
			default:
				for _, item := range dish.UsesPantry {
					waiting[item.ProductID] = true
				}
				continue
			}
			counted := map[string]bool{}
			for _, ingredient := range c.Ingredients {
				if ingredient.ProductID != nil {
					unit := ""
					if ingredient.Unit != nil {
						unit = *ingredient.Unit
					}
					add(*ingredient.ProductID, ingredient.Quantity, unit, times)
					counted[*ingredient.ProductID] = true
				}
			}
			for _, item := range dish.UsesPantry {
				if !counted[item.ProductID] {
					add(item.ProductID, nil, "", 1)
				}
			}
		}
	}
	var left []PantryItem
	for _, item := range in.Pantry { // what expires first is used first
		u := uses[item.ProductID]
		if u == nil || item.Quantity == nil && item.Level == "have" {
			left = append(left, item)
			continue
		}
		have, base := 0.0, ""
		if item.Quantity != nil {
			have, base = inBase(*item.Quantity, item.Unit)
		}
		if u.unknown || base == "" || base != u.unit {
			if waiting[item.ProductID] {
				left = append(left, item)
			}
			continue
		}
		taken := min(have, u.amount)
		u.amount -= taken
		if have > taken {
			rest := *item.Quantity * (have - taken) / have
			item.Quantity = &rest
			left = append(left, item)
		}
	}
	return left
}

// inBase is an amount in g, ml or pc, or without a unit when it can't be.
func inBase(quantity float64, unit string) (float64, string) {
	switch unit {
	case "kg":
		return quantity * 1000, "g"
	case "l":
		return quantity * 1000, "ml"
	case "g", "ml", "pc":
		return quantity, unit
	}
	return 0, ""
}

// offered are the saved recipes that suit a group, with the groups they aren't for.
func offered(saved []SavedRecipe, groups []*group) (list []SavedRecipe, notFor []string) {
	for _, recipe := range saved {
		var not []string
		for _, g := range groups {
			if !g.suits(recipe.Dish) {
				not = append(not, g.ref)
			}
		}
		if len(not) == len(groups) {
			continue
		}
		text := ""
		if not != nil {
			text = fmt.Sprintf(", not for %s", strings.Join(not, ", "))
		}
		list, notFor = append(list, recipe), append(notFor, text)
	}
	return list, notFor
}
