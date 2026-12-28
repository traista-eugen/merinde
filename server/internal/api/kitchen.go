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

// check is the allergy check of a recipe. The rules are only here (internal/allergy); the app shows the result.
// A recipe is safe without a warning only when both lists are empty.
type check struct {
	// People are who it was checked for. Only for a new recipe; a saved one is checked for the whole household.
	People []person `json:"people,omitempty"`
	// Conflicts are ingredients and steps that go against someone's allergy.
	Conflicts []conflict `json:"conflicts"`
	// Unchecked are allergies no list of words can cover, such as "kiwi": the cook must look.
	Unchecked []unchecked `json:"unchecked"`
}

type person struct {
	ID   string `json:"id"`
	Name string `json:"name"` // "Member 2" for someone without a name
}

type conflict struct {
	PersonID string `json:"person_id"`
	Person   string `json:"person"`
	// Allergy is as the member wrote it, and Allergen the EU allergen behind it, or null.
	Allergy  string            `json:"allergy"`
	Allergen *allergy.Allergen `json:"allergen"`
	// Ingredient is its name, or the text of a step when FoundBy is "step".
	Ingredient string   `json:"ingredient"`
	FoundBy    []string `json:"found_by"` // tag, keyword, step
}

type unchecked struct {
	PersonID string `json:"person_id"`
	Person   string `json:"person"`
	Allergy  string `json:"allergy"`
}

func newCheck(result allergy.Result) check {
	c := check{Conflicts: conflicts(result.Conflicts), Unchecked: make([]unchecked, len(result.Unchecked))}
	for i, u := range result.Unchecked {
		c.Unchecked[i] = unchecked(u)
	}
	return c
}

func conflicts(found []allergy.Conflict) []conflict {
	list := make([]conflict, len(found))
	for i, c := range found {
		list[i] = conflict(c)
	}
	return list
}

func (c check) of(eaters []allergy.Eater) check {
	c.People = make([]person, len(eaters))
	for i, e := range eaters {
		c.People[i] = person{e.ID, e.Name}
	}
	return c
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

// checkFor checks a new recipe against the allergies as they are now.
func checkFor(ctx context.Context, tx db.Tx, m member, chosen *[]pgtype.UUID, content tasks.Content) (check, error) {
	members, err := everyone(ctx, tx, m)
	if err != nil {
		return check{}, err
	}
	eaters := stillHere(members, chosen)
	return newCheck(allergy.Check(content.Dish(), eaters)).of(eaters), nil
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

func (s saved) check(content json.RawMessage) *check {
	var c tasks.Content
	if json.Unmarshal(content, &c) != nil {
		// Something this program can't read: nothing about it was checked, and that is what it says.
		out := check{Conflicts: []conflict{}, Unchecked: []unchecked{}}
		for _, e := range s.eaters {
			for _, a := range e.Allergies {
				out.Unchecked = append(out.Unchecked, unchecked{e.ID, e.Name, a})
			}
		}
		return &out
	}
	out := newCheck(s.checker.Check(c.Dish()))
	return &out
}

// withCheck adds the result to a version that was just read or saved.
func withCheck(ctx context.Context, tx db.Tx, m member, v *recipeVersion, err error) (*recipeVersion, error) {
	if err != nil {
		return nil, err
	}
	s, err := newSaved(ctx, tx, m)
	if err != nil {
		return nil, err
	}
	v.Check = s.check(v.Content)
	return v, nil
}

func readVersion(ctx context.Context, tx db.Tx, m member, id pgtype.UUID) (*recipeVersion, error) {
	v, err := row[recipeVersion](ctx, tx, `
		select `+versionColumns+` from public.recipe_version where id = $1 and household_id = $2`, id, m.household)
	return withCheck(ctx, tx, m, v, err)
}

// kitchen loads what every recipe task needs, and what also asks for, in one short transaction.
func (s *api) kitchen(ctx context.Context, m member, o kitchenOptions, also func(db.Tx, []allergy.Eater) error) (tasks.Kitchen, error) {
	k := tasks.Kitchen{Locale: o.locale(), Household: m.household.String(), Today: o.today()}
	err := s.db.AsUser(ctx, m.user, func(tx db.Tx) error {
		members, err := everyone(ctx, tx, m)
		if err != nil {
			return err
		}
		if k.Eaters, err = choose(members, o.Eaters); err != nil {
			return err
		}
		if o.UsePantry == nil || *o.UsePantry {
			if k.Pantry, err = pantryFor(ctx, tx, m); err != nil {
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

// pantryFor is the food there is. What is used up isn't, and in a very full pantry what expires first matters most.
func pantryFor(ctx context.Context, tx db.Tx, m member) ([]tasks.PantryItem, error) {
	type item struct {
		ProductID pgtype.UUID
		Name      string
		Quantity  *float64
		Unit      *string
		Level     *string
		ExpiresOn pgtype.Date
	}
	found, err := rows[item](ctx, tx, `
		select i.product_id, p.canonical_name as name, i.quantity, i.unit, i.level, i.expires_on
		from public.pantry_item i join public.product p on p.id = i.product_id
		where i.household_id = $1 and not private.is_out(i.quantity, i.level)
		order by i.expires_on nulls last, p.canonical_name, i.id
		limit 500`, m.household)
	if err != nil {
		return nil, err
	}
	list := make([]tasks.PantryItem, len(found))
	for i, f := range found {
		list[i] = tasks.PantryItem{ProductID: f.ProductID.String(), Name: f.Name, Quantity: f.Quantity}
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
	recipe pgtype.UUID
}

// findVariant reads the variant the cook is on. With a newer version than the one on the screen it is "changed".
func findVariant(ctx context.Context, tx db.Tx, m member, from source, lock bool) (v variantNow, err error) {
	if lock {
		if err := mustExist(ctx, tx, `select from public.recipe_variant where id = $1 and household_id = $2 for update`, from.VariantID, m.household); err != nil {
			return v, err
		}
	}
	var version int
	var content json.RawMessage
	err = tx.QueryRow(ctx, `
		select r.id, r.title, v.name, n.version, n.content
		from public.recipe_variant v
		join public.recipe r on r.id = v.recipe_id
		join public.recipe_version n on n.recipe_variant_id = v.id
		where v.id = $1 and v.household_id = $2
		order by n.version desc limit 1`, from.VariantID, m.household).
		Scan(&v.recipe, &v.Title, &v.VariantName, &version, &content)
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
	return v, nil
}
