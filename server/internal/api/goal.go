package api

import (
	"context"
	"net/http"
	"strings"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// Your own calorie goal (#132, docs/portions.md section 5). Nobody else gets it: the household sees parts (parts.go) and
// the AI one word (dishSize), and both come from functions in the database that say nothing more.

type calorieGoal struct {
	Kcal   int        `json:"kcal"` // a day
	Shares mealShares `json:"shares"`
	// ConsentVersion is the text they agreed to, and ConsentedAt when.
	ConsentVersion string `json:"consent_version"`
	ConsentedAt    stamp  `json:"consented_at"`
}

// mealShares are how much of the day each meal is, in percent. Together 100.
type mealShares struct {
	Breakfast int `json:"breakfast"`
	Lunch     int `json:"lunch"`
	Dinner    int `json:"dinner"`
	Snack     int `json:"snack"`
}

const leastKcal, mostKcal = 1200, 4500

// goalAnswer has a null goal for someone without one.
type goalAnswer struct {
	Goal *calorieGoal `json:"goal"`
}

func readGoal(ctx context.Context, tx db.Tx, user pgtype.UUID) (any, error) {
	list, err := rows[calorieGoal](ctx, tx, `
		select kcal, jsonb_build_object('breakfast', breakfast, 'lunch', lunch, 'dinner', dinner, 'snack', snack) as shares,
			consent_version, consented_at
		from public.calorie_goal where user_id = $1`, user)
	if err != nil || len(list) == 0 {
		return goalAnswer{}, err
	}
	return goalAnswer{&list[0]}, nil
}

func (s *api) goal(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) { return readGoal(ctx, tx, session.User.ID) })
}

// setGoal needs the version of the text they agreed to each time, so no goal is kept without consent.
func (s *api) setGoal(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		Kcal           *int        `json:"kcal"`
		Shares         *mealShares `json:"shares"`
		ConsentVersion string      `json:"consent_version"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if body.Kcal == nil || *body.Kcal > mostKcal {
		return invalid("kcal must be a whole number from %d to %d.", leastKcal, mostKcal)
	}
	if *body.Kcal < leastKcal {
		return goalTooLow
	}
	share := mealShares{25, 35, 30, 10}
	if body.Shares != nil {
		share = *body.Shares
	}
	if min(share.Breakfast, share.Lunch, share.Dinner, share.Snack) < 0 || share.Breakfast+share.Lunch+share.Dinner+share.Snack != 100 {
		return invalid("shares must have breakfast, lunch, dinner and snack in whole percent, together 100.")
	}
	version, err := text("consent_version", body.ConsentVersion, 40)
	if err != nil {
		return err
	}
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) {
		_, err := tx.Exec(ctx, `
			insert into public.calorie_goal as g (kcal, breakfast, lunch, dinner, snack, consent_version) values ($1, $2, $3, $4, $5, $6)
			on conflict (user_id) do update set
				kcal = excluded.kcal, breakfast = excluded.breakfast, lunch = excluded.lunch, dinner = excluded.dinner, snack = excluded.snack,
				consent_version = excluded.consent_version,
				consented_at = case when g.consent_version = excluded.consent_version then g.consented_at else now() end`,
			*body.Kcal, share.Breakfast, share.Lunch, share.Dinner, share.Snack, version)
		if err != nil {
			return nil, err
		}
		return readGoal(ctx, tx, session.User.ID)
	})
}

func (s *api) deleteGoal(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) {
		_, err := tx.Exec(ctx, `delete from public.calorie_goal where user_id = $1`, session.User.ID)
		return nil, err
	})
}

// dishSize is the one word the AI gets about a dish for these people: light, medium or hearty. "" when nobody has a goal
// or only one person eats it.
func dishSize(ctx context.Context, tx db.Tx, eaters []allergy.Eater, meal string) (size string, err error) {
	err = tx.QueryRow(ctx, `select coalesce(private.dish_size($1::uuid[], $2), '')`, idsOf(eaters), meal).Scan(&size)
	return size, err
}

// mealNames are how a request says which meal a recipe is for, as allergy.Normalize writes it.
var mealNames = map[string][]string{
	"breakfast": {"breakfast", "mic dejun", "micul dejun", "micului dejun"},
	"lunch":     {"lunch", "pranz", "pranzul", "pranzului"},
	"dinner":    {"dinner", "cina", "cinei"},
	"snack":     {"snack", "gustare", "gustarea", "gustarii"},
}

// mealIn is the meal a request names: "quick dinner". "" when it names none, or more than one.
func mealIn(request string) (named string) {
	words := " " + allergy.Normalize(request) + " "
	for meal, names := range mealNames {
		for _, name := range names {
			if !strings.Contains(words, " "+name+" ") {
				continue
			}
			if named != "" && named != meal {
				return ""
			}
			named = meal
		}
	}
	return named
}
