package api

import (
	"context"
	"encoding/json"
	"math"
	"net/http"
	"slices"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// eaterPart is how many servings of a dish someone takes, 0.5 to 2 in quarters. It doesn't say where that comes from.
type eaterPart struct {
	UserID pgtype.UUID `json:"user_id"`
	Part   float64     `json:"part"`
	// workedOut is the part without what they changed themselves for this meal.
	workedOut float64
}

// isPart checks a size someone chose. Null is none.
func isPart(size *float64) bool {
	return size == nil || *size >= 0.5 && *size <= 2 && *size*4 == math.Trunc(*size*4)
}

// readMeals reads dishes of the plan, with who takes how much of them and what to cook.
func readMeals(ctx context.Context, tx db.Tx, m member, where db.SQL, args ...any) ([]plannedMeal, error) {
	meals, err := rows[plannedMeal](ctx, tx, mealsWhere+where, append([]any{m.household}, args...)...)
	if err != nil || len(meals) == 0 {
		return meals, err
	}
	var variants, ids []pgtype.UUID
	for _, meal := range meals {
		variants, ids = append(variants, meal.VariantID), append(ids, meal.ID)
	}
	kcal, err := caloriesOf(ctx, tx, m, variants)
	if err != nil {
		return nil, err
	}
	perServing := make([]*float64, len(meals))
	for i, meal := range meals {
		perServing[i] = kcal[meal.VariantID]
	}
	type part struct {
		EntryID, UserID pgtype.UUID
		WorkedOut       float64
		Changed         *float64
	}
	found, err := rows[part](ctx, tx, `
		select w.entry_id, w.user_id, coalesce((e.cooked_parts ->> w.user_id::text)::numeric, w.part)::float8 as worked_out,
			own.part::float8 as changed
		from private.worked_out_parts($2, $3) w
		join public.meal_plan_entry e on e.id = w.entry_id
		join public.member m on m.household_id = e.household_id and m.user_id = w.user_id
		left join public.meal_portion own on own.household_id = e.household_id and own.user_id = w.user_id
			and own.planned_on = e.planned_on and own.meal = e.meal and own.recipe_variant_id is not distinct from e.recipe_variant_id
		where e.household_id = $1
		order by m.joined_at, m.user_id`, m.household, ids, perServing)
	if err != nil {
		return nil, err
	}
	of := map[pgtype.UUID][]eaterPart{}
	for _, p := range found {
		one := eaterPart{p.UserID, p.WorkedOut, p.WorkedOut}
		if p.Changed != nil {
			one.Part = *p.Changed
		}
		of[p.EntryID] = append(of[p.EntryID], one)
	}
	for i := range meals {
		meal := &meals[i]
		meal.Parts = append([]eaterPart{}, of[meal.ID]...)
		if meal.ToCook == 0 {
			eaters := make([]allergy.Eater, len(meal.Parts))
			for j, p := range meal.Parts {
				eaters[j].Portion = p.Part
			}
			meal.ToCook = allergy.Servings(eaters)
		}
	}
	return meals, nil
}

// readMeal is the first of them, or gone.
func readMeal(ctx context.Context, tx db.Tx, m member, where db.SQL, args ...any) (*plannedMeal, error) {
	meals, err := readMeals(ctx, tx, m, where, args...)
	if err != nil {
		return nil, err
	}
	if len(meals) == 0 {
		return nil, gone
	}
	return &meals[0], nil
}

// caloriesOf is what one serving of each variant has now: kcal in per_serving. One without numbers isn't in it.
func caloriesOf(ctx context.Context, tx db.Tx, m member, variants []pgtype.UUID) (map[pgtype.UUID]*float64, error) {
	type version struct {
		VariantID pgtype.UUID
		Content   json.RawMessage
	}
	found, err := rows[version](ctx, tx, `
		select distinct on (recipe_variant_id) recipe_variant_id as variant_id, content from public.recipe_version
		where household_id = $1 and recipe_variant_id = any($2) order by recipe_variant_id, version desc`, m.household, variants)
	if err != nil {
		return nil, err
	}
	contents := make([]tasks.Content, len(found))
	for i, v := range found {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) == nil { // else it has no numbers
			contents[i] = c
		}
	}
	known, err := readFoods(ctx, tx, m, contents)
	if err != nil {
		return nil, err
	}
	kcal := map[pgtype.UUID]*float64{}
	for i, v := range found {
		if facts := nutrition.Of(known.dish(contents[i]), known.estimates); facts != nil && facts.PerServing != nil {
			kcal[v.VariantID] = &facts.PerServing.Kcal
		}
	}
	return kcal, nil
}

// keepParts stores what a cooked dish is shared out by: a goal, a portion or the recipe may change later. Marked cooked
// again, it has the same. What someone takes more or less isn't in it, so they can still change that at the table.
func keepParts(ctx context.Context, tx db.Tx, m member, id pgtype.UUID) error {
	dish, err := readMeal(ctx, tx, m, `e.id = $2`, id)
	if err != nil {
		return err
	}
	parts := map[string]float64{}
	for _, p := range dish.Parts {
		parts[p.UserID.String()] = p.workedOut
	}
	_, err = tx.Exec(ctx, `
		update public.meal_plan_entry set to_cook = $3, cooked_parts = $4
		where id = $2 and household_id = $1`, m.household, id, dish.ToCook, parts)
	return err
}

// setPart is for someone who takes more or less of a dish at this meal. Null goes back to what is worked out.
func (s *api) setPart(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Part opt[float64] `json:"part"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Part.Sent || !isPart(body.Part.Value) {
		return invalid("part must be 0.5 to 2 in steps of 0.25, or null.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := lockPlan(ctx, tx, m); err != nil {
			return nil, err
		}
		dish, err := readMeal(ctx, tx, m, `e.id = $2`, id)
		if err != nil {
			return nil, err
		}
		if !slices.ContainsFunc(dish.Parts, func(p eaterPart) bool { return p.UserID == m.user }) {
			return nil, changed // they don't eat it (any more)
		}
		if body.Part.Value == nil {
			_, err = tx.Exec(ctx, `
				delete from public.meal_portion where household_id = $1 and user_id = $2 and planned_on = $3 and meal = $4`,
				m.household, m.user, dish.PlannedOn, dish.Meal)
		} else {
			_, err = tx.Exec(ctx, `
				insert into public.meal_portion as p (household_id, planned_on, meal, recipe_variant_id, part) values ($1, $2, $3, $4, $5::float8::numeric)
				on conflict (household_id, user_id, planned_on, meal) do update set
					recipe_variant_id = excluded.recipe_variant_id, part = excluded.part
				where (p.recipe_variant_id, p.part) is distinct from (excluded.recipe_variant_id, excluded.part)`,
				m.household, dish.PlannedOn, dish.Meal, dish.VariantID, *body.Part.Value)
		}
		if err != nil {
			return nil, err
		}
		return readMeal(ctx, tx, m, `e.id = $2`, id)
	})
}
