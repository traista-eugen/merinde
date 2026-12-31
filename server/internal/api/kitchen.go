package api

import (
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// memberCheck is the allergy check of a recipe for one member. The rules are only here (internal/allergy); the app
// shows the result. Members without allergies have none. Safe without a warning only when both lists are empty.
type memberCheck struct {
	UserID string `json:"user_id"`
	// Conflicts are ingredients and steps that go against an allergy.
	Conflicts []conflict `json:"conflicts"`
	// Unchecked are allergies no list of words can cover, such as "kiwi": the cook must look.
	Unchecked []string `json:"unchecked"`
}

type conflict struct {
	// Allergy is as the member wrote it, and Allergen the EU allergen behind it, or null.
	Allergy  string            `json:"allergy"`
	Allergen *allergy.Allergen `json:"allergen"`
	// Ingredient or Step is the place in the content; the other is null.
	Ingredient *int `json:"ingredient"`
	Step       *int `json:"step"`
	// Text is the ingredient's name or the step, for a recipe that isn't in the answer.
	Text string `json:"text"`
}

func newChecks(eaters []allergy.Eater, result allergy.Result) []memberCheck {
	list := noFindings(eaters)
	of := func(id string) *memberCheck {
		return &list[slices.IndexFunc(list, func(c memberCheck) bool { return c.UserID == id })]
	}
	for _, found := range result.Conflicts {
		one := conflict{Allergy: found.Allergy, Allergen: found.Allergen, Text: found.Ingredient}
		if found.InStep() {
			one.Step = &found.Index
		} else {
			one.Ingredient = &found.Index
		}
		c := of(found.PersonID)
		c.Conflicts = append(c.Conflicts, one)
	}
	for _, u := range result.Unchecked {
		c := of(u.PersonID)
		c.Unchecked = append(c.Unchecked, u.Allergy)
	}
	return list
}

func noFindings(eaters []allergy.Eater) []memberCheck {
	list := []memberCheck{}
	for _, e := range eaters {
		if len(e.Allergies) > 0 {
			list = append(list, memberCheck{e.ID, []conflict{}, []string{}})
		}
	}
	return list
}

func idsOf(eaters []allergy.Eater) []string {
	ids := make([]string, len(eaters))
	for i, e := range eaters {
		ids[i] = e.ID
	}
	return ids
}

// everyone lists the household's members in the order they joined.
func everyone(ctx context.Context, tx db.Tx, m member) ([]allergy.Eater, error) {
	members, err := rows[householdMember](ctx, tx, `
		select `+memberColumns+` from public.member where household_id = $1 order by joined_at, user_id`, m.household)
	if err != nil {
		return nil, err
	}
	list := make([]allergy.Eater, len(members))
	for i, one := range members {
		// Someone without a name is numbered by their place in the household, whoever else is eating.
		name := fmt.Sprintf("Member %d", i+1)
		if one.DisplayName != nil {
			name = cmp.Or(strings.TrimSpace(*one.DisplayName), name)
		}
		list[i] = allergy.Eater{ID: one.UserID.String(), Name: name, Diets: one.Diets, Allergies: one.Allergies}
		if one.Portion != nil {
			list[i].Portion = *one.Portion
		}
	}
	return list, nil
}

// choose picks the eaters a request names, in its order; nil is everyone.
func choose(members []allergy.Eater, chosen *[]pgtype.UUID) ([]allergy.Eater, error) {
	list := pick(members, chosen)
	if chosen != nil && len(list) != len(*chosen) {
		return nil, invalid("eaters must be members of your household, each once.")
	}
	return list, nil
}

// stillHere is choose after the work: someone who left the household meanwhile doesn't cost the answer. When
// nobody is left it is everyone, because a check for nobody would find nothing.
func stillHere(members []allergy.Eater, chosen *[]pgtype.UUID) []allergy.Eater {
	if list := pick(members, chosen); len(list) > 0 {
		return list
	}
	return members
}

func pick(members []allergy.Eater, chosen *[]pgtype.UUID) []allergy.Eater {
	if chosen == nil {
		return members
	}
	var list []allergy.Eater
	for _, id := range *chosen {
		same := func(e allergy.Eater) bool { return e.ID == id.String() }
		if i := slices.IndexFunc(members, same); i >= 0 && !slices.ContainsFunc(list, same) {
			list = append(list, members[i])
		}
	}
	return list
}

// without is everyone but those left out. When that is nobody it is everyone, as in the database's private.left_out.
func without(members []allergy.Eater, leftOut []pgtype.UUID) []allergy.Eater {
	list := slices.DeleteFunc(slices.Clone(members), func(e allergy.Eater) bool {
		return slices.ContainsFunc(leftOut, func(id pgtype.UUID) bool { return e.ID == id.String() })
	})
	if len(list) == 0 {
		return members
	}
	return list
}

// othersThan are the members who aren't among the eaters.
func othersThan(ctx context.Context, tx db.Tx, m member, eaters []pgtype.UUID) ([]pgtype.UUID, error) {
	type other struct{ UserID pgtype.UUID }
	found, err := rows[other](ctx, tx, `
		select user_id from public.member where household_id = $1 and user_id <> all($2)`, m.household, eaters)
	list := make([]pgtype.UUID, len(found))
	for i, one := range found {
		list[i] = one.UserID
	}
	return list, err
}

// checked is part of every answer with a recipe the AI wrote.
type checked struct {
	// Eaters are who it was written and checked for.
	Eaters []string      `json:"eaters"`
	Checks []memberCheck `json:"checks"`
}

func (c checked) blocked() bool {
	return slices.ContainsFunc(c.Checks, func(one memberCheck) bool { return len(one.Conflicts) > 0 })
}

// checkFor checks a new recipe against the allergies as they are now.
func checkFor(ctx context.Context, tx db.Tx, m member, chosen *[]pgtype.UUID, content tasks.Content) (checked, error) {
	members, err := everyone(ctx, tx, m)
	if err != nil {
		return checked{}, err
	}
	eaters := stillHere(members, chosen)
	return checked{idsOf(eaters), newChecks(eaters, allergy.Check(content.Dish(), eaters))}, nil
}

// saved checks stored recipes for the whole household.
type saved struct {
	eaters  []allergy.Eater
	checker *allergy.Checker
}

func newSaved(ctx context.Context, tx db.Tx, m member) (saved, error) {
	eaters, err := everyone(ctx, tx, m)
	return saved{eaters, allergy.NewChecker(eaters)}, err
}

func (s saved) checks(content json.RawMessage) []memberCheck {
	var c tasks.Content
	if json.Unmarshal(content, &c) == nil {
		return newChecks(s.eaters, s.checker.Check(c.Dish()))
	}
	// Something this program can't read: nothing about it was checked, and that is what it says.
	var none allergy.Result
	for _, e := range s.eaters {
		for _, a := range e.Allergies {
			none.Unchecked = append(none.Unchecked, allergy.Unchecked{PersonID: e.ID, Allergy: a})
		}
	}
	return newChecks(s.eaters, none)
}

// complete adds to versions that were just read or saved what isn't stored: the checks, what follows from the step
// times, the photos of the steps, and the nutrition.
func complete(ctx context.Context, tx db.Tx, m member, versions ...*recipeVersion) error {
	s, err := newSaved(ctx, tx, m)
	if err != nil {
		return err
	}
	for _, v := range versions {
		v.Checks = s.checks(v.Content)
		v.Times = newTimes(v.StepTimes)
	}
	if err := addPhotos(ctx, tx, m, versions); err != nil {
		return err
	}
	return addNutrition(ctx, tx, m, versions)
}

func readVersion(ctx context.Context, tx db.Tx, m member, id pgtype.UUID) (*recipeVersion, error) {
	v, err := row[recipeVersion](ctx, tx, `
		select `+versionColumns+` from public.recipe_version where id = $1 and household_id = $2`, id, m.household)
	if err != nil {
		return nil, err
	}
	return v, complete(ctx, tx, m, v)
}

// kitchen loads what every recipe task needs, and what also asks for, in one short transaction.
func (s *api) kitchen(ctx context.Context, m member, o kitchenOptions, also func(db.Tx, []allergy.Eater) error) (tasks.Kitchen, error) {
	k := tasks.Kitchen{Locale: o.locale(), Household: m.household.String(), Today: o.today()}
	err := s.db.AsUser(ctx, m.user, func(tx db.Tx) error {
		members, err := everyone(ctx, tx, m)
		if err != nil {
			return err
		}
		if o.leftOut != nil {
			k.Eaters = without(members, *o.leftOut)
		} else if k.Eaters, err = choose(members, o.Eaters); err != nil {
			return err
		}
		if o.UsePantry == nil || *o.UsePantry {
			if k.Pantry, err = pantryFor(ctx, tx, m, *o.Today); err != nil {
				return err
			}
		}
		if also != nil {
			return also(tx, k.Eaters)
		}
		return nil
	})
	return k, err
}

// pantryFor is the food there is. What is used up or past its date isn't, and in a very full pantry what expires first
// matters most.
func pantryFor(ctx context.Context, tx db.Tx, m member, today day) ([]tasks.PantryItem, error) {
	type item struct {
		ProductID pgtype.UUID
		Name      string
		Quantity  *float64
		Unit      *string
		Level     *string
		ExpiresOn pgtype.Date
		Allergens []string
	}
	found, err := rows[item](ctx, tx, `
		select i.product_id, p.canonical_name as name, i.quantity, i.unit, i.level, i.expires_on, p.allergens || i.allergens as allergens
		from public.pantry_item i join public.product p on p.id = i.product_id
		where i.household_id = $1 and not private.is_out(i.quantity, i.level) and (i.expires_on is null or i.expires_on >= $2)
		order by i.expires_on nulls last, p.canonical_name, i.id
		limit 500`, m.household, today.Date)
	if err != nil {
		return nil, err
	}
	list := make([]tasks.PantryItem, len(found))
	for i, f := range found {
		list[i] = tasks.PantryItem{ProductID: f.ProductID.String(), Name: f.Name, Quantity: f.Quantity, Allergens: f.Allergens}
		if f.Unit != nil {
			list[i].Unit = *f.Unit
		}
		if f.Level != nil {
			list[i].Level = *f.Level
		}
		if f.ExpiresOn.Valid {
			list[i].ExpiresOn = f.ExpiresOn.Time.Format(time.DateOnly)
		}
	}
	return list, nil
}

// variantNow is a variant at its newest version.
type variantNow struct {
	tasks.Source
	recipe, version pgtype.UUID
}

// findVariant reads the variant the cook is on. With a newer version than the one on the screen it is "changed".
func findVariant(ctx context.Context, tx db.Tx, m member, from source, lock bool) (v variantNow, err error) {
	if lock {
		if err := mustExist(ctx, tx, `select from public.recipe_variant where id = $1 and household_id = $2 for update`, from.VariantID, m.household); err != nil {
			return v, err
		}
	}
	var version int
	var content, times json.RawMessage
	err = tx.QueryRow(ctx, `
		select r.id, r.title, v.name, n.id, n.version, n.content, n.step_times
		from public.recipe_variant v
		join public.recipe r on r.id = v.recipe_id
		join public.recipe_version n on n.recipe_variant_id = v.id
		where v.id = $1 and v.household_id = $2
		order by n.version desc limit 1`, from.VariantID, m.household).
		Scan(&v.recipe, &v.Title, &v.VariantName, &v.version, &version, &content, &times)
	if errors.Is(err, pgx.ErrNoRows) {
		return v, gone
	}
	if err != nil {
		return v, err
	}
	if version != from.Version {
		return v, changed
	}
	if err := json.Unmarshal(content, &v.Content); err != nil {
		return v, fmt.Errorf("version %d of a variant isn't a recipe this program can read", version)
	}
	if t := newTimes(times); t != nil {
		v.Times = t.Steps
	}
	return v, nil
}
