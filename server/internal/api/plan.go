package api

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

type plannedMeal struct {
	ID        pgtype.UUID `json:"id"`
	PlannedOn pgtype.Date `json:"planned_on"`
	Meal      string      `json:"meal"`       // breakfast, lunch, dinner or snack
	VariantID pgtype.UUID `json:"variant_id"` // null when the recipe was deleted
	Servings  *int        `json:"servings"`
	// LeftOut are the members who don't eat it. Whoever joins later isn't one of them.
	LeftOut []pgtype.UUID `json:"left_out"`
	// Eaters are the others, for older apps, and for a cooked meal those who were there. Null: everyone.
	Eaters   []pgtype.UUID `json:"eaters"`
	CookedAt *stamp        `json:"cooked_at"`
}

const mealColumns = `id, planned_on, meal, recipe_variant_id as variant_id, servings,
	private.left_out(household_id, left_out, created_at) as left_out,
	private.eaters(household_id, private.left_out(household_id, left_out, created_at), cooked_at) as eaters, cooked_at`

// checkLeftOut is for who doesn't eat. Older apps send who does.
func checkLeftOut(leftOut, eaters *[]pgtype.UUID) error {
	if leftOut == nil {
		return nil
	}
	if eaters != nil {
		return invalid("Send left_out or eaters, not both.")
	}
	if slices.ContainsFunc(*leftOut, func(id pgtype.UUID) bool { return !id.Valid }) {
		return invalid("left_out must be a list of members' ids.")
	}
	return nil
}

func (s *api) plan(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	from, err := parseDay(r.URL.Query().Get("from"))
	if err != nil {
		return invalid("from must be a day, such as 2026-10-30.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[plannedMeal](ctx, tx, `
			select `+mealColumns+` from public.meal_plan_entry
			where household_id = $1 and planned_on >= $2
			order by planned_on, array_position(array['breakfast', 'lunch', 'dinner', 'snack'], meal)`, m.household, from.Date)
		return map[string][]plannedMeal{"meals": list}, err
	})
}

// planMeals puts saved recipes in the plan. A meal is only replaced while it is still the one the phone saw.
func (s *api) planMeals(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	type choice struct {
		PlannedOn *day             `json:"planned_on"`
		Meal      string           `json:"meal"`
		VariantID pgtype.UUID      `json:"variant_id"`
		Servings  *int             `json:"servings"`
		LeftOut   *[]pgtype.UUID   `json:"left_out"`
		Eaters    *[]pgtype.UUID   `json:"eaters"` // older apps
		Replaces  opt[pgtype.UUID] `json:"replaces"`
	}
	var body struct {
		Meals []choice `json:"meals"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if len(body.Meals) < 1 || len(body.Meals) > 28 {
		return invalid("meals must be a list of 1 to 28.")
	}
	for _, c := range body.Meals {
		if c.PlannedOn == nil || !c.VariantID.Valid {
			return invalid("Every meal needs planned_on, meal and variant_id.")
		}
		if !c.Replaces.Sent {
			// Without it, a phone that forgets to say what it saw would overwrite what others planned.
			return invalid("Every meal needs replaces: the id of the one it replaces, or null for an empty place.")
		}
		if err := checkLeftOut(c.LeftOut, c.Eaters); err != nil {
			return err
		}
	}
	meals, err := json.Marshal(body.Meals)
	if err != nil {
		return err
	}
	type place struct {
		PlannedOn pgtype.Date `json:"planned_on"`
		Meal      string      `json:"meal"`
		Planned   bool        `json:"planned"`
		// Kept says why not: "changed" by someone else since, or "cooked" already.
		Kept      *string     `json:"kept"`
		ID        pgtype.UUID `json:"id"`
		VariantID pgtype.UUID `json:"variant_id"`
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[place](ctx, tx, `
			select planned_on, meal, planned, kept, entry_id as id, variant_id from public.plan_meals($1, $2)`, m.household, meals)
		return map[string][]place{"meals": list}, err
	})
}

func (s *api) markCooked(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Cooked *bool `json:"cooked"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if body.Cooked == nil {
		return invalid("cooked must be true or false.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		return row[plannedMeal](ctx, tx, `
			update public.meal_plan_entry set cooked_at = case when $3 then coalesce(cooked_at, now()) end
			where id = $1 and household_id = $2
			returning `+mealColumns, id, m.household, *body.Cooked)
	})
}

func (s *api) removeMeals(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	ids, err := readIDs(w, r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, `delete from public.meal_plan_entry where id = any($1) and household_id = $2`, ids, m.household)
		return nil, err
	})
}
