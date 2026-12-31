package api

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// pantryItem has either an amount (quantity and unit) or a rough level.
type pantryItem struct {
	ID              pgtype.UUID `json:"id"`
	ProductID       pgtype.UUID `json:"product_id"`
	Name            string      `json:"name"`
	Category        *string     `json:"category"`
	Quantity        *float64    `json:"quantity"`
	Unit            *string     `json:"unit"`  // g, kg, ml, l or pc
	Level           *string     `json:"level"` // have, low or out
	ExpiresOn       pgtype.Date `json:"expires_on"`
	ExpiryEstimated bool        `json:"expiry_estimated"`
	// Allergens of its product and those a receipt named, as codes.
	Allergens []allergy.Allergen `json:"allergens"`
}

type pantryItems struct {
	Items []pantryItem `json:"items"`
}

// Of a pantry_item i and its product p.
const pantryColumns = `i.id, i.product_id, p.canonical_name as name, p.category, i.quantity, i.unit, i.level, i.expires_on, i.expiry_estimated,
	p.allergens || i.allergens as allergens`

// withNames adds the allergens that the items' names say, and spells all of them as codes.
func withNames(list []pantryItem) []pantryItem {
	for i, item := range list {
		tags := make([]string, len(item.Allergens))
		for j, a := range item.Allergens {
			tags[j] = string(a)
		}
		list[i].Allergens = allergy.Tags(item.Name, tags)
	}
	return list
}

// pantry leaves out what has no use: food that ran out shows once, and not at all when there is more of it.
// Otherwise the list would only ever grow.
func (s *api) pantry(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[pantryItem](ctx, tx, `
			select `+pantryColumns+`
			from (
				select i.*,
					first_value(i.id) over (partition by i.product_id order by private.is_out(i.quantity, i.level), i.updated_at desc, i.id) as best
				from public.pantry_item i where i.household_id = $1
			) i
			join public.product p on p.id = i.product_id
			where not private.is_out(i.quantity, i.level) or i.id = i.best
			order by i.expires_on nulls last, p.canonical_name, i.id`, m.household)
		return pantryItems{withNames(list)}, err
	})
}

type pantryEvent struct {
	ID             pgtype.UUID `json:"id"`
	Reason         string      `json:"reason"` // bought, cooked, used, thrown_away or corrected
	Change         *float64    `json:"change"`
	Unit           *string     `json:"unit"`
	Level          *string     `json:"level"`
	QuantityBefore *float64    `json:"quantity_before"`
	UnitBefore     *string     `json:"unit_before"`
	LevelBefore    *string     `json:"level_before"`
	UserID         pgtype.UUID `json:"user_id"`
	OccurredAt     stamp       `json:"occurred_at"`
	FromList       bool        `json:"from_list"` // bought by ticking it
}

func (s *api) pantryEvents(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	limit := 10
	if text := r.URL.Query().Get("limit"); text != "" {
		if limit, err = strconv.Atoi(text); err != nil || limit < 1 || limit > 100 {
			return invalid("limit must be 1 to 100.")
		}
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := mustExist(ctx, tx, `select from public.pantry_item where id = $1 and household_id = $2`, id, m.household); err != nil {
			return nil, err
		}
		list, err := rows[pantryEvent](ctx, tx, `
			select id, reason, change, unit, level, quantity_before, unit_before, level_before, user_id, occurred_at,
				shopping_list_item_id is not null as from_list
			from public.pantry_event where pantry_item_id = $1 and household_id = $2
			order by occurred_at desc, id limit $3`, id, m.household, limit)
		return map[string][]pantryEvent{"events": list}, err
	})
}

// mustExist answers "gone" when the query finds nothing.
func mustExist(ctx context.Context, tx db.Tx, sql db.SQL, args ...any) error {
	tag, err := tx.Exec(ctx, sql, args...)
	if err == nil && tag.RowsAffected() == 0 {
		return gone
	}
	return err
}

func (s *api) editPantryItem(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	// Only what is sent changes, and "expires_on": null asks for the estimate.
	var body struct {
		Quantity  opt[float64] `json:"quantity,omitzero"`
		Unit      opt[string]  `json:"unit,omitzero"`
		Level     opt[string]  `json:"level,omitzero"`
		ExpiresOn opt[day]     `json:"expires_on,omitzero"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Quantity.Sent && !body.Unit.Sent && !body.Level.Sent && !body.ExpiresOn.Sent {
		return invalid("Send quantity, unit, level or expires_on.")
	}
	changes, err := json.Marshal(body)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		item, err := row[pantryItem](ctx, tx, `
			select `+pantryColumns+`
			from public.edit_pantry_item($1, $2) i join public.product p on p.id = i.product_id`, id, changes)
		if err != nil {
			return nil, err
		}
		return withNames([]pantryItem{*item})[0], nil
	})
}

func (s *api) deletePantryItem(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.deleteOne(w, r, session, `delete from public.pantry_item where id = $1 and household_id = $2`)
}

// deleteOne runs a delete by id and household. What is gone already is fine: that is what was asked, and the
// phone may be asking again because the first answer got lost.
func (s *api) deleteOne(w http.ResponseWriter, r *http.Request, session auth.Session, sql db.SQL) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, sql, id, m.household)
		return nil, err
	})
}

// changePantry saves several changes together, or none. The phone makes the batch's id, so sending the same
// request again changes nothing.
func (s *api) changePantry(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	batch, err := pathID(r)
	if err != nil {
		return err
	}
	// change_pantry() says what each action needs.
	type change struct {
		Action          string      `json:"action"`
		ItemID          pgtype.UUID `json:"item_id,omitzero"`
		ProductID       pgtype.UUID `json:"product_id,omitzero"`
		Name            *string     `json:"name,omitempty"`
		Quantity        *float64    `json:"quantity,omitempty"`
		Unit            *string     `json:"unit,omitempty"`
		Level           *string     `json:"level,omitempty"`
		ExpiresOn       *day        `json:"expires_on,omitempty"`
		ExpiryEstimated bool        `json:"expiry_estimated,omitempty"`
	}
	var body struct {
		Changes []change `json:"changes"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if len(body.Changes) == 0 {
		return invalid("changes must be a list of 1 to 60.")
	}
	changes, err := json.Marshal(body.Changes)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		found, err := tx.Query(ctx, `select id from public.change_pantry($1, $2, $3)`, m.household, batch, changes)
		if err != nil {
			return nil, err
		}
		ids, err := pgx.CollectRows(found, pgx.RowTo[pgtype.UUID])
		if err != nil {
			return nil, err
		}
		// In a query of its own: the one above doesn't see the products it made.
		list, err := rows[pantryItem](ctx, tx, `
			select `+pantryColumns+`
			from public.pantry_item i join public.product p on p.id = i.product_id
			where i.id = any($1) order by array_position($1, i.id)`, ids)
		return pantryItems{withNames(list)}, err
	})
}

func (s *api) undoPantryChanges(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	batch, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		var undone int
		err := tx.QueryRow(ctx, `select public.undo_pantry_changes($1)`, batch).Scan(&undone)
		return map[string]int{"undone": undone}, err
	})
}
