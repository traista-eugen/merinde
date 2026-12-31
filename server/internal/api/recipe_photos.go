package api

import (
	"context"
	"net/http"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// Photos on recipes (#117) and on their steps (#118). Which photo is on which step of which version is in the database,
// with the rules for it (migrations/20261231230000_recipe_photos.sql): saving a version carries the photos over there.

// stepPhoto is a photo in its place in a version.
type stepPhoto struct {
	ID pgtype.UUID `json:"id"`
	// Step counts from 1. Null: the photo belongs to no step of this version.
	Step      *int        `json:"step"`
	Caption   *string     `json:"caption"`
	Width     int         `json:"width"`
	Height    int         `json:"height"`
	CreatedBy pgtype.UUID `json:"created_by"`
	CreatedAt stamp       `json:"created_at"`
}

// addPhotos gives versions their photos: by step, then the ones without.
func addPhotos(ctx context.Context, tx db.Tx, m member, versions []*recipeVersion) error {
	ids := make([]pgtype.UUID, len(versions))
	for i, v := range versions {
		ids[i] = v.ID
	}
	type placed struct {
		VersionID pgtype.UUID
		stepPhoto
	}
	found, err := rows[placed](ctx, tx, `
		select l.recipe_version_id as version_id, p.id, l.step, r.caption, p.width, p.height, p.created_by, p.created_at
		from public.recipe_photo_place l
		join public.recipe_photo r on r.photo_id = l.photo_id and r.household_id = l.household_id
		join public.photo p on p.id = l.photo_id and p.household_id = l.household_id
		where l.household_id = $1 and l.recipe_version_id = any($2)
		order by l.step nulls last, l.position`, m.household, ids)
	if err != nil {
		return err
	}
	of := map[pgtype.UUID][]stepPhoto{}
	for _, p := range found {
		of[p.VersionID] = append(of[p.VersionID], p.stepPhoto)
	}
	for _, v := range versions {
		v.Photos = append([]stepPhoto{}, of[v.ID]...)
	}
	return nil
}

// variantPhotos is the answer to every change of a step photo: how the newest version is now, and the variant's own
// cover, which goes with a photo that is taken off.
type variantPhotos struct {
	VersionID    pgtype.UUID `json:"version_id"`
	CoverPhotoID pgtype.UUID `json:"cover_photo_id"`
	Photos       []stepPhoto `json:"photos"`
}

func photosNow(ctx context.Context, tx db.Tx, m member, variant pgtype.UUID) (any, error) {
	var v recipeVersion
	var cover pgtype.UUID
	err := tx.QueryRow(ctx, `
		select n.id, v.cover_photo_id from public.recipe_variant v join public.recipe_version n on n.recipe_variant_id = v.id
		where v.id = $1 and v.household_id = $2 order by n.version desc limit 1`,
		variant, m.household).Scan(&v.ID, &cover)
	if err != nil {
		return nil, err
	}
	err = addPhotos(ctx, tx, m, []*recipeVersion{&v})
	return variantPhotos{v.ID, cover, v.Photos}, err
}

type stepPlace struct {
	PhotoID   pgtype.UUID `json:"photo_id"`
	VersionID pgtype.UUID `json:"version_id"`
	Step      *int32      `json:"step"`
}

func (p stepPlace) check() error {
	if !p.PhotoID.Valid || !p.VersionID.Valid {
		return invalid("Send the ids of the photo and of the version on the screen: photo_id, version_id.")
	}
	return nil
}

// addStepPhoto puts a photo that was sent before on a step. Where it ends up is in the answer.
func (s *api) addStepPhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		stepPlace
		Caption *string `json:"caption"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if body.Caption, err = caption(body.Caption); err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, `select public.add_step_photo($1, $2, $3, $4, $5)`, id, body.VersionID, body.PhotoID, body.Step, body.Caption)
		if err != nil {
			return nil, err
		}
		return photosNow(ctx, tx, m, id)
	})
}

func (s *api) moveStepPhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		stepPlace
		Step opt[int32] `json:"step"` // null moves it to the other photos, so it can't be left out
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if !body.Step.Sent {
		return invalid("step must be the number of a step, or null for none.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, `select public.move_step_photo($1, $2, $3, $4)`, id, body.VersionID, body.PhotoID, body.Step.Value)
		if err != nil {
			return nil, err
		}
		return photosNow(ctx, tx, m, id)
	})
}

// takeOffPhoto takes a photo off one variant, its cover too, when something else shows it.
func (s *api) takeOffPhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		PhotoID pgtype.UUID `json:"photo_id"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.PhotoID.Valid {
		return invalid("Send the id of the photo: photo_id.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if _, err := tx.Exec(ctx, `select public.take_off_photo($1, $2)`, id, body.PhotoID); err != nil {
			return nil, err
		}
		return photosNow(ctx, tx, m, id)
	})
}

// caption is one line under a photo: line breaks and the like become spaces. Nothing but spaces is none.
func caption(value *string) (*string, error) {
	if value == nil {
		return nil, nil
	}
	if strings.ContainsRune(*value, 0) {
		return nil, invalid("caption can't have a zero character.")
	}
	line := strings.Join(strings.FieldsFunc(*value, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }), " ")
	if line == "" {
		return nil, nil
	}
	if utf8.RuneCountInString(line) > 120 {
		return nil, invalid("caption must have at most 120 characters.")
	}
	return &line, nil
}

func (s *api) editPhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body struct {
		Caption opt[string] `json:"caption"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Caption.Sent {
		return invalid("Send caption: a line of text, or null for none.")
	}
	line, err := caption(body.Caption.Value)
	if err != nil {
		return err
	}
	type captioned struct {
		ID      pgtype.UUID `json:"id"`
		Caption *string     `json:"caption"`
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		return row[captioned](ctx, tx, `
			update public.recipe_photo set caption = $3 where photo_id = $1 and household_id = $2
			returning photo_id as id, caption`, id, m.household, line)
	})
}

// newCover is a change of a cover, in a request that may be about more.
type newCover struct {
	Cover opt[pgtype.UUID] `json:"cover_photo_id"`
	// Replaces is the cover_photo_id of this recipe or variant itself, as the phone last read it. For a variant without
	// its own that is null, though the screen shows the recipe's. A photo that waited for internet must not push out one that
	// someone chose since, which would be deleted a day later.
	Replaces opt[pgtype.UUID] `json:"replaces"`
}

func (c newCover) check() error {
	if c.Cover.Sent && !c.Replaces.Sent {
		return invalid("Send replaces too: the cover_photo_id of this recipe or variant itself, as last read, or null.")
	}
	return nil
}

// refused says why no cover changed: the recipe or the photo isn't there, or the cover is another one by now.
func (c newCover) refused(ctx context.Context, tx db.Tx, m member) error {
	if c.Cover.Value != nil {
		err := mustExist(ctx, tx, `select from public.photo where id = $1 and household_id = $2 and kind = 'recipe'`, *c.Cover.Value, m.household)
		if err != nil {
			return err
		}
	}
	return changed
}

type recipeCover struct {
	ID           pgtype.UUID `json:"id"`
	CoverPhotoID pgtype.UUID `json:"cover_photo_id"`
}

// editRecipeCover changes the recipe's own photo. A variant's is changed with the variant.
func (s *api) editRecipeCover(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body newCover
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if !body.Cover.Sent {
		return invalid("Send cover_photo_id: the id of a photo, or null for none.")
	}
	if err := body.check(); err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		one, err := row[recipeCover](ctx, tx, `
			update public.recipe set cover_photo_id = $3
			where id = $1 and household_id = $2 and (cover_photo_id is not distinct from $4 or cover_photo_id is not distinct from $3)
				and ($3::uuid is null or exists (select from public.photo p where p.id = $3 and p.household_id = $2 and p.kind = 'recipe'))
			returning id, cover_photo_id`, id, m.household, body.Cover.Value, body.Replaces.Value)
		if err != gone {
			return one, err
		}
		if err := mustExist(ctx, tx, `select from public.recipe where id = $1 and household_id = $2`, id, m.household); err != nil {
			return nil, err
		}
		return nil, body.refused(ctx, tx, m)
	})
}

// deletePhoto removes the row, and from then on nobody can open the picture. Its files go after a later backup.
func (s *api) deletePhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		// First what shows it, in the order everyone locks in: recipe, variant, photo. Otherwise this and a version
		// being saved could wait for each other.
		for _, lock := range []db.SQL{`
			select from public.recipe r
			where r.household_id = $2 and (r.cover_photo_id = $1 or r.id in (
				select p.recipe_id from public.recipe_photo p where p.photo_id = $1 and p.household_id = $2
				union select v.recipe_id from public.recipe_variant v where v.cover_photo_id = $1 and v.household_id = $2))
			order by r.id for no key update`, `
			select from public.recipe_variant v
			where v.household_id = $2 and (v.cover_photo_id = $1 or v.id in (
				select n.recipe_variant_id from public.recipe_photo_place p join public.recipe_version n on n.id = p.recipe_version_id
				where p.photo_id = $1 and p.household_id = $2))
			order by v.id for update`, `
			delete from public.photo where id = $1 and household_id = $2`,
		} {
			if _, err := tx.Exec(ctx, lock, id, m.household); err != nil {
				return nil, err
			}
		}
		return nil, nil
	})
}
