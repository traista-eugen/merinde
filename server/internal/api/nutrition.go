package api

import (
	"cmp"
	"context"
	"encoding/json"
	"maps"
	"net/http"
	"slices"
	"strings"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

// foods is what is known about the ingredients of some versions: enough to work out their nutrition.
type foods struct {
	labels    map[string]*nutrition.Label // by product id
	estimates map[string]nutrition.Estimate
	// old are the foods whose last answer couldn't be true, long enough ago to ask again.
	old map[string]bool
}

// askAgain is when a food whose answer couldn't be true may be asked about again.
const askAgain = "30 days"

// readFoods reads what the household knows about the foods in some recipes.
func readFoods(ctx context.Context, tx db.Tx, m member, contents []tasks.Content) (foods, error) {
	f := foods{map[string]*nutrition.Label{}, map[string]nutrition.Estimate{}, map[string]bool{}}
	var keys []string
	var products []pgtype.UUID
	for _, c := range contents {
		for _, in := range c.Ingredients {
			keys = append(keys, nutrition.Key(in.Name))
			var id pgtype.UUID
			if in.ProductID != nil && id.Scan(*in.ProductID) == nil {
				products = append(products, id)
			}
		}
	}
	if len(keys) == 0 {
		return f, nil
	}
	type product struct {
		ID        pgtype.UUID
		Nutrition json.RawMessage
	}
	if len(products) > 0 {
		found, err := rows[product](ctx, tx, `
			select id, nutrition from public.product where id = any($1) and nutrition is not null`, products)
		if err != nil {
			return f, err
		}
		for _, p := range found {
			f.labels[p.ID.String()] = nutrition.ReadLabel(p.Nutrition)
		}
	}
	type estimate struct {
		Food                            string
		Kcal, Protein, Carbs, Fat       *float64
		SaturatedFat, EdiblePercent     *float64
		MlGrams, PieceGrams, CloveGrams *float64
		SliceGrams, BunchGrams          *float64
		Old                             bool
		AskedUnits                      []string
	}
	found, err := rows[estimate](ctx, tx, `
		select food, kcal, protein, carbs, fat, saturated_fat, edible_percent,
			ml_grams, piece_grams, clove_grams, slice_grams, bunch_grams, asked_units,
			estimated_at < now() - $3::interval as old
		from public.food_estimate where household_id = $1 and food = any($2)`, m.household, keys, askAgain)
	if err != nil {
		return f, err
	}
	for _, e := range found {
		var one nutrition.Estimate
		if e.Kcal != nil { // then all of them are there
			one = nutrition.Estimate{
				Per100:  &nutrition.Values{Kcal: *e.Kcal, Protein: *e.Protein, Carbs: *e.Carbs, Fat: *e.Fat, Saturated: *e.SaturatedFat},
				Edible:  *e.EdiblePercent,
				Weights: nutrition.Weights{Ml: e.MlGrams, Piece: e.PieceGrams, Clove: e.CloveGrams, Slice: e.SliceGrams, Bunch: e.BunchGrams},
				Asked:   e.AskedUnits,
			}
		} else if e.Old {
			f.old[e.Food] = true
		}
		f.estimates[e.Food] = one
	}
	return f, nil
}

func (f foods) dish(c tasks.Content) nutrition.Dish {
	d := nutrition.Dish{Servings: c.Servings, Steps: c.Steps, Ingredients: make([]nutrition.Ingredient, len(c.Ingredients))}
	for i, in := range c.Ingredients {
		d.Ingredients[i] = nutrition.Ingredient{Name: in.Name, Quantity: in.Quantity, Unit: in.Unit}
		var id pgtype.UUID
		if in.ProductID != nil && id.Scan(*in.ProductID) == nil {
			d.Ingredients[i].Label = f.labels[id.String()]
		}
	}
	return d
}

// addNutrition works out what one serving of each version has, from what is known now. It never asks the AI.
func addNutrition(ctx context.Context, tx db.Tx, m member, versions []*recipeVersion) error {
	contents := contentsOf(versions)
	f, err := readFoods(ctx, tx, m, contents)
	if err != nil {
		return err
	}
	for i, v := range versions {
		v.Nutrition = nutrition.Of(f.dish(contents[i]), f.estimates)
	}
	return nil
}

// contentsOf has an empty content for one this program can't read. That one gets no nutrition.
func contentsOf(versions []*recipeVersion) []tasks.Content {
	list := make([]tasks.Content, len(versions))
	for i, v := range versions {
		var c tasks.Content
		if json.Unmarshal(v.Content, &c) == nil {
			list[i] = c
		}
	}
	return list
}

// askable is a food to ask the AI about.
type askable struct {
	key, name string
	uses      int
	units     []string // whose weight the recipes need
}

// toAsk are the foods of some recipes that nobody has asked about yet, or not about the unit
// they are measured in, the most used first. When there are any, those whose last answer couldn't be true come along at
// the end; on their own they aren't worth a request.
func (f foods) toAsk(contents []tasks.Content) []askable {
	var list, again []askable
	for _, c := range contents {
		for _, in := range f.dish(c).Ingredients {
			to, units := &list, in.Weights()
			key := nutrition.Key(in.Name)
			if f.old[key] {
				to = &again
			} else if !in.NeedsEstimate(f.estimates) {
				if units = in.NeedsWeights(f.estimates); len(units) == 0 {
					continue
				}
			}
			i := slices.IndexFunc(*to, func(a askable) bool { return a.key == key })
			if i < 0 {
				i = len(*to)
				*to = append(*to, askable{key: key, name: in.Name})
			}
			(*to)[i].uses++
			for _, unit := range units {
				if !slices.Contains((*to)[i].units, unit) {
					(*to)[i].units = append((*to)[i].units, unit)
				}
			}
		}
	}
	if len(list) == 0 {
		return nil
	}
	slices.SortStableFunc(list, func(a, b askable) int { return cmp.Compare(b.uses, a.uses) })
	return append(list, again...)
}

// foodName is a name as the AI gets it: without the people it is for, such as "for Ana and Mihai", "lui Mihai", "(Ana)" or
// "Ana's". Not every way to say it: "pâinea Anei" stays.
// Someone can be called Olive, so a name on its own stays.
func foodName(name string, members []allergy.Eater) string {
	words := strings.Fields(name)
	var kept []string
	for i := 0; i < len(words); {
		n := peopleAt(words[i:], members)
		if n == 0 {
			kept = append(kept, words[i])
			n = 1
		}
		i += n
	}
	if len(kept) == 0 {
		return "?" // the prompt says what to do with what isn't a food
	}
	return strings.Join(kept, " ")
}

// peopleAt says how many words from the first on only say who the food is for.
func peopleAt(words []string, members []allergy.Eater) int {
	// nameAt is how many words of a member's name are at a place.
	nameAt := func(words []string) int {
		most := 0
		for _, m := range members {
			who := strings.Fields(allergy.Normalize(m.Name))
			if len(who) > most && len(who) <= len(words) && allergy.Normalize(strings.Join(words[:len(who)], " ")) == strings.Join(who, " ") {
				most = len(who)
			}
		}
		return most
	}
	isFor := func(word string) bool {
		return slices.Contains([]string{"pentru", "for", "lui"}, allergy.Normalize(word))
	}
	if isFor(words[0]) {
		n := 1 + nameAt(words[1:])
		if n == 1 {
			return 0
		}
		for n < len(words) {
			and := 0
			if word := allergy.Normalize(words[n]); word == "si" || word == "and" || word == "" { // "&" is no word
				and = 1
			}
			if n+and < len(words) && isFor(words[n+and]) {
				and++
			}
			next := nameAt(words[n+and:])
			if next == 0 {
				break
			}
			n += and + next
		}
		return n
	}
	for n := 1; n <= len(words); n++ {
		text := strings.Join(words[:n], " ")
		inner, inBrackets := strings.CutPrefix(text, "(")
		inBrackets = inBrackets && strings.Contains(inner, ")")
		owner, _, owns := strings.Cut(strings.ReplaceAll(text, "’", "'"), "'s")
		if inBrackets && nameAt(words[:n]) == n || owns && nameAt(strings.Fields(owner)) == n {
			return n
		}
	}
	return 0
}

// maxNutritionVersions is how many recipes one request is about: a week's plan has at most 28 dishes.
const maxNutritionVersions = 30

type versionNutrition struct {
	ID        pgtype.UUID      `json:"id"`
	Nutrition *nutrition.Facts `json:"nutrition"`
}

// estimateNutrition asks the AI, in one request, what nobody has asked about the foods in some recipes yet.
// Nothing in the recipes changes. Without such foods nothing is asked and nothing is paid.
func (s *api) estimateNutrition(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		aiOptions
		VersionIDs []pgtype.UUID `json:"version_ids"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if len(body.VersionIDs) == 0 || len(body.VersionIDs) > maxNutritionVersions ||
		slices.ContainsFunc(body.VersionIDs, func(id pgtype.UUID) bool { return !id.Valid }) {
		return invalid("version_ids must be the ids of 1 to %d versions.", maxNutritionVersions)
	}
	// Someone may have deleted a recipe meanwhile, so what isn't there is left out.
	read := func(ctx context.Context, tx db.Tx, m member) ([]*recipeVersion, error) {
		list, err := rows[recipeVersion](ctx, tx, `
			select `+versionColumns+` from public.recipe_version
			where id = any($1) and household_id = $2 order by array_position($1, id)`, body.VersionIDs, m.household)
		if err == nil && len(list) == 0 {
			err = gone
		}
		versions := make([]*recipeVersion, len(list))
		for i := range list {
			versions[i] = &list[i]
		}
		return versions, err
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		var ask []askable
		var names []tasks.Food
		err := s.db.AsUser(ctx, m.user, func(tx db.Tx) error {
			versions, err := read(ctx, tx, m)
			if err != nil {
				return err
			}
			contents := contentsOf(versions)
			known, err := readFoods(ctx, tx, m, contents)
			if err != nil {
				return err
			}
			members, err := everyone(ctx, tx, m)
			if err != nil {
				return err
			}
			ask = known.toAsk(contents)
			ask = ask[:min(len(ask), tasks.MaxFoods)]
			for _, food := range ask {
				names = append(names, tasks.Food{Name: foodName(food.name, members), Units: food.units})
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
		var estimates map[int]nutrition.Estimate
		if len(ask) > 0 {
			if estimates, err = (tasks.EstimateFoods{Household: m.household.String(), Locale: body.locale(), Foods: names}).Run(ctx, s.gateway); err != nil {
				return nil, err
			}
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			if err := saveEstimates(ctx, tx, m, ask, estimates); err != nil {
				return nil, err
			}
			versions, err := read(ctx, tx, m)
			if err != nil {
				return nil, err
			}
			contents := contentsOf(versions)
			known, err := readFoods(ctx, tx, m, contents)
			if err != nil {
				return nil, err
			}
			list := make([]versionNutrition, len(versions))
			for i, v := range versions {
				list[i] = versionNutrition{v.ID, nutrition.Of(known.dish(contents[i]), known.estimates)}
			}
			return map[string]any{"versions": list, "left": len(known.toAsk(contents))}, nil
		}, nil
	})
}

// saveEstimates keeps the answers, by the place of their food in asked. What is known already stays: the database only
// takes what was missing (private.keep_estimate). So when two people ask at once, both get the first answer.
func saveEstimates(ctx context.Context, tx db.Tx, m member, asked []askable, estimates map[int]nutrition.Estimate) error {
	// In one order for everyone, so two requests never wait for each other.
	order := slices.SortedFunc(maps.Keys(estimates), func(a, b int) int { return cmp.Compare(asked[a].key, asked[b].key) })
	for _, i := range order {
		e := estimates[i]
		var kcal, protein, carbs, fat, saturated, edible *float64
		var units []string
		if v := e.Per100; v != nil {
			units = asked[i].units // an answer that can't be used doesn't count as one about the weight
			kcal, protein, carbs, fat, saturated, edible = &v.Kcal, &v.Protein, &v.Carbs, &v.Fat, &v.Saturated, &e.Edible
		}
		_, err := tx.Exec(ctx, `
			insert into public.food_estimate (household_id, food, kcal, protein, carbs, fat, saturated_fat, edible_percent,
				ml_grams, piece_grams, clove_grams, slice_grams, bunch_grams, asked_units)
			values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, coalesce($14::text[], '{}'))
			on conflict (household_id, food) do update set
				kcal = excluded.kcal, protein = excluded.protein, carbs = excluded.carbs, fat = excluded.fat,
				saturated_fat = excluded.saturated_fat, edible_percent = excluded.edible_percent,
				ml_grams = excluded.ml_grams, piece_grams = excluded.piece_grams, clove_grams = excluded.clove_grams,
				slice_grams = excluded.slice_grams, bunch_grams = excluded.bunch_grams,
				asked_units = excluded.asked_units, estimated_at = excluded.estimated_at`,
			m.household, asked[i].key, kcal, protein, carbs, fat, saturated, edible,
			e.Weights.Ml, e.Weights.Piece, e.Weights.Clove, e.Weights.Slice, e.Weights.Bunch, units)
		if err != nil {
			return err
		}
	}
	return nil
}
