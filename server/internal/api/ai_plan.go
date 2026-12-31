package api

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// slot is a meal to plan, and the dishes the phone shows there now.
type slot struct {
	PlannedOn *day         `json:"planned_on"`
	Meal      string       `json:"meal"`
	Replaces  opt[entries] `json:"replaces"`
	// OwnDishes are for those who eat something else at this meal.
	OwnDishes []ownWish `json:"own_dishes,omitempty"`
}

type ownWish struct {
	ForPeople []pgtype.UUID `json:"for_people"`
	Request   string        `json:"request"` // may be ""
}

// sees says whether these are the dishes the phone shows.
func (s slot) sees(now []planEntry) bool {
	var seen entries
	if s.Replaces.Value != nil {
		seen = *s.Replaces.Value
	}
	return !slices.ContainsFunc(now, func(e planEntry) bool { return !slices.Contains(seen, e.ID) }) &&
		!slices.ContainsFunc(seen, func(id pgtype.UUID) bool {
			return !slices.ContainsFunc(now, func(e planEntry) bool { return e.ID == id })
		})
}

type mealKey struct{ date, meal string }

func (s slot) key() mealKey { return mealKey{s.PlannedOn.Time.Format(time.DateOnly), s.Meal} }

// aiMeal is what became of a meal, in the order they were asked for.
type aiMeal struct {
	PlannedOn string `json:"planned_on"`
	Meal      string `json:"meal"`
	Planned   bool   `json:"planned"`
	// Kept says why not: "changed" by someone else since, "cooked" already, or "allergy": what the model wanted
	// goes against someone's, so it isn't saved, or "failed": a dish is missing. With own dishes also "too_many": more
	// dishes than one request can have.
	Kept *string `json:"kept"`
	// ID and VariantID of the new entry, the shared one.
	ID        pgtype.UUID `json:"id"`
	VariantID pgtype.UUID `json:"variant_id"`
	// Title of a meal kept for an allergy.
	Title *string `json:"title"`
	// Checks of what was planned, or wasn't for an allergy. Empty for a meal that stayed as it was.
	Checks []memberCheck `json:"checks"`
	// Dishes are all of a meal that was asked for with own dishes, if it was planned or kept for an allergy.
	Dishes []aiDish `json:"dishes,omitempty"`
}

type aiDish struct {
	Dish int `json:"dish"`
	// ID and VariantID are null when it wasn't planned.
	ID        pgtype.UUID   `json:"id"`
	VariantID pgtype.UUID   `json:"variant_id"`
	Title     string        `json:"title"`
	Eaters    []string      `json:"eaters"`
	Checks    []memberCheck `json:"checks"`
}

type aiPlan struct {
	Meals  []aiMeal `json:"meals"`
	Eaters []string `json:"eaters"`
}

func checkSlots(meals []slot, leftOut []pgtype.UUID) error {
	if len(meals) < 1 || len(meals) > 28 {
		return invalid("meals must be a list of 1 to 28.")
	}
	seen := map[mealKey]bool{}
	for _, m := range meals {
		if m.PlannedOn == nil || !slices.Contains(tasks.Meals, m.Meal) {
			return invalid("Every meal needs planned_on, and a meal that is breakfast, lunch, dinner or snack.")
		}
		if !m.Replaces.Sent {
			return invalid("Every meal needs replaces: the ids of the dishes it replaces, or null for an empty place.")
		}
		if m.Replaces.Value != nil && slices.ContainsFunc(*m.Replaces.Value, isNull) {
			return invalid("replaces must be a list of ids.")
		}
		if len(m.OwnDishes) > tasks.MaxOwn {
			return invalid("A meal has at most %d own dishes.", tasks.MaxOwn)
		}
		for i, own := range m.OwnDishes {
			if len(own.ForPeople) == 0 || slices.ContainsFunc(own.ForPeople, isNull) {
				return invalid("Every own dish needs for_people: a list of members' ids.")
			}
			for _, id := range own.ForPeople {
				if slices.Contains(leftOut, id) || slices.ContainsFunc(m.OwnDishes[:i], func(o ownWish) bool { return slices.Contains(o.ForPeople, id) }) {
					return invalid("Everyone has one dish, or is left out.")
				}
			}
		}
		if seen[m.key()] {
			return invalid("%s %s is listed twice.", m.key().date, m.Meal)
		}
		seen[m.key()] = true
	}
	return nil
}

// planEntry is a dish of a meal in the plan with the recipe behind it.
type planEntry struct {
	ID        pgtype.UUID
	PlannedOn pgtype.Date
	Meal      string
	Dish      int
	Cooked    bool
	VariantID pgtype.UUID // of a recipe that is still there
	Title     *string
	Content   json.RawMessage
}

func (e planEntry) key() mealKey { return mealKey{e.PlannedOn.Time.Format(time.DateOnly), e.Meal} }

// planAround reads the asked days, and everything from today to a week after the last of them.
func planAround(ctx context.Context, tx db.Tx, m member, meals []slot, today time.Time) ([]planEntry, error) {
	from, to := today, today
	var days []pgtype.Date
	for _, one := range meals {
		date := one.PlannedOn.Date
		days = append(days, date)
		if date.Time.Before(from) {
			from = date.Time
		}
		if date.Time.After(to) {
			to = date.Time
		}
	}
	list, err := rows[planEntry](ctx, tx, `
		select e.id, e.planned_on, e.meal, e.dish, e.cooked_at is not null as cooked, v.id as variant_id, r.title, n.content
		from public.meal_plan_entry e
		left join public.recipe_variant v on v.id = e.recipe_variant_id
		left join public.recipe r on r.id = v.recipe_id
		left join lateral (
			select content from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
		) n on true
		where e.household_id = $1 and e.planned_on between $2 and $3
		order by e.planned_on = any($4) desc, e.planned_on, e.meal, e.dish
		limit 120`, m.household, pgtype.Date{Time: from, Valid: true}, pgtype.Date{Time: to.AddDate(0, 0, 7), Valid: true}, days)
	slices.SortStableFunc(list, func(a, b planEntry) int { return a.PlannedOn.Time.Compare(b.PlannedOn.Time) })
	return list, err
}

// recipesFor lists saved recipes to reuse: favourites first, then the latest. One that suits none of the groups who eat
// together isn't offered at all.
func recipesFor(ctx context.Context, tx db.Tx, m member, groups [][]allergy.Eater, used []pgtype.UUID) ([]tasks.SavedRecipe, error) {
	type variant struct {
		ID          pgtype.UUID
		Title       string
		Name        string
		IsFavourite bool
		Content     json.RawMessage
		StepTimes   json.RawMessage
	}
	found, err := rows[variant](ctx, tx, `
		select v.id, r.title, v.name, v.is_favourite, n.content, n.step_times
		from public.recipe_variant v
		join public.recipe r on r.id = v.recipe_id
		cross join lateral (
			select content, step_times from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
		) n
		where v.household_id = $1 and v.id <> all($2)
		order by v.is_favourite desc, v.updated_at desc, v.id
		limit 100`, m.household, used)
	if err != nil {
		return nil, err
	}
	suits := make([]func(allergy.Dish) bool, len(groups))
	for i, eaters := range groups {
		suits[i] = tasks.Suits(eaters)
	}
	var list []tasks.SavedRecipe
	for _, v := range found {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) != nil {
			continue
		}
		if !slices.ContainsFunc(suits, func(for_ func(allergy.Dish) bool) bool { return for_(c.Dish()) }) {
			continue
		}
		title := v.Title
		if v.Name != "Original" {
			title += " (" + v.Name + ")"
		}
		from := tasks.Source{Title: v.Title, VariantName: v.Name, Content: c}
		if t := newTimes(v.StepTimes); t != nil {
			from.Times = t.Steps
		}
		list = append(list, tasks.SavedRecipe{VariantID: v.ID.String(), Title: title, Favourite: v.IsFavourite, Dish: c.Dish(), Source: from})
	}
	return list, nil
}

// maxReplaced is about a week of four meals with own dishes.
const maxReplaced = 100

type replacedDish struct {
	ID    pgtype.UUID
	Title string
}

// titlesOf names those of these variants that the household has and that aren't in the plan any more.
func titlesOf(ctx context.Context, tx db.Tx, m member, variants, planned []pgtype.UUID) ([]replacedDish, error) {
	if len(variants) == 0 {
		return nil, nil
	}
	return rows[replacedDish](ctx, tx, `
		select v.id, r.title from public.recipe_variant v join public.recipe r on r.id = v.recipe_id
		where v.household_id = $1 and v.id = any($2) and v.id <> all($3)
		order by r.title, v.id`, m.household, variants, planned)
}

// planWithAI plans the asked meals with saved or new recipes, and leaves every other meal alone.
func (s *api) planWithAI(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		kitchenOptions
		// LeftOut are who doesn't eat; an older app sends the eaters.
		LeftOut          *[]pgtype.UUID `json:"left_out"`
		Meals            []slot         `json:"meals"`
		Request          string         `json:"request"`
		PreferFavourites bool           `json:"prefer_favourites"`
		// ReplacedVariants are of dishes that a long plan replaces, also in its other requests. Left out when there are
		// none, so that a request sent again after an update is still the same one.
		ReplacedVariants []pgtype.UUID `json:"replaced_variants,omitempty"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if len(body.ReplacedVariants) > maxReplaced || slices.ContainsFunc(body.ReplacedVariants, func(id pgtype.UUID) bool { return !id.Valid }) {
		return invalid("replaced_variants must be a list of at most %d variants' ids.", maxReplaced)
	}
	if err := checkLeftOut(body.LeftOut, body.Eaters); err != nil {
		return err
	}
	var named []pgtype.UUID
	if body.LeftOut != nil {
		named = *body.LeftOut
	}
	if err := checkSlots(body.Meals, named); err != nil {
		return err
	}
	if body.Eaters != nil && slices.ContainsFunc(body.Meals, func(m slot) bool { return len(m.OwnDishes) > 0 }) {
		return invalid("Send left_out with own_dishes, not eaters.")
	}
	body.leftOut = body.LeftOut
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		in := tasks.Plan{Request: body.Request, PreferFavourites: body.PreferFavourites}
		kept := map[mealKey]string{}
		leftOut := []pgtype.UUID{}
		var err error
		in.Kitchen, err = s.kitchen(ctx, m, body.kitchenOptions, func(tx db.Tx, eaters []allergy.Eater) error {
			if body.LeftOut != nil {
				leftOut = *body.LeftOut
			} else if body.Eaters != nil {
				// Who is a member by now. Whoever joins while the model works isn't left out.
				var err error
				if leftOut, err = othersThan(ctx, tx, m, *body.Eaters); err != nil {
					return err
				}
			}
			plan, err := planAround(ctx, tx, m, body.Meals, body.Today.Time)
			if err != nil {
				return err
			}
			// Cooked, or changed since the phone looked: these stay, so they aren't paid for either.
			at := map[mealKey][]planEntry{} // the shared dish first
			for _, e := range plan {
				at[e.key()] = append(at[e.key()], e)
			}
			asked := map[mealKey]bool{}
			for _, one := range body.Meals {
				now := at[one.key()]
				switch {
				case slices.ContainsFunc(now, func(e planEntry) bool { return e.Cooked }):
					kept[one.key()] = "cooked"
				case !one.sees(now):
					kept[one.key()] = "changed"
				default:
					asked[one.key()] = true
				}
			}
			separate := separateMeals(body.Meals, asked, eaters)
			in.Days = daysOf(asked)
			in.Days = fewerDays(in.Days, separate, func(key mealKey) {
				kept[key] = "too_many"
				delete(asked, key)
			})
			groups := [][]allergy.Eater{eaters}
			for _, day := range in.Days {
				for _, meal := range day.Meals {
					if one, ok := separate[mealKey{day.Date, meal}]; ok {
						in.Separate = append(in.Separate, one)
						groups = append(groups, sharing(eaters, one))
						for _, own := range one.Own {
							groups = append(groups, own.Eaters)
						}
					}
				}
			}
			if err := addSizes(ctx, tx, &in, eaters); err != nil {
				return err
			}
			// By the portions set by hand: nobody's goal is in a number the AI gets.
			in.Servings = allergy.Servings(eaters)
			used := []pgtype.UUID{}
			for _, e := range plan {
				if !e.VariantID.Valid {
					continue
				}
				used = append(used, e.VariantID)
				if asked[e.key()] {
					in.Avoid = append(in.Avoid, *e.Title)
					continue
				}
				fixed := tasks.FixedMeal{Date: e.key().date, Meal: e.Meal, Title: *e.Title}
				var c tasks.Content
				// What is cooked already has left the pantry.
				if !e.Cooked && json.Unmarshal(e.Content, &c) == nil {
					for _, ingredient := range c.Ingredients {
						fixed.Ingredients = append(fixed.Ingredients, ingredient.Name)
					}
				}
				in.Planned = append(in.Planned, fixed)
			}
			gone, err := titlesOf(ctx, tx, m, body.ReplacedVariants, used)
			if err != nil {
				return err
			}
			for _, one := range gone {
				used = append(used, one.ID)
				if !slices.Contains(in.Avoid, one.Title) {
					in.Avoid = append(in.Avoid, one.Title)
				}
			}
			in.Saved, err = recipesFor(ctx, tx, m, groups, used)
			return err
		})
		if err != nil {
			return nil, err
		}
		var made tasks.Planned
		if len(in.Days) > 0 {
			if made, err = in.Run(ctx, s.gateway); err != nil {
				return nil, err
			}
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			return s.savePlan(ctx, tx, m, leftOut, body.Meals, made.Meals, kept)
		}, nil
	})
}

// separateMeals are the asked meals with own dishes, for the members of this moment. When nobody would eat the shared
// dish, the first own one is the shared one, as in the plan (private.settle_meal): nobody is paid a dish for nobody.
func separateMeals(meals []slot, asked map[mealKey]bool, eaters []allergy.Eater) map[mealKey]tasks.SeparateMeal {
	list := map[mealKey]tasks.SeparateMeal{}
	for _, m := range meals {
		if len(m.OwnDishes) == 0 || !asked[m.key()] {
			continue
		}
		one := tasks.SeparateMeal{Date: m.key().date, Meal: m.Meal}
		for _, own := range m.OwnDishes {
			if people := pick(eaters, &own.ForPeople); len(people) > 0 {
				one.Own = append(one.Own, tasks.OwnDish{Eaters: people, Wish: own.Request})
			}
		}
		if len(sharing(eaters, one)) == 0 {
			one.Wish, one.Own = one.Own[0].Wish, one.Own[1:]
		}
		if len(one.Own) > 0 || one.Wish != "" {
			list[m.key()] = one
		}
	}
	return list
}

// sharing are the eaters without an own dish.
func sharing(eaters []allergy.Eater, m tasks.SeparateMeal) []allergy.Eater {
	return slices.DeleteFunc(slices.Clone(eaters), func(e allergy.Eater) bool {
		return slices.ContainsFunc(m.Own, func(own tasks.OwnDish) bool {
			return slices.ContainsFunc(own.Eaters, func(o allergy.Eater) bool { return o.ID == e.ID })
		})
	})
}

// addSizes says for each dish how filling it should be. Where everyone eats the same, that depends only on the meal.
func addSizes(ctx context.Context, tx db.Tx, in *tasks.Plan, eaters []allergy.Eater) (err error) {
	in.Sizes = map[string]string{}
	for _, meal := range tasks.Meals {
		if in.Sizes[meal], err = dishSize(ctx, tx, eaters, meal); err != nil {
			return err
		}
	}
	for i := range in.Separate {
		one := &in.Separate[i]
		if one.Size, err = dishSize(ctx, tx, sharing(eaters, *one), one.Meal); err != nil {
			return err
		}
		for j := range one.Own {
			if one.Own[j].Size, err = dishSize(ctx, tx, one.Own[j].Eaters, one.Meal); err != nil {
				return err
			}
		}
	}
	return nil
}

// fewerDays keeps the first days, as many as have no more dishes together than one request can.
func fewerDays(days []tasks.PlanDay, separate map[mealKey]tasks.SeparateMeal, drop func(mealKey)) []tasks.PlanDay {
	dishes := 0
	for i, day := range days {
		for _, meal := range day.Meals {
			dishes += 1 + len(separate[mealKey{day.Date, meal}].Own)
		}
		if dishes > tasks.MaxDishes {
			for _, late := range days[i:] {
				for _, meal := range late.Meals {
					drop(mealKey{late.Date, meal})
				}
			}
			return days[:i]
		}
	}
	return days
}

// daysOf lists the asked meals by date, and those of a day in the order they are eaten.
func daysOf(asked map[mealKey]bool) []tasks.PlanDay {
	meals := map[string][]string{}
	for key := range asked {
		meals[key.date] = append(meals[key.date], key.meal)
	}
	var days []tasks.PlanDay
	for date, of := range meals {
		slices.SortFunc(of, func(a, b string) int { return slices.Index(tasks.Meals, a) - slices.Index(tasks.Meals, b) })
		days = append(days, tasks.PlanDay{Date: date, Meals: of})
	}
	slices.SortFunc(days, func(a, b tasks.PlanDay) int {
		if a.Date < b.Date {
			return -1
		}
		return 1
	})
	return days
}

// savePlan saves the meals that nobody's allergy speaks against, with the allergies and saved recipes as they are
// now.
func (s *api) savePlan(ctx context.Context, tx db.Tx, m member, leftOut []pgtype.UUID, asked []slot, meals []tasks.PlannedMeal, kept map[mealKey]string) (any, error) {
	// First of all, so that nobody leaves while this saves, and two plans don't wait for each other's recipes.
	if err := lockPlan(ctx, tx, m); err != nil {
		return nil, err
	}
	members, err := everyone(ctx, tx, m)
	if err != nil {
		return nil, err
	}
	eaters := without(members, leftOut)
	checker := allergy.NewChecker(eaters)
	answer := aiPlan{Eaters: idsOf(eaters), Meals: make([]aiMeal, len(asked))}
	place := map[mealKey]*aiMeal{}
	replaces, own := map[mealKey]*entries{}, map[mealKey]bool{}
	for i, one := range asked {
		key := one.key()
		answer.Meals[i] = aiMeal{PlannedOn: key.date, Meal: key.meal, Checks: []memberCheck{}}
		if why, ok := kept[key]; ok {
			answer.Meals[i].Kept = &why
		}
		place[key], replaces[key], own[key] = &answer.Meals[i], one.Replaces.Value, len(one.OwnDishes) > 0
	}

	dishes, err := dishesOf(ctx, tx, m, meals)
	if err != nil {
		return nil, err
	}
	type planning struct { // without servings: everyone's parts together
		PlannedOn string           `json:"planned_on"`
		Meal      string           `json:"meal"`
		LeftOut   []pgtype.UUID    `json:"left_out"`
		Replaces  *entries         `json:"replaces"`
		VariantID string           `json:"variant_id,omitempty"`
		Title     string           `json:"title,omitempty"`
		Cover     int              `json:"cover_colour,omitempty"`
		Content   *tasks.Content   `json:"content,omitempty"`
		StepTimes []tasks.StepTime `json:"step_times,omitempty"`
	}
	var list []planning
	for _, meal := range meals {
		key := mealKey{meal.Date, meal.Meal}
		if own[key] {
			if err := s.saveSeparate(ctx, tx, m, members, leftOut, replaces[key], meal, dishes, place[key]); err != nil {
				return nil, err
			}
			continue
		}
		if meal.Failed {
			place[key].Kept = new("failed")
			continue
		}
		one := planning{PlannedOn: meal.Date, Meal: meal.Meal, LeftOut: leftOut, Replaces: replaces[key]}
		var dish allergy.Dish
		var title string
		if meal.Saved != nil {
			now, ok := dishes[meal.Saved.VariantID]
			if !ok { // deleted while the model worked
				place[key].Kept = new("changed")
				continue
			}
			one.VariantID, dish, title = meal.Saved.VariantID, now.dish, meal.Saved.Title
		} else {
			one.Title, one.Cover, one.Content, one.StepTimes = meal.New.Title, meal.New.Cover, &meal.New.Content, meal.New.Times
			dish, title = meal.New.Content.Dish(), meal.New.Title
		}
		result := checker.Check(dish)
		place[key].Checks = newChecks(eaters, result)
		if len(result.Conflicts) > 0 { // what nobody is sure about is planned, with a warning
			place[key].Kept, place[key].Title = new("allergy"), &title
			continue
		}
		list = append(list, one)
	}
	if list == nil {
		return answer, nil
	}
	raw, err := json.Marshal(list)
	if err != nil {
		return nil, err
	}
	type result struct {
		PlannedOn     pgtype.Date
		Meal          string
		Planned       bool
		Kept          *string
		ID, VariantID pgtype.UUID
	}
	saved, err := rows[result](ctx, tx, `
		select planned_on, meal, planned, kept, entry_id as id, variant_id from public.plan_meals($1, $2)`, m.household, raw)
	if err != nil {
		return nil, err
	}
	for _, r := range saved {
		to := place[mealKey{r.PlannedOn.Time.Format(time.DateOnly), r.Meal}]
		to.Planned, to.Kept, to.ID, to.VariantID = r.Planned, r.Kept, r.ID, r.VariantID
		if !r.Planned {
			to.Checks = []memberCheck{}
		}
	}
	return answer, nil
}

// savedNow is a saved recipe that a plan reuses, as it is now.
type savedNow struct {
	recipe pgtype.UUID
	dish   allergy.Dish
}

// dishesOf reads the saved recipes a plan reuses, as they are now, and keeps them from being deleted until it is
// saved.
func dishesOf(ctx context.Context, tx db.Tx, m member, meals []tasks.PlannedMeal) (map[string]savedNow, error) {
	ids, changed := []string{}, []string{}
	for _, meal := range meals {
		for _, dish := range meal.Dishes() {
			if dish.Saved != nil {
				ids = append(ids, dish.Saved.VariantID)
			}
		}
		if meal.Saved != nil && slices.ContainsFunc(meal.Own, func(d tasks.PlannedDish) bool { return d.Changed != nil }) {
			changed = append(changed, meal.Saved.VariantID)
		}
	}
	dishes := map[string]savedNow{}
	if len(ids) == 0 {
		return dishes, nil
	}
	// Recipes that get a variant, before the variants: whoever deletes one starts there too.
	if _, err := tx.Exec(ctx, `
		select 1 from public.recipe r
		where r.household_id = $1 and r.id in (select v.recipe_id from public.recipe_variant v where v.id = any($2::uuid[]))
		order by r.id for update`, m.household, changed); err != nil {
		return nil, err
	}
	type variant struct {
		ID, RecipeID pgtype.UUID
		Content      json.RawMessage
	}
	found, err := rows[variant](ctx, tx, `
		select v.id, v.recipe_id, n.content
		from public.recipe_variant v
		cross join lateral (
			select content from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
		) n
		where v.household_id = $1 and v.id = any($2::uuid[])
		for key share of v`, m.household, ids)
	for _, v := range found {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) == nil {
			dishes[v.ID.String()] = savedNow{v.RecipeID, c.Dish()}
		}
	}
	return dishes, err
}

// errStays undoes a meal that isn't planned after all, with the recipes it was saved with.
var errStays = errors.New("the meal stays as it is")

// saveSeparate saves a meal with own dishes whole or not at all. Everyone is checked against the dish the plan says they
// eat once it is there, not against the one they were to have.
func (s *api) saveSeparate(
	ctx context.Context, tx db.Tx, m member, members []allergy.Eater, leftOut []pgtype.UUID, replaces *entries,
	meal tasks.PlannedMeal, dishes map[string]savedNow, to *aiMeal,
) error {
	stays := func(why string) error {
		to.Kept = &why
		return errStays
	}
	if meal.Failed {
		_ = stays("failed")
		return nil
	}
	for i, dish := range meal.Dishes() {
		if dish.Unsuited { // the changes of a shared dish like that weren't even written
			_ = stays("allergy")
			title, checks := meal.Title(i), newChecks(dish.Eaters, allergy.Check(dish.Dish(), dish.Eaters))
			to.Title, to.Checks = &title, checks
			to.Dishes = []aiDish{{Dish: i, Title: title, Eaters: idsOf(dish.Eaters), Checks: checks}}
			return nil
		}
	}
	type spec struct { // without servings: everyone's parts together
		PlannedOn string        `json:"planned_on,omitempty"`
		Meal      string        `json:"meal,omitempty"`
		Replaces  *entries      `json:"replaces"`
		LeftOut   []pgtype.UUID `json:"left_out,omitempty"`
		VariantID pgtype.UUID   `json:"variant_id"`
		ForPeople []string      `json:"for_people,omitempty"`
		OwnDishes []spec        `json:"own_dishes,omitempty"`
	}
	type saved struct {
		title string
		dish  allergy.Dish
	}
	err := tx.Try(ctx, func(tx db.Tx) error {
		byVariant := map[pgtype.UUID]saved{}
		var shared, sharedVariant pgtype.UUID // the recipe of the shared dish
		store := func(dish *tasks.PlannedDish) (id pgtype.UUID, err error) {
			switch {
			case dish.Saved != nil:
				now, ok := dishes[dish.Saved.VariantID]
				if !ok { // deleted while the model worked
					return id, stays("changed")
				}
				if err := id.Scan(dish.Saved.VariantID); err != nil {
					return id, err
				}
				if dish == &meal.PlannedDish {
					shared, sharedVariant = now.recipe, id
				}
				byVariant[id] = saved{dish.Saved.Title, now.dish}
			case dish.New != nil:
				content, times, err := forStoring(dish.New.Content, dish.New.Times)
				if err != nil {
					return id, err
				}
				var recipe pgtype.UUID
				err = tx.QueryRow(ctx, `select recipe_id, variant_id from public.create_recipe($1, $2, $3, $4, p_step_times => $5)`,
					m.household, dish.New.Title, dish.New.Cover, content, times).Scan(&recipe, &id)
				if err != nil {
					return id, err
				}
				if dish == &meal.PlannedDish {
					shared = recipe
				}
				byVariant[id] = saved{dish.New.Title, dish.New.Content.Dish()}
			default:
				content, times, err := forStoring(dish.Changed.Content, dish.Changed.Times)
				if err != nil {
					return id, err
				}
				var name string
				err = tx.QueryRow(ctx, `select variant_id, variant_name from public.create_recipe_variant($1, $2, $3, $4, $5, $6, (
					select n.id from public.recipe_version n where n.recipe_variant_id = $7 and n.household_id = $1 order by n.version desc limit 1))`,
					m.household, shared, dish.Changed.Name, content, dish.Changed.ChangeNote, times, sharedVariant).Scan(&id, &name)
				if err != nil {
					return id, err
				}
				byVariant[id] = saved{meal.Title(0) + " (" + name + ")", dish.Changed.Content.Dish()}
			}
			return id, nil
		}

		// Who left while the model worked needs no dish.
		type ownDish struct {
			dish   *tasks.PlannedDish
			people []allergy.Eater // as they are now
		}
		var owns []ownDish
		eating := without(members, leftOut)
		for i := range meal.Own {
			own := ownDish{dish: &meal.Own[i]}
			ids := idsOf(own.dish.Eaters)
			isIn := func(now allergy.Eater) bool { return slices.Contains(ids, now.ID) }
			for _, now := range members {
				if isIn(now) {
					own.people = append(own.people, now)
				}
			}
			if own.people != nil {
				owns = append(owns, own)
				eating = slices.DeleteFunc(slices.Clone(eating), isIn)
			}
		}
		first := &meal.PlannedDish
		if len(eating) == 0 && len(owns) > 0 && !slices.ContainsFunc(owns, func(own ownDish) bool { return own.dish.Changed != nil }) {
			// Nobody is left for the shared dish, and no other is made from it. The plan would put the first own dish in its
			// place, and leave its recipe behind.
			first, eating, owns = owns[0].dish, owns[0].people, owns[1:]
		}

		one := spec{PlannedOn: meal.Date, Meal: meal.Meal, Replaces: replaces, LeftOut: leftOut}
		var err error
		if one.VariantID, err = store(first); err != nil {
			return err
		}
		for _, own := range owns {
			id, err := store(own.dish)
			if err != nil {
				return err
			}
			one.OwnDishes = append(one.OwnDishes, spec{ForPeople: idsOf(own.people), VariantID: id})
		}
		raw, err := json.Marshal([]spec{one})
		if err != nil {
			return err
		}
		type result struct {
			Planned bool
			Kept    *string
		}
		planned, err := rows[result](ctx, tx, `select planned, kept from public.plan_meals($1, $2)`, m.household, raw)
		if err != nil {
			return err
		}
		if len(planned) == 0 || !planned[0].Planned {
			why := "changed"
			if len(planned) > 0 && planned[0].Kept != nil {
				why = *planned[0].Kept
			}
			return stays(why)
		}

		now, err := rows[plannedMeal](ctx, tx, mealsWhere+`e.planned_on = $2 and e.meal = $3 order by e.dish`,
			m.household, meal.Date, meal.Meal)
		if err != nil {
			return err
		}
		blocked := -1
		for _, entry := range now {
			eaters := members
			if entry.Eaters != nil {
				eaters = pick(members, &entry.Eaters)
			}
			recipe, ok := byVariant[entry.VariantID]
			if !ok {
				return errors.New("a planned dish isn't one of those asked for")
			}
			to.Dishes = append(to.Dishes, aiDish{
				entry.Dish, entry.ID, entry.VariantID, recipe.title, idsOf(eaters), newChecks(eaters, allergy.Check(recipe.dish, eaters)),
			})
			if blocked < 0 && !tasks.Suits(eaters)(recipe.dish) {
				blocked = len(to.Dishes) - 1
			}
		}
		if blocked >= 0 {
			to.Title, to.Checks = &to.Dishes[blocked].Title, to.Dishes[blocked].Checks
			for i := range to.Dishes {
				to.Dishes[i].ID, to.Dishes[i].VariantID = pgtype.UUID{}, pgtype.UUID{} // gone with the savepoint
			}
			return stays("allergy")
		}
		to.Planned, to.ID, to.VariantID, to.Checks = true, to.Dishes[0].ID, to.Dishes[0].VariantID, to.Dishes[0].Checks
		return nil
	})
	if err != nil && !errors.Is(err, errStays) && problemFor(err).Code == "invalid_request" {
		// The model's answer can't be stored, such as a title of spaces only. The other meals can.
		s.log.ErrorContext(ctx, "the database refused a planned meal", "id", requestID(ctx), "error", db.SafeError(err))
		err = stays("failed")
	}
	if errors.Is(err, errStays) {
		return nil
	}
	return err
}
