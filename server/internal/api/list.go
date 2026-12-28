package api

import (
	"context"
	"encoding/json"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

type listItem struct {
	ID        pgtype.UUID `json:"id"`
	ProductID pgtype.UUID `json:"product_id"`
	Name      string      `json:"name"`
	Quantity  *float64    `json:"quantity"` // null: some
	Unit      *string     `json:"unit"`
	Category  *string     `json:"category"`
	IsFood    *bool       `json:"is_food"` // null: nobody said
	Checked   bool        `json:"checked"`
	CheckedBy pgtype.UUID `json:"checked_by"`
	CheckedAt *stamp      `json:"checked_at"`
	CreatedBy pgtype.UUID `json:"created_by"`
}

const listColumns = `id, product_id, name, quantity, unit, category, is_food, checked, checked_by, checked_at, created_by`

func (s *api) list(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[listItem](ctx, tx, `
			select `+listColumns+` from public.shopping_list_item where household_id = $1 order by created_at, id`, m.household)
		return map[string][]listItem{"items": list}, err
	})
}

// wanted is a food someone puts on the list.
type wanted struct {
	Name      string      `json:"name"`
	ProductID pgtype.UUID `json:"product_id,omitzero"`
	Quantity  *float64    `json:"quantity,omitempty"`
	Unit      *string     `json:"unit,omitempty"`
	IsFood    *bool       `json:"is_food,omitempty"`
}

// addition is what adding did to one row, for Undo.
type addition struct {
	ID               pgtype.UUID `json:"id"`
	Added            bool        `json:"added"`
	Quantity         *float64    `json:"quantity"`
	PreviousQuantity *float64    `json:"previous_quantity"`
}

type additions struct {
	Additions []addition `json:"additions"`
}

// addToList adds each food once: one that is there already keeps its row, and its amount only goes up.
func (s *api) addToList(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		Items []wanted `json:"items"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if len(body.Items) == 0 {
		return invalid("items must be a list of 1 to 60.")
	}
	items, err := json.Marshal(body.Items)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[addition](ctx, tx, `
			select id, added, quantity, previous_quantity from public.add_to_shopping_list($1, $2)`, m.household, items)
		return additions{list}, err
	})
}

// undoAdditions takes the answer of addToList back. A row that was ticked or got another amount since stays:
// then someone else needs it too, or has bought it.
func (s *api) undoAdditions(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body additions
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if len(body.Additions) == 0 || len(body.Additions) > 60 {
		return invalid("additions must be a list of 1 to 60.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		for _, a := range body.Additions {
			sql, args := db.SQL(`
				update public.shopping_list_item set quantity = $4::float8::numeric
				where id = $1 and household_id = $2 and not checked and quantity = $3::float8::numeric`), []any{a.ID, m.household, a.Quantity, a.PreviousQuantity}
			if a.Added {
				sql, args = `
				delete from public.shopping_list_item
				where id = $1 and household_id = $2 and not checked and quantity is not distinct from $3::float8::numeric`, args[:3]
			} else if a.PreviousQuantity == nil {
				return nil, invalid("An amount that was raised needs previous_quantity.")
			}
			if _, err := tx.Exec(ctx, sql, args...); err != nil {
				return nil, err
			}
		}
		return nil, nil
	})
}

// amount checks a quantity and its unit; without a quantity there is no unit either.
func amount(quantity *float64, unit *string) (*float64, *string, error) {
	if quantity == nil {
		return nil, nil, nil
	}
	if *quantity <= 0 {
		return nil, nil, invalid("quantity must be more than 0, or null for some.")
	}
	if unit == nil {
		pieces := "pc"
		unit = &pieces
	}
	return quantity, unit, nil
}

func (s *api) setAmount(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Quantity opt[float64] `json:"quantity"`
		Unit     *string      `json:"unit"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Quantity.Sent {
		return invalid("Send quantity; null means some.")
	}
	quantity, unit, err := amount(body.Quantity.Value, body.Unit)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		return row[listItem](ctx, tx, `
			update public.shopping_list_item set quantity = $3, unit = $4
			where id = $1 and household_id = $2 returning `+listColumns, id, m.household, quantity, unit)
	})
}

// restoreListItem puts a deleted item back under its old id, not ticked. If it is there, it stays as it is.
func (s *api) restoreListItem(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body wanted
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	name, err := text("name", body.Name, 80)
	if err != nil {
		return err
	}
	quantity, unit, err := amount(body.Quantity, body.Unit)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if body.ProductID.Valid {
			// A foreign key would also take another household's.
			if err := mustExist(ctx, tx, `select from public.product where id = $1`, body.ProductID); err != nil {
				return nil, err
			}
		}
		_, err := tx.Exec(ctx, `
			insert into public.shopping_list_item (id, household_id, product_id, name, quantity, unit, is_food)
			values ($1, $2, $3, $4, $5, $6, $7) on conflict (id) do nothing`,
			id, m.household, body.ProductID, name, quantity, unit, body.IsFood)
		if err != nil {
			return nil, err
		}
		return row[listItem](ctx, tx, `
			select `+listColumns+` from public.shopping_list_item where id = $1 and household_id = $2`, id, m.household)
	})
}

func (s *api) deleteListItem(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.deleteOne(w, r, session, `delete from public.shopping_list_item where id = $1 and household_id = $2`)
}

// clearList deletes those of the items that are still ticked: someone may have taken a tick back meanwhile.
func (s *api) clearList(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	ids, err := readIDs(w, r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, `
			delete from public.shopping_list_item where id = any($1) and household_id = $2 and checked`, ids, m.household)
		return nil, err
	})
}

const mostTicks = 200

type tickResult struct {
	ItemID pgtype.UUID `json:"item_id"`
	// Result is saved, outdated, gone or refused (see tick_shopping_items). None of them is worth sending again.
	Result string `json:"result"`
}

// tick answers for each tick, in the order they came. Ticks can be days old, from a phone without signal, and
// the phone forgets them once it gets an answer. So one that can't be read must not take the others with it, and
// an error for the whole request must only look like a refusal when it is one.
func (s *api) tick(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		SentAt *time.Time        `json:"sent_at"`
		Ticks  []json.RawMessage `json:"ticks"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if len(body.Ticks) > mostTicks {
		return tooManyTicks
	}
	if body.SentAt == nil || !postgresTime(*body.SentAt) {
		return invalid("sent_at must be the phone's time now.")
	}

	type tick struct {
		ItemID  pgtype.UUID `json:"item_id"`
		Checked *bool       `json:"checked"`
		At      *time.Time  `json:"at"`
	}
	results := make([]tickResult, len(body.Ticks))
	good := []tick{}
	var place []int // of each good one in results
	for i, raw := range body.Ticks {
		var t tick
		err := json.Unmarshal(raw, &t)
		results[i] = tickResult{t.ItemID, "refused"}
		if err == nil && t.ItemID.Valid && t.Checked != nil && t.At != nil && postgresTime(*t.At) {
			good = append(good, t)
			place = append(place, i)
		}
	}
	ticks, err := json.Marshal(good)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		found, err := tx.Query(ctx, `select n, result from public.tick_shopping_items($1, $2, $3, $4)`, m.household, ticks, *body.SentAt, session.ID)
		if err != nil {
			return nil, err
		}
		defer found.Close()
		for found.Next() {
			var n int
			var result string
			if err := found.Scan(&n, &result); err != nil {
				return nil, err
			}
			results[place[n-1]].Result = result
		}
		return map[string][]tickResult{"ticks": results}, found.Err()
	})
}

// postgresTime: the year 0 is a time in Go and JSON, but not in Postgres.
func postgresTime(t time.Time) bool { y := t.UTC().Year(); return y >= 1 && y <= 9999 }
