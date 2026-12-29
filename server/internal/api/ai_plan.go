package api

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// slot is a meal to plan, and the entry the phone shows there now.
type slot struct {
	PlannedOn *day             `json:"planned_on"`
	Meal      string           `json:"meal"`
	Replaces  opt[pgtype.UUID] `json:"replaces"`
}

type mealKey struct{ date, meal string }

func (s slot) key() mealKey { return mealKey{s.PlannedOn.Time.Format(time.DateOnly), s.Meal} }

// aiMeal is what became of a meal, in the order they were asked for.
type aiMeal struct {
	PlannedOn string `json:"planned_on"`
	Meal      string `json:"meal"`
	Planned   bool   `json:"planned"`
	// Kept says why not: "changed" by someone else since, "cooked" already, or "allergy": what the model wanted
	// goes against someone's, so it isn't saved.
	Kept *string `json:"kept"`
	// ID and VariantID of the new entry.
	ID        pgtype.UUID `json:"id"`
	VariantID pgtype.UUID `json:"variant_id"`
	// Title of a meal kept for an allergy.
	Title *string `json:"title"`
	// Checks of what was planned, or wasn't for an allergy. Empty for a meal that stayed as it was.
	Checks []memberCheck `json:"checks"`
}

type aiPlan struct {
	Meals  []aiMeal `json:"meals"`
	Eaters []string `json:"eaters"`
}

func checkSlots(meals []slot) error {
	if len(meals) < 1 || len(meals) > 28 {
		return invalid("meals must be a list of 1 to 28.")
	}
	seen := map[mealKey]bool{}
	for _, m := range meals {
		if m.PlannedOn == nil || !slices.Contains(tasks.Meals, m.Meal) {
			return invalid("Every meal needs planned_on, and a meal that is breakfast, lunch, dinner or snack.")
		}
		if !m.Replaces.Sent {
			return invalid("Every meal needs replaces: the id of the one it replaces, or null for an empty place.")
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

// recipesFor lists saved recipes to reuse: favourites first, then the latest. One that goes against an eater's
// allergy isn't offered at all.
func recipesFor(ctx context.Context, tx db.Tx, m member, eaters []allergy.Eater, used []pgtype.UUID) ([]tasks.SavedRecipe, error) {
	type variant struct {
		ID          pgtype.UUID
		Title       string
		Name        string
		IsFavourite bool
		Content     json.RawMessage
	}
	found, err := rows[variant](ctx, tx, `
		select v.id, r.title, v.name, v.is_favourite, n.content
		from public.recipe_variant v
		join public.recipe r on r.id = v.recipe_id
		cross join lateral (
			select content from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
		) n
		where v.household_id = $1 and v.id <> all($2)
		order by v.is_favourite desc, v.updated_at desc, v.id
		limit 100`, m.household, used)
	if err != nil {
		return nil, err
	}
	checker := allergy.NewChecker(eaters)
	cantHave := map[allergy.Allergen]bool{}
	for _, e := range eaters {
		for _, text := range e.Allergies {
			for _, a := range allergy.For(text) {
				cantHave[a] = true
			}
		}
	}
	var list []tasks.SavedRecipe
	for _, v := range found {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) != nil {
			continue
		}
		// Nobody is sure that the unsure ones aren't in it, and the plan has no way to say so.
		if len(checker.Check(c.Dish()).Conflicts) > 0 || slices.ContainsFunc(c.Unsure, func(a allergy.Allergen) bool { return cantHave[a] }) {
			continue
		}
		title := v.Title
		if v.Name != "Original" {
			title += " (" + v.Name + ")"
		}
		list = append(list, tasks.SavedRecipe{VariantID: v.ID.String(), Title: title, Favourite: v.IsFavourite, Dish: c.Dish()})
	}
	return list, nil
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
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if err := checkLeftOut(body.LeftOut, body.Eaters); err != nil {
		return err
	}
	if err := checkSlots(body.Meals); err != nil {
		return err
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
				var replaces pgtype.UUID
				if one.Replaces.Value != nil {
					replaces = *one.Replaces.Value
				}
				var now planEntry
				if dishes := at[one.key()]; len(dishes) > 0 {
					now = dishes[0]
				}
				switch {
				case now.Cooked:
					kept[one.key()] = "cooked"
				case now.ID != replaces || len(at[one.key()]) > 1: // one id is a meal with one dish
					kept[one.key()] = "changed"
				default:
					asked[one.key()] = true
				}
			}
			in.Days = daysOf(asked)
			in.Servings = min(len(eaters), 20)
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
			in.Saved, err = recipesFor(ctx, tx, m, eaters, used)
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
			return savePlan(ctx, tx, m, leftOut, body.Meals, made.Meals, kept)
		}, nil
	})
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
func savePlan(ctx context.Context, tx db.Tx, m member, leftOut []pgtype.UUID, asked []slot, meals []tasks.PlannedMeal, kept map[mealKey]string) (any, error) {
	members, err := everyone(ctx, tx, m)
	if err != nil {
		return nil, err
	}
	eaters := without(members, leftOut)
	checker := allergy.NewChecker(eaters)
	answer := aiPlan{Eaters: idsOf(eaters), Meals: make([]aiMeal, len(asked))}
	place := map[mealKey]*aiMeal{}
	replaces := map[mealKey]*pgtype.UUID{}
	for i, one := range asked {
		key := one.key()
		answer.Meals[i] = aiMeal{PlannedOn: key.date, Meal: key.meal, Checks: []memberCheck{}}
		if why, ok := kept[key]; ok {
			answer.Meals[i].Kept = &why
		}
		place[key], replaces[key] = &answer.Meals[i], one.Replaces.Value
	}

	dishes, err := dishesOf(ctx, tx, m, meals)
	if err != nil {
		return nil, err
	}
	type planning struct {
		PlannedOn string           `json:"planned_on"`
		Meal      string           `json:"meal"`
		Servings  int              `json:"servings"`
		LeftOut   []pgtype.UUID    `json:"left_out"`
		Replaces  *pgtype.UUID     `json:"replaces"`
		VariantID string           `json:"variant_id,omitempty"`
		Title     string           `json:"title,omitempty"`
		Cover     int              `json:"cover_colour,omitempty"`
		Content   *tasks.Content   `json:"content,omitempty"`
		StepTimes []tasks.StepTime `json:"step_times,omitempty"`
	}
	var list []planning
	for _, meal := range meals {
		key := mealKey{meal.Date, meal.Meal}
		one := planning{PlannedOn: meal.Date, Meal: meal.Meal, Servings: min(max(len(eaters), 1), 20), LeftOut: leftOut, Replaces: replaces[key]}
		var dish allergy.Dish
		var title string
		if meal.Saved != nil {
			now, ok := dishes[meal.Saved.VariantID]
			if !ok { // deleted while the model worked
				place[key].Kept = new("changed")
				continue
			}
			one.VariantID, dish, title = meal.Saved.VariantID, now, meal.Saved.Title
		} else {
			one.Title, one.Cover, one.Content, one.StepTimes = meal.New.Title, meal.New.Cover, &meal.New.Content, meal.New.Times
			dish, title = meal.New.Content.Dish(), meal.New.Title
		}
		result := checker.Check(dish)
		place[key].Checks = newChecks(eaters, result)
		if len(result.Conflicts) > 0 {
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

// dishesOf reads the saved recipes a plan reuses, as they are now, and keeps them from being deleted until it is
// saved.
func dishesOf(ctx context.Context, tx db.Tx, m member, meals []tasks.PlannedMeal) (map[string]allergy.Dish, error) {
	ids := []string{}
	for _, meal := range meals {
		if meal.Saved != nil {
			ids = append(ids, meal.Saved.VariantID)
		}
	}
	dishes := map[string]allergy.Dish{}
	if len(ids) == 0 {
		return dishes, nil
	}
	type variant struct {
		ID      pgtype.UUID
		Content json.RawMessage
	}
	found, err := rows[variant](ctx, tx, `
		select v.id, n.content
		from public.recipe_variant v
		cross join lateral (
			select content from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
		) n
		where v.household_id = $1 and v.id = any($2::uuid[])
		for key share of v`, m.household, ids)
	for _, v := range found {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) == nil {
			dishes[v.ID.String()] = c.Dish()
		}
	}
	return dishes, err
}
