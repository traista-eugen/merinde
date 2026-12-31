package api

import (
	"context"
	"encoding/json"
	"net/http"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
)

type recipe struct {
	ID          pgtype.UUID `json:"id"`
	Title       string      `json:"title"`
	CoverColour int         `json:"cover_colour"`
	// CoverPhotoID is the household's own photo, or null.
	CoverPhotoID pgtype.UUID     `json:"cover_photo_id"`
	Variants     []recipeVariant `json:"variants"`
}

type recipeVariant struct {
	ID          pgtype.UUID `json:"id"`
	Name        string      `json:"name"`
	IsFavourite bool        `json:"is_favourite"`
	// CoverPhotoID is null for a variant without its own: it shows the recipe's.
	CoverPhotoID pgtype.UUID `json:"cover_photo_id"`
	// Current is the newest version. Not in the answer to a change of the variant itself.
	Current *recipeVersion `json:"current,omitempty" db:"-"`
}

type recipeVersion struct {
	ID     pgtype.UUID `json:"id"`
	Number int         `json:"number"`
	// Content goes out as it is stored: neither the app nor this program may know every field.
	Content    json.RawMessage `json:"content"`
	ChangeNote *string         `json:"change_note"`
	CreatedBy  pgtype.UUID     `json:"created_by"`
	CreatedAt  stamp           `json:"created_at"`
	// Checks is the allergy check for everyone in the household, made anew for every answer and never stored.
	Checks []memberCheck `json:"checks" db:"-"`
	// StepTimes is as stored, null for a version older than step times, and Times what the app gets.
	StepTimes json.RawMessage `json:"-"`
	Times     *recipeTimes    `json:"times" db:"-"`
	// Nutrition of one serving, worked out for every answer and never stored. Null for content without ingredients.
	Nutrition *nutrition.Facts `json:"nutrition" db:"-"`
	Photos    []stepPhoto      `json:"photos" db:"-"`
}

// recipeTimes says how long a recipe takes. The totals are worked out from the steps, here and nowhere else.
type recipeTimes struct {
	TotalMinutes   int              `json:"total_minutes"`
	HandsOnMinutes int              `json:"hands_on_minutes"`
	Steps          []tasks.StepTime `json:"steps"`
}

func timesFrom(steps []tasks.StepTime) *recipeTimes {
	t := &recipeTimes{Steps: steps}
	t.TotalMinutes, t.HandsOnMinutes = tasks.Schedule(steps)
	return t
}

// newTimes reads stored times: null when there are none, or none this program can read.
func newTimes(stored json.RawMessage) *recipeTimes {
	var steps []tasks.StepTime
	if json.Unmarshal(stored, &steps) != nil || steps == nil {
		return nil
	}
	return timesFrom(steps)
}

const versionColumns = `id, version as number, content, change_note, created_by, created_at, step_times`

// recipes has every variant with its newest version, oldest first.
func (s *api) recipes(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		found, err := tx.Query(ctx, `
			select r.id, r.title, r.cover_colour, r.cover_photo_id, v.id, v.name, v.is_favourite, v.cover_photo_id,
				n.id, n.version, n.content, n.change_note, n.created_by, n.created_at, n.step_times
			from public.recipe r
			join public.recipe_variant v on v.recipe_id = r.id
			cross join lateral (
				select * from public.recipe_version n where n.recipe_variant_id = v.id order by n.version desc limit 1
			) n
			where r.household_id = $1
			order by r.created_at, r.id, v.created_at, v.id`, m.household)
		if err != nil {
			return nil, err
		}
		defer found.Close()
		list := []recipe{}
		var versions []*recipeVersion
		for found.Next() {
			var one recipe
			var v recipeVariant
			var n recipeVersion
			err := found.Scan(&one.ID, &one.Title, &one.CoverColour, &one.CoverPhotoID, &v.ID, &v.Name, &v.IsFavourite, &v.CoverPhotoID,
				&n.ID, &n.Number, &n.Content, &n.ChangeNote, &n.CreatedBy, &n.CreatedAt, &n.StepTimes)
			if err != nil {
				return nil, err
			}
			versions = append(versions, &n)
			v.Current = &n
			if len(list) == 0 || list[len(list)-1].ID != one.ID {
				list = append(list, one)
			}
			last := &list[len(list)-1]
			last.Variants = append(last.Variants, v)
		}
		if err := found.Err(); err != nil {
			return nil, err
		}
		return map[string][]recipe{"recipes": list}, complete(ctx, tx, m, versions...)
	})
}

func (s *api) deleteRecipe(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.deleteOne(w, r, session, `delete from public.recipe where id = $1 and household_id = $2`)
}

// editVariant changes the keys that are sent.
func (s *api) editVariant(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Name        *string `json:"name"`
		IsFavourite *bool   `json:"is_favourite"`
		newCover
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if body.Name == nil && body.IsFavourite == nil && !body.Cover.Sent {
		return invalid("Send name, is_favourite or cover_photo_id.")
	}
	if err := body.newCover.check(); err != nil {
		return err
	}
	if body.Name != nil {
		if *body.Name, err = text("name", *body.Name, 80); err != nil {
			return err
		}
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		one, err := row[recipeVariant](ctx, tx, `
			update public.recipe_variant set name = coalesce($3, name), is_favourite = coalesce($4, is_favourite),
				cover_photo_id = case when $5 then $6 else cover_photo_id end
			where id = $1 and household_id = $2 and (not $5 or (
				(cover_photo_id is not distinct from $7 or cover_photo_id is not distinct from $6)
				and ($6::uuid is null or exists (select from public.photo p where p.id = $6 and p.household_id = $2 and p.kind = 'recipe'))))
			returning id, name, is_favourite, cover_photo_id`,
			id, m.household, body.Name, body.IsFavourite, body.Cover.Sent, body.Cover.Value, body.Replaces.Value)
		if err != gone || !body.Cover.Sent {
			return one, err
		}
		if err := mustExist(ctx, tx, `select from public.recipe_variant where id = $1 and household_id = $2`, id, m.household); err != nil {
			return nil, err
		}
		return nil, body.refused(ctx, tx, m)
	})
}

// deleteVariant never takes the last one: a recipe without any can't be opened or deleted in the app.
func (s *api) deleteVariant(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		// One at a time per recipe, so two people can't each delete one of the last two.
		_, err := tx.Exec(ctx, `
			select from public.recipe r
			where r.id = (select v.recipe_id from public.recipe_variant v where v.id = $1 and v.household_id = $2)
			for update`, id, m.household)
		if err != nil {
			return nil, err
		}
		var isThere, hasOthers bool
		err = tx.QueryRow(ctx, `
			select count(*) filter (where v.id = $1) > 0, count(*) filter (where v.id <> $1) > 0
			from public.recipe_variant v
			where v.household_id = $2 and v.recipe_id = (select recipe_id from public.recipe_variant where id = $1)`,
			id, m.household).Scan(&isThere, &hasOthers)
		if err != nil || !isThere {
			return nil, err
		}
		if !hasOthers {
			return nil, lastVariant
		}
		_, err = tx.Exec(ctx, `delete from public.recipe_variant where id = $1 and household_id = $2`, id, m.household)
		return nil, err
	})
}

func (s *api) versions(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := mustExist(ctx, tx, `select from public.recipe_variant where id = $1 and household_id = $2`, id, m.household); err != nil {
			return nil, err
		}
		list, err := rows[recipeVersion](ctx, tx, `
			select `+versionColumns+` from public.recipe_version
			where recipe_variant_id = $1 and household_id = $2 order by version desc`, id, m.household)
		if err != nil {
			return nil, err
		}
		all := make([]*recipeVersion, len(list))
		for i := range list {
			all[i] = &list[i]
		}
		return map[string][]recipeVersion{"versions": list}, complete(ctx, tx, m, all...)
	})
}

// restoreVersion saves an older version's content again as the newest one. The database copies it, so nothing
// in it can get lost on the way.
func (s *api) restoreVersion(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Restore pgtype.UUID `json:"restore"`
		// Current is the newest one the phone shows. Were it left out, a request sent twice would save two.
		Current pgtype.UUID `json:"current"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Restore.Valid || !body.Current.Valid {
		return invalid("Send the ids of two versions: restore, to bring back, and current, the newest you know.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		// One new version at a time per variant, so nobody else can take the number.
		if err := mustExist(ctx, tx, `select from public.recipe_variant where id = $1 and household_id = $2 for update`, id, m.household); err != nil {
			return nil, err
		}
		var newest pgtype.UUID
		err := tx.QueryRow(ctx, `
			select id from public.recipe_version where recipe_variant_id = $1 order by version desc limit 1`, id).Scan(&newest)
		if err != nil {
			return nil, err
		}
		if newest != body.Current {
			return nil, changed
		}
		v, err := row[recipeVersion](ctx, tx, `
			insert into public.recipe_version (household_id, recipe_variant_id, version, content, step_times, change_note, restored_from)
			select old.household_id, old.recipe_variant_id,
				(select max(n.version) + 1 from public.recipe_version n where n.recipe_variant_id = $1),
				old.content, old.step_times, 'Restored version ' || old.version, -- the app translates this
				old.version
			from public.recipe_version old
			where old.id = $3 and old.recipe_variant_id = $1 and old.household_id = $2
			returning `+versionColumns, id, m.household, body.Restore)
		if err != nil {
			return nil, err
		}
		return v, complete(ctx, tx, m, v)
	})
}
