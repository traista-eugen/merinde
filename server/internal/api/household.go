package api

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

type household struct {
	ID   pgtype.UUID `json:"id"`
	Name string      `json:"name"`
	// MealTimes is when a meal is usually ready, such as "dinner": "19:00". Meals without a time aren't in it.
	MealTimes map[string]string `json:"meal_times"`
	Members   []householdMember `json:"members" db:"-"`
}

type householdMember struct {
	UserID      pgtype.UUID `json:"user_id"`
	DisplayName *string     `json:"display_name"`
	Role        string      `json:"role"` // owner or member
	Diets       []string    `json:"diets"`
	Allergies   []string    `json:"allergies"`
	// AllergyChecks says how each of Allergies is understood, so the app needs no list of words.
	AllergyChecks []allergyCheck `json:"allergy_checks" db:"-"`
	// Portion is how many servings of a dish they eat, in quarters. Null counts as 1.
	Portion *float64 `json:"portion"`
}

type allergyCheck struct {
	Allergy   string             `json:"allergy"`
	Codes     []allergy.Allergen `json:"codes"`
	Unchecked []string           `json:"unchecked"`
}

func (m *householdMember) checkAllergies() {
	m.AllergyChecks = []allergyCheck{}
	for _, text := range m.Allergies {
		check := allergyCheck{Allergy: text, Codes: allergy.For(text), Unchecked: []string{}}
		for _, item := range allergy.Items(text) {
			if item.Unchecked {
				check.Unchecked = append(check.Unchecked, item.Text)
			}
		}
		m.AllergyChecks = append(m.AllergyChecks, check)
	}
}

type invite struct {
	ID        pgtype.UUID `json:"id"`
	Code      string      `json:"code"`
	ExpiresAt stamp       `json:"expires_at"`
	Uses      int         `json:"uses"`
	MaxUses   int         `json:"max_uses"`
}

const memberColumns = `user_id, display_name, role, diets, allergies, portion::float8 as portion`

// sqlState gives a database error the meaning it has in one place, where the general one would say too little.
func sqlState(err error, code string, meaning *Problem) error {
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok && pg.Code == code {
		return meaning
	}
	return err
}

func readHousehold(ctx context.Context, tx db.Tx, id pgtype.UUID) (*household, error) {
	h, err := row[household](ctx, tx, `select id, name, meal_times from public.household where id = $1`, id)
	if err != nil {
		return nil, err
	}
	h.Members, err = rows[householdMember](ctx, tx, `
		select `+memberColumns+` from public.member where household_id = $1 order by joined_at, user_id`, id)
	for i := range h.Members {
		h.Members[i].checkAllergies()
	}
	return h, err
}

func (s *api) household(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		return readHousehold(ctx, tx, m.household)
	})
}

func readName(w http.ResponseWriter, r *http.Request) (string, error) {
	var body struct {
		Name string `json:"name"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return "", err
	}
	return text("name", body.Name, 80)
}

func (s *api) createHousehold(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	name, err := readName(w, r)
	if err != nil {
		return err
	}
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) {
		var id pgtype.UUID
		if err := tx.QueryRow(ctx, `select public.create_household($1)`, name).Scan(&id); err != nil {
			return nil, sqlState(err, "23505", alreadyInHousehold)
		}
		return readHousehold(ctx, tx, id)
	})
}

func (s *api) joinHousehold(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		Code string `json:"code"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) {
		var id pgtype.UUID
		if err := tx.QueryRow(ctx, `select public.join_household($1)`, body.Code).Scan(&id); err != nil {
			return nil, sqlState(sqlState(err, "23505", alreadyInHousehold), "P0002", invalidInvite)
		}
		return readHousehold(ctx, tx, id)
	})
}

// editHousehold changes what is sent: the name, which only the owner may, and the usual times of the meals named in
// meal_times. Null takes a time away.
func (s *api) editHousehold(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		Name      opt[string]            `json:"name"`
		MealTimes opt[map[string]*clock] `json:"meal_times"`
	}
	err := readJSON(w, r, dataBody, &body)
	if err != nil {
		return err
	}
	if !body.Name.Sent && !body.MealTimes.Sent {
		return invalid("Send name or meal_times.")
	}
	var name string
	if body.Name.Sent {
		if body.Name.Value != nil {
			name = *body.Name.Value
		}
		if name, err = text("name", name, 80); err != nil {
			return err
		}
	}
	var times []byte
	if body.MealTimes.Sent {
		if body.MealTimes.Value == nil {
			return invalid("meal_times must be an object.")
		}
		for meal := range *body.MealTimes.Value {
			if !slices.Contains([]string{"breakfast", "lunch", "dinner", "snack"}, meal) {
				return invalid("meal_times has times for breakfast, lunch, dinner and snack.")
			}
		}
		if times, err = json.Marshal(body.MealTimes.Value); err != nil {
			return err
		}
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if body.Name.Sent {
			if !m.owner {
				return nil, ownerOnly
			}
			if _, err := tx.Exec(ctx, `update public.household set name = $2 where id = $1`, m.household, name); err != nil {
				return nil, err
			}
		}
		if times != nil {
			if _, err := tx.Exec(ctx, `select public.set_meal_times($1)`, times); err != nil {
				return nil, err
			}
		}
		return readHousehold(ctx, tx, m.household)
	})
}

// editMember changes the caller's own name, diets and allergies: the keys that are sent. The answer is what is
// stored, for the app to compare: an allergy that didn't get saved must not look as if it did.
func (s *api) editMember(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		DisplayName opt[string]   `json:"display_name"`
		Diets       opt[[]string] `json:"diets"`
		Allergies   opt[[]string] `json:"allergies"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.DisplayName.Sent && !body.Diets.Sent && !body.Allergies.Sent {
		return invalid("Send display_name, diets or allergies.")
	}
	if name := body.DisplayName.Value; name != nil {
		if *name = strings.TrimSpace(*name); utf8.RuneCountInString(*name) > 80 {
			return invalid("display_name must have at most 80 characters.")
		} else if *name == "" {
			body.DisplayName.Value = nil
		}
	}
	for name, list := range map[string]opt[[]string]{"diets": body.Diets, "allergies": body.Allergies} {
		if !list.Sent {
			continue
		}
		if list.Value == nil || *list.Value == nil || len(*list.Value) > 50 {
			return invalid("%s must be a list of at most 50.", name)
		}
		for _, one := range *list.Value {
			// Not trimmed or changed: the app compares.
			if _, err := text("Each of the "+name, one, 200); err != nil {
				return err
			}
		}
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		stored, err := row[householdMember](ctx, tx, `
			update public.member set
				display_name = case when $2 then $3 else display_name end,
				diets = coalesce($4, diets),
				allergies = coalesce($5, allergies)
			where user_id = $1
			returning `+memberColumns, m.user, body.DisplayName.Sent, body.DisplayName.Value, body.Diets.Value, body.Allergies.Value)
		if err != nil {
			return nil, err
		}
		stored.checkAllergies()
		return stored, nil
	})
}

// setPortion sets how much someone in the household eats. Anyone may: whoever cooks shares out the food.
func (s *api) setPortion(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Portion opt[float64] `json:"portion"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	size := body.Portion.Value
	if !body.Portion.Sent || size != nil && (*size < 0.5 || *size > 2 || *size*4 != math.Trunc(*size*4)) {
		return invalid("portion must be 0.5 to 2 in steps of 0.25, or null.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if _, err := tx.Exec(ctx, `select public.set_portion($1, $2::float8::numeric)`, id, size); err != nil {
			return nil, err
		}
		stored, err := row[householdMember](ctx, tx, `select `+memberColumns+` from public.member where household_id = $1 and user_id = $2`, m.household, id)
		if err != nil {
			return nil, err
		}
		stored.checkAllergies()
		return stored, nil
	})
}

const inviteColumns = `id, code, expires_at, uses, max_uses`

// invites are the codes that still work, the newest first.
func (s *api) invites(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		list, err := rows[invite](ctx, tx, `
			select `+inviteColumns+` from public.invite
			where household_id = $1 and expires_at > now() and uses < max_uses
			order by created_at desc, id`, m.household)
		return map[string][]invite{"invites": list}, err
	})
}

func (s *api) createInvite(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if !m.owner {
			return nil, ownerOnly
		}
		// Asked twice, as after a lost answer: the same one. One request at a time, or both would find none.
		if err := mustExist(ctx, tx, `select from public.household where id = $1 for update`, m.household); err != nil {
			return nil, err
		}
		list, err := rows[invite](ctx, tx, `
			select `+inviteColumns+` from public.invite
			where household_id = $1 and uses = 0 and expires_at > now() and created_at > now() - interval '1 minute'
			order by created_at desc, id limit 1`, m.household)
		if err != nil {
			return nil, err
		}
		if len(list) == 1 {
			return list[0], nil
		}
		return row[invite](ctx, tx, `select `+inviteColumns+` from public.create_invite()`)
	})
}

func (s *api) revokeInvite(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if !m.owner {
			return nil, ownerOnly
		}
		_, err := tx.Exec(ctx, `delete from public.invite where id = $1 and household_id = $2`, id, m.household)
		return nil, err
	})
}
