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

// plannedMeal is a dish of a meal in the plan. Most meals have one.
type plannedMeal struct {
	ID        pgtype.UUID `json:"id"`
	PlannedOn pgtype.Date `json:"planned_on"`
	Meal      string      `json:"meal"`       // breakfast, lunch, dinner or snack
	Dish      int         `json:"dish"`       // 0: the shared one, 1 and 2: someone's own
	VariantID pgtype.UUID `json:"variant_id"` // null when the recipe was deleted
	// Servings is what to cook when someone chose it. Null: everyone's parts together.
	Servings *int `json:"servings"`
	// LeftOut are the members who don't eat at this meal. Whoever joins later isn't one of them, nor is whoever has an
	// own dish.
	LeftOut []pgtype.UUID `json:"left_out"`
	// ForPeople are those an own dish is for. Null for the shared one.
	ForPeople []pgtype.UUID `json:"for_people"`
	// Eaters are who eats this dish, and for a cooked one those who were there. Null: everyone.
	Eaters   []pgtype.UUID `json:"eaters"`
	CookedAt *stamp        `json:"cooked_at"`
	// ReadyAt is null for the household's usual time, unless there is none for this meal: NoReadyTime.
	ReadyAt     *string `json:"ready_at"`
	NoReadyTime bool    `json:"no_ready_time"`
	// CookID is whose phone says when to start. Null: everyone's.
	CookID pgtype.UUID `json:"cook_id"`
	// CookedAmount is what the whole cooked dish came to, in CookedUnit, g or ml, to share it out. Null: nobody said.
	CookedAmount *int    `json:"cooked_amount"`
	CookedUnit   *string `json:"cooked_unit"`
	// CookedServings is how many were really cooked. Null: as many as ToCook.
	CookedServings *int `json:"cooked_servings"`
	// Parts are who takes how much, and ToCook is for how many servings to cook. readMeals fills both in.
	Parts  []eaterPart `json:"parts" db:"-"`
	ToCook int         `json:"to_cook"`
}

// mealsWhere reads dishes with their people, who are worked out in one place: private.dish_people. to_cook is 0 while it
// has to be worked out.
const mealsWhere = `
	select e.id, e.planned_on, e.meal, e.dish, e.recipe_variant_id as variant_id, e.servings, p.left_out, p.for_people, p.eaters,
		e.cooked_at, to_char(e.ready_at, 'HH24:MI') as ready_at, e.no_ready_time, e.cook_id,
		e.cooked_amount, e.cooked_unit, e.cooked_servings, coalesce(e.servings, e.to_cook, 0) as to_cook
	from public.meal_plan_entry e cross join lateral private.dish_people(e) p
	where e.household_id = $1 and `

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

func isNull(id pgtype.UUID) bool { return !id.Valid }

// checkLeftOut is for who doesn't eat. Older apps send who does.
func checkLeftOut(leftOut, eaters *[]pgtype.UUID) error {
	if leftOut == nil {
		return nil
	}
	if eaters != nil {
		return invalid("Send left_out or eaters, not both.")
	}
	if slices.ContainsFunc(*leftOut, isNull) {
		return invalid("left_out must be a list of members' ids.")
	}
	return nil
}

// plan refuses an app that doesn't say it knows of several dishes at a meal. It would show one of them, as everyone's, and
// nobody would see whose allergy another one breaks.
func (s *api) plan(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	from, err := parseDay(r.URL.Query().Get("from"))
	if err != nil {
		return invalid("from must be a day, such as 2026-10-30.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := readMeals(ctx, tx, m, `e.planned_on >= $2
			order by e.planned_on, array_position(array['breakfast', 'lunch', 'dinner', 'snack'], e.meal), e.dish`, from.Date)
		if err == nil && !showsDishes(r) && slices.ContainsFunc(list, func(m plannedMeal) bool { return m.Dish > 0 }) {
			return nil, updateApp
		}
		return map[string][]plannedMeal{"meals": list}, err
	})
}

func showsDishes(r *http.Request) bool { return r.URL.Query().Get("dishes") == "all" }

// refuseOld does the same for an app that changes a meal by the id of a dish. It may have read the plan before there was
// another dish, and wouldn't show what its change does to that one. Call it with the plan locked.
func refuseOld(ctx context.Context, tx db.Tx, r *http.Request, m member, ids ...pgtype.UUID) error {
	if showsDishes(r) {
		return nil
	}
	var hasOwn bool
	err := tx.QueryRow(ctx, `
		select exists (select from public.meal_plan_entry e join public.meal_plan_entry own using (household_id, planned_on, meal)
			where household_id = $1 and e.id = any($2) and own.dish > 0)`, m.household, ids).Scan(&hasOwn)
	if err == nil && hasOwn {
		return updateApp
	}
	return err
}

// dishChoice is a recipe for a dish, or ID: one that is there already, as it is.
type dishChoice struct {
	ID        *pgtype.UUID `json:"id,omitempty"`
	VariantID *pgtype.UUID `json:"variant_id,omitempty"`
	Servings  opt[int]     `json:"servings,omitzero"`
}

func (c dishChoice) check() error {
	if (c.ID != nil && c.ID.Valid) == (c.VariantID != nil && c.VariantID.Valid) {
		return invalid("Every meal needs planned_on, meal and variant_id, and every dish a variant_id, or the id of one that stays.")
	}
	return nil
}

// entries are the ids of a meal's dishes: a list, one alone, or null.
type entries []pgtype.UUID

func (e *entries) UnmarshalJSON(raw []byte) error {
	if raw[0] == '[' {
		return json.Unmarshal(raw, (*[]pgtype.UUID)(e))
	}
	var one *pgtype.UUID
	if err := json.Unmarshal(raw, &one); err != nil || one == nil {
		return err
	}
	*e = entries{*one}
	return nil
}

// planMeals puts saved recipes in the plan, all dishes of a meal together. A meal is only replaced while it is still
// the one the phone saw.
func (s *api) planMeals(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	type ownDish struct {
		dishChoice
		ForPeople *[]pgtype.UUID   `json:"for_people,omitempty"`
		CookID    opt[pgtype.UUID] `json:"cook_id,omitzero"`
	}
	type choice struct {
		PlannedOn *day   `json:"planned_on"`
		Meal      string `json:"meal"`
		dishChoice
		LeftOut   *[]pgtype.UUID `json:"left_out"`
		Eaters    *[]pgtype.UUID `json:"eaters"` // older apps
		Replaces  opt[entries]   `json:"replaces"`
		OwnDishes []ownDish      `json:"own_dishes"`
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
		if c.PlannedOn == nil {
			return invalid("Every meal needs planned_on, meal and variant_id.")
		}
		if err := c.dishChoice.check(); err != nil {
			return err
		}
		if !c.Replaces.Sent {
			// Without it, a phone that forgets to say what it saw would overwrite what others planned.
			return invalid("Every meal needs replaces: the ids of the dishes it replaces, or null for an empty place.")
		}
		if c.Replaces.Value != nil && slices.ContainsFunc(*c.Replaces.Value, isNull) {
			return invalid("replaces must be a list of ids.")
		}
		if err := checkLeftOut(c.LeftOut, c.Eaters); err != nil {
			return err
		}
		if err := c.readyBy.check(); err != nil {
			return err
		}
		if len(c.OwnDishes) > 0 && c.Eaters != nil {
			return invalid("Send left_out with own_dishes, not eaters.")
		}
		for _, own := range c.OwnDishes {
			if err := own.check(); err != nil {
				return err
			}
			if own.ForPeople != nil && slices.ContainsFunc(*own.ForPeople, isNull) {
				return invalid("for_people must be a list of members' ids.")
			}
		}
	}
	meals, err := json.Marshal(body.Meals)
	if err != nil {
		return err
	}
	type place struct {
		PlannedOn pgtype.Date `json:"planned_on"`
		Meal      string      `json:"meal"`
		Dish      int         `json:"dish"`
		Planned   bool        `json:"planned"`
		// Kept says why not: "changed" by someone else since, or "cooked" already.
		Kept      *string     `json:"kept"`
		ID        pgtype.UUID `json:"id"`
		VariantID pgtype.UUID `json:"variant_id"`
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[place](ctx, tx, `
			select planned_on, meal, dish, planned, kept, entry_id as id, variant_id from public.plan_meals($1, $2)`, m.household, meals)
		return map[string][]place{"meals": list}, err
	})
}

// editMeal changes what is sent: whether the dish is cooked, who cooks it, and when the whole meal should be ready.
// Whoever sets the time of a dish nobody cooks yet is its cook. A dish that isn't cooked after all, and is for nobody,
// goes: the answer is then the meal's shared dish.
func (s *api) editMeal(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Cooked       opt[bool]   `json:"cooked"`
		CookedAmount opt[int]    `json:"cooked_amount"`
		CookedUnit   opt[string] `json:"cooked_unit"`
		// CookedServings can differ from those planned, and the amount is for all of them.
		CookedServings opt[int] `json:"cooked_servings"`
		readyBy
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	timed := body.ReadyAt.Sent || body.NoReadyTime.Sent
	amount, unit := body.CookedAmount.Value, body.CookedUnit.Value
	if !body.Cooked.Sent && !timed && !body.CookID.Sent && !body.CookedAmount.Sent && !body.CookedServings.Sent {
		return invalid("Send cooked, ready_at, no_ready_time, cook_id, cooked_amount or cooked_servings.")
	}
	if n := body.CookedServings.Value; n != nil && (*n < 1 || *n > 100) {
		return invalid("cooked_servings must be 1 to 100, or null.")
	}
	if (amount == nil) != (unit == nil) || amount != nil && (*amount < 1 || *amount > 50000 || *unit != "g" && *unit != "ml") {
		return invalid("cooked_amount must be 1 to 50000 with a cooked_unit of g or ml, or null.")
	}
	if body.Cooked.Sent && body.Cooked.Value == nil {
		return invalid("cooked must be true or false.")
	}
	if err := body.check(); err != nil {
		return err
	}
	// Not cooked after all: what it came to goes too, unless it is sent again.
	undone := body.Cooked.Value != nil && !*body.Cooked.Value
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := lockPlan(ctx, tx, m); err != nil {
			return nil, err
		}
		if err := refuseOld(ctx, tx, r, m, id); err != nil {
			return nil, err
		}
		type place struct {
			PlannedOn pgtype.Date
			Meal      string
		}
		at, err := row[place](ctx, tx, `
			select planned_on, meal from public.meal_plan_entry where id = $2 and household_id = $1`, m.household, id)
		if err != nil {
			return nil, err
		}
		_, err = tx.Exec(ctx, `
			update public.meal_plan_entry e set
				cooked_at = case when e.id <> $2 or $3::boolean is null then e.cooked_at when $3 then coalesce(e.cooked_at, now()) end,
				ready_at = case when $4 or $6 then $5::time else e.ready_at end,
				no_ready_time = case when $7 then $6 else e.no_ready_time end,
				cook_id = case when e.id <> $2 then e.cook_id when $8 then $9 when $7 then coalesce(e.cook_id, $10) else e.cook_id end,
				cooked_amount = case when $13 and e.id = $2 then $14 else e.cooked_amount end,
				cooked_unit = case when $13 and e.id = $2 then $15 else e.cooked_unit end,
				cooked_servings = case when $16 and e.id = $2 then $17 else e.cooked_servings end,
				to_cook = case when e.id <> $2 or $3 is distinct from false then e.to_cook end,
				cooked_parts = case when e.id <> $2 or $3 is distinct from false then e.cooked_parts end
			where e.household_id = $1 and (e.id = $2 or $7 and e.planned_on = $11 and e.meal = $12)`,
			m.household, id, body.Cooked.Value, body.ReadyAt.Sent, (*string)(body.ReadyAt.Value), body.none(), timed,
			body.CookID.Sent, body.CookID.Value, m.user, at.PlannedOn, at.Meal,
			body.CookedAmount.Sent || undone, amount, unit, body.CookedServings.Sent || undone, body.CookedServings.Value)
		if err != nil {
			return nil, sqlState(err, "23503", invalid("cook_id must be a member of the household."))
		}
		if body.Cooked.Value != nil && !undone {
			if err := keepParts(ctx, tx, m, id); err != nil {
				return nil, err
			}
		}
		if undone {
			// Its people may have left while it was cooked, and then the meal goes on without it.
			if _, err := tx.Exec(ctx, `select private.settle_meal($1, $2, $3)`, m.household, at.PlannedOn, at.Meal); err != nil {
				return nil, err
			}
		}
		return readMeal(ctx, tx, m, `(e.id = $2 or e.dish = 0 and e.planned_on = $3 and e.meal = $4)
			order by e.id = $2 desc limit 1`, id, at.PlannedOn, at.Meal)
	})
}

// lockPlan waits for others who are changing the plan: a dish added meanwhile would miss the meal's new time.
func lockPlan(ctx context.Context, tx db.Tx, m member) error {
	_, err := tx.Exec(ctx, `select private.lock_plan($1)`, m.household)
	return err
}

// removeMeals takes dishes out of the plan. An own dish takes the place of a shared one that goes without it.
func (s *api) removeMeals(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	ids, err := readIDs(w, r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := lockPlan(ctx, tx, m); err != nil {
			return nil, err
		}
		if err := refuseOld(ctx, tx, r, m, ids...); err != nil {
			return nil, err
		}
		_, err := tx.Exec(ctx, `select public.remove_meals($1, $2)`, m.household, ids)
		return nil, err
	})
}
