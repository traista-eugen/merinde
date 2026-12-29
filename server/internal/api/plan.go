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
	// ReadyAt is null for the household's usual time, unless there is none for this meal: NoReadyTime.
	ReadyAt     *string `json:"ready_at"`
	NoReadyTime bool    `json:"no_ready_time"`
	// CookID is whose phone says when to start. Null: everyone's.
	CookID pgtype.UUID `json:"cook_id"`
}

const mealColumns = `id, planned_on, meal, recipe_variant_id as variant_id, servings,
	private.left_out(household_id, left_out, created_at) as left_out,
	private.eaters(household_id, private.left_out(household_id, left_out, created_at), cooked_at) as eaters, cooked_at,
	to_char(ready_at, 'HH24:MI') as ready_at, no_ready_time, cook_id`

// readyBy is when a meal should be ready and who cooks it: the keys that are sent.
type readyBy struct {
	ReadyAt     opt[clock]       `json:"ready_at,omitzero"`
	NoReadyTime opt[bool]        `json:"no_ready_time,omitzero"`
	CookID      opt[pgtype.UUID] `json:"cook_id,omitzero"`
}

func (r readyBy) none() bool { return r.NoReadyTime.Value != nil && *r.NoReadyTime.Value }

func (r readyBy) check() error {
	if r.none() && r.ReadyAt.Value != nil {
		return invalid("Send a time in ready_at or no_ready_time, not both.")
	}
	return nil
}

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
		// For Undo. Without them a meal keeps those of the one it replaces.
		readyBy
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
		if err := c.check(); err != nil {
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

// editMeal changes what is sent: whether it is cooked, when it should be ready, who cooks. Whoever sets the time of a
// meal nobody cooks yet is its cook.
func (s *api) editMeal(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Cooked opt[bool] `json:"cooked"`
		readyBy
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	timed := body.ReadyAt.Sent || body.NoReadyTime.Sent
	if !body.Cooked.Sent && !timed && !body.CookID.Sent {
		return invalid("Send cooked, ready_at, no_ready_time or cook_id.")
	}
	if body.Cooked.Sent && body.Cooked.Value == nil {
		return invalid("cooked must be true or false.")
	}
	if err := body.check(); err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		meal, err := row[plannedMeal](ctx, tx, `
			update public.meal_plan_entry set
				cooked_at = case when $3::boolean is null then cooked_at when $3 then coalesce(cooked_at, now()) end,
				ready_at = case when $4 or $6 then $5::time else ready_at end,
				no_ready_time = case when $7 then $6 else no_ready_time end,
				cook_id = case when $8 then $9 when $7 then coalesce(cook_id, $10) else cook_id end
			where id = $1 and household_id = $2
			returning `+mealColumns, id, m.household, body.Cooked.Value, body.ReadyAt.Sent, (*string)(body.ReadyAt.Value), body.none(),
			timed, body.CookID.Sent, body.CookID.Value, m.user)
		return meal, sqlState(err, "23503", invalid("cook_id must be a member of the household."))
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
