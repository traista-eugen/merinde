package api

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/panics"
)

// aiWait is how long an AI request may stay open: a little longer than the job it waits for.
const aiWait = jobTime + 15*time.Second

// aiOptions are part of every AI request.
type aiOptions struct {
	// ID is made by the phone, one per tap. The same id again gives the same answer and is paid for once.
	ID     pgtype.UUID `json:"request_id"`
	Locale string      `json:"locale"`
	// Today by the phone's calendar.
	Today *day `json:"today"`
}

func (o aiOptions) check() error {
	if !o.ID.Valid {
		return invalid("request_id must be a UUID the phone makes for this request.")
	}
	if o.Today == nil {
		return invalid("today must be a day, such as 2026-10-30.")
	}
	return nil
}

func (o aiOptions) locale() string { return cmp.Or(o.Locale, "en") }
func (o aiOptions) today() string  { return o.Today.Time.Format(time.DateOnly) }

// kitchenOptions are part of every request about recipes.
type kitchenOptions struct {
	aiOptions
	UsePantry *bool `json:"use_pantry"` // true when it isn't sent
	// Eaters are who eats; null is everyone.
	Eaters *[]pgtype.UUID `json:"eaters"`
	// leftOut is the other way to say it, for requests that take it. Nil: go by Eaters.
	leftOut *[]pgtype.UUID
}

func (o kitchenOptions) check() error {
	if o.Eaters != nil && (len(*o.Eaters) == 0 || slices.ContainsFunc(*o.Eaters, func(id pgtype.UUID) bool { return !id.Valid })) {
		return invalid("eaters must be a list of members' ids, or null for everyone.")
	}
	return o.aiOptions.check()
}

// source is the variant to work from, and the version of it that is on the phone's screen.
type source struct {
	VariantID pgtype.UUID `json:"variant_id"`
	Version   int         `json:"version"`
}

func (s source) check() error {
	if !s.VariantID.Valid || s.Version < 1 {
		return invalid("Send variant_id and version: the variant and the number of its version on the screen.")
	}
	return nil
}

// save is the last part of an AI request. It runs in the transaction that also stores the answer.
type save func(ctx context.Context, tx db.Tx, m member) (answer any, err error)

// askAI answers an AI request once, however often it is sent.
//
// work asks the provider and holds no connection to the database meanwhile. It goes on when the phone hangs up.
// What the save it returns does, and the answer, are stored together or not at all.
func (s *api) askAI(w http.ResponseWriter, r *http.Request, session auth.Session, id pgtype.UUID, request any, work func(context.Context, member) (save, error)) error {
	control := http.NewResponseController(w)
	if err := control.SetWriteDeadline(time.Now().Add(aiWait + 10*time.Second)); err != nil {
		return err
	}
	asked, err := json.Marshal(request)
	if err != nil {
		return err
	}

	var m member
	var before *stored
	var fingerprint [32]byte
	err = s.db.AsUser(r.Context(), session.User.ID, func(tx db.Tx) (err error) {
		if m, err = findMember(r.Context(), tx, session.User.ID); err != nil {
			return err
		}
		// The address and the household count too: neither may get the answer of another.
		fingerprint = sha256.Sum256(slices.Concat([]byte(r.Pattern+"\n"+m.household.String()+"\n"), asked))
		before, err = findAnswer(r.Context(), tx, id, fingerprint)
		return err
	})
	if err != nil {
		return err
	}
	if before != nil && before.answer != nil {
		writeJSON(w, http.StatusOK, before.answer)
		return nil
	}

	running, err := s.jobs.start(r.Context(), jobKey{session.User.ID, id}, m.household, fingerprint, func(ctx context.Context) (json.RawMessage, error) {
		answer, err := s.runOnce(ctx, session.User.ID, m, id, fingerprint, work)
		if err != nil {
			p := problemFor(err)
			if context.Cause(ctx) == aiStopped { // whatever else it says, that is why
				p = aiStopped
			}
			if p.Status >= 500 { // also when no phone waits for it any more
				s.log.ErrorContext(ctx, "AI request failed", "id", requestID(ctx), "route", r.Pattern, "error", db.SafeError(err))
			}
			return nil, p
		}
		return answer, nil
	})
	if err != nil {
		return err
	}
	answer, err := running.wait(r.Context())
	if err != nil {
		return err
	}
	writeJSON(w, http.StatusOK, answer)
	return nil
}

type stored struct{ answer json.RawMessage }

// findAnswer looks for an earlier request with this id: nil when there is none, and no answer while it runs.
func findAnswer(ctx context.Context, tx db.Tx, id pgtype.UUID, fingerprint [32]byte) (*stored, error) {
	var before stored
	var same, stopped bool
	err := tx.QueryRow(ctx, `
		select answer, fingerprint = $2, stopped from public.ai_request where user_id = auth.uid() and id = $1`, id, fingerprint[:]).
		Scan(&before.answer, &same, &stopped)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if stopped {
		return nil, aiStopped
	}
	if err == nil && !same {
		return nil, idTaken
	}
	return &before, err
}

const (
	// releaseTime is for giving an id back after a failure.
	releaseTime = 3 * time.Second
	// saveTime is for one attempt to store a paid answer.
	saveTime = 15 * time.Second
)

// saveAgain: a paid answer isn't given up for a database that was away for a moment.
var saveAgain = []time.Duration{time.Second, 4 * time.Second}

// runOnce does the work, unless the id has an answer or runs elsewhere.
func (s *api) runOnce(ctx context.Context, user pgtype.UUID, m member, id pgtype.UUID, fingerprint [32]byte, work func(context.Context, member) (save, error)) (json.RawMessage, error) {
	attempt := pgtype.UUID{Valid: true}
	rand.Read(attempt.Bytes[:])
	var before *stored
	mine := false
	err := s.db.AsUser(ctx, user, func(tx db.Tx) error {
		// One that a crash left behind counts as over once its time is up.
		tag, err := tx.Exec(ctx, `
			insert into public.ai_request as a (id, household_id, fingerprint, attempt, running_until)
			values ($1, $2, $3, $4, now() + $5::interval)
			on conflict (user_id, id) do update set attempt = excluded.attempt, running_until = excluded.running_until
			where a.answer is null and a.running_until < now() and a.fingerprint = excluded.fingerprint`,
			id, m.household, fingerprint[:], attempt, jobLease)
		if err != nil {
			return err
		}
		if mine = tag.RowsAffected() == 1; mine {
			return nil
		}
		before, err = findAnswer(ctx, tx, id, fingerprint)
		return err
	})
	switch {
	case err != nil:
		return nil, err
	case mine:
	case before != nil && before.answer != nil:
		return before.answer, nil
	default: // another program runs it, or a crash was less than jobLease ago
		return nil, unavailable
	}

	answer, err := s.workAndSave(ctx, user, m, id, attempt, work)
	if err != nil {
		// Also after the job was stopped. If this fails too, the id is free again once its time is up.
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), releaseTime)
		defer cancel()
		_ = s.db.AsUser(ctx, user, func(tx db.Tx) error {
			_, err := tx.Exec(ctx, `
				delete from public.ai_request where user_id = auth.uid() and id = $1 and attempt = $2 and answer is null and not stopped`, id, attempt)
			return err
		})
		return nil, err
	}
	return answer, nil
}

func (s *api) workAndSave(ctx context.Context, user pgtype.UUID, m member, id, attempt pgtype.UUID, work func(context.Context, member) (save, error)) (_ json.RawMessage, err error) {
	// Here and not only around the whole job, so the id is given back.
	defer func() {
		if p := recover(); p != nil {
			s.log.ErrorContext(ctx, "panic", "id", requestID(ctx), "at", panics.Place())
			err = internal
		}
	}()
	finish, err := work(ctx, m)
	if err != nil {
		return nil, err
	}
	for try := 0; ; try++ {
		answer, err := s.saveAnswer(ctx, user, m, id, attempt, finish)
		if err == nil || problemFor(err) != unavailable || try == len(saveAgain) {
			return answer, err
		}
		s.log.WarnContext(ctx, "couldn't store an AI answer yet", "id", requestID(ctx), "error", db.SafeError(err))
		select {
		case <-time.After(saveAgain[try]):
		case <-ctx.Done():
			return nil, err
		}
	}
}

func (s *api) saveAnswer(ctx context.Context, user pgtype.UUID, m member, id, attempt pgtype.UUID, finish save) (answer json.RawMessage, err error) {
	// The answer is there and paid for, so a job whose time is up may still store it.
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), saveTime)
	defer cancel()
	err = s.db.AsUser(ctx, user, func(tx db.Tx) error {
		// An earlier try may have got through though its confirmation didn't.
		var stopped bool
		err := tx.QueryRow(ctx, `
			select answer, stopped from public.ai_request where user_id = auth.uid() and id = $1 and attempt = $2 for update`, id, attempt).
			Scan(&answer, &stopped)
		if errors.Is(err, pgx.ErrNoRows) {
			return gone // the account or the household went away meanwhile
		}
		if err != nil || answer != nil {
			return err
		}
		if stopped {
			return aiStopped
		}
		now, err := findMember(ctx, tx, user)
		if err != nil {
			return err
		}
		if now.household != m.household {
			return noHousehold
		}
		made, err := finish(ctx, tx, now)
		if err != nil {
			return err
		}
		raw, err := json.Marshal(made)
		if err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `
			update public.ai_request set answer = $2, running_until = null where user_id = auth.uid() and id = $1`, id, raw); err != nil {
			return err
		}
		answer = raw
		return nil
	})
	if err != nil {
		if problemFor(err).Code == "invalid_request" {
			// The phone's request was fine, or it wouldn't have got this far. It is the AI's answer that can't be
			// stored, such as a title of spaces only.
			s.log.ErrorContext(ctx, "the database refused an AI answer", "id", requestID(ctx), "error", db.SafeError(err))
			err = aiInvalidOutput
		}
		return nil, err
	}
	return answer, nil
}

// stopAI ends a request for good: nothing it makes is saved, also when it only gets here after this. The provider
// may still count what it did. What is saved already stays.
func (s *api) stopAI(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var stopped bool
	err = s.db.AsUser(r.Context(), session.User.ID, func(tx db.Tx) error {
		m, err := findMember(r.Context(), tx, session.User.ID)
		if err != nil {
			return err
		}
		// First here, where saving looks too, so it is one or the other. Then the work itself.
		tag, err := tx.Exec(r.Context(), `
			insert into public.ai_request as a (id, household_id, fingerprint, attempt, stopped)
			values ($1, $2, decode(repeat('00', 32), 'hex'), gen_random_uuid(), true)
			on conflict (user_id, id) do update set stopped = true, running_until = null, household_id = excluded.household_id
			where a.answer is null`, id, m.household)
		stopped = tag.RowsAffected() == 1
		return err
	})
	if err != nil {
		return err
	}
	if stopped {
		s.jobs.stop(jobKey{session.User.ID, id})
	}
	writeJSON(w, http.StatusOK, map[string]bool{"stopped": stopped})
	return nil
}

// cleanAIRequests forgets answers after a day: they name allergies, and no phone asks again by then.
func (s *api) cleanAIRequests(ctx context.Context) error {
	return s.db.AsService(ctx, func(tx db.Tx) error {
		_, err := tx.Exec(ctx, `delete from public.ai_request where created_at < now() - interval '1 day'`)
		return err
	})
}

// --- The endpoints ---

type madeRecipe struct {
	Saved bool `json:"saved"`
	// Recipe is the saved one, and Draft what wasn't saved because of the check.
	Recipe *recipe `json:"recipe"`
	Draft  *draft  `json:"draft"`
	checked
}

type draft struct {
	Title       string        `json:"title"`
	CoverColour int           `json:"cover_colour"`
	Content     tasks.Content `json:"content"`
	Times       *recipeTimes  `json:"times"`
}

// makeRecipe writes a recipe from the cook's words and saves it as version 1 of the variant "Original".
func (s *api) makeRecipe(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		kitchenOptions
		Request  string `json:"request"`
		Servings *int   `json:"servings"` // 4 when it isn't sent
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	servings := 4
	if body.Servings != nil {
		servings = *body.Servings
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		var size string
		kitchen, err := s.kitchen(ctx, m, body.kitchenOptions, func(tx db.Tx, eaters []allergy.Eater) (err error) {
			// A recipe isn't for a certain meal, and how filling it should be depends on that.
			if meal := mealIn(body.Request); meal != "" {
				size, err = dishSize(ctx, tx, eaters, meal)
			}
			return err
		})
		if err != nil {
			return nil, err
		}
		made, err := tasks.Generate{Kitchen: kitchen, Request: body.Request, Servings: servings, Size: size}.Run(ctx, s.gateway)
		if err != nil {
			return nil, err
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			// Checked again now: someone may have added an allergy while the model wrote.
			check, err := checkFor(ctx, tx, m, body.Eaters, made.Recipe.Content)
			if err != nil {
				return nil, err
			}
			if check.blocked() {
				return madeRecipe{Draft: &draft{made.Recipe.Title, made.Recipe.Cover, made.Recipe.Content, timesFrom(made.Recipe.Times)}, checked: check}, nil
			}
			content, times, err := forStoring(made.Recipe.Content, made.Recipe.Times)
			if err != nil {
				return nil, err
			}
			saved := recipe{Title: made.Recipe.Title, CoverColour: made.Recipe.Cover}
			variant := recipeVariant{Name: "Original"}
			var version pgtype.UUID
			err = tx.QueryRow(ctx, `select recipe_id, variant_id, version_id from public.create_recipe($1, $2, $3, $4, $5, $6)`,
				m.household, saved.Title, saved.CoverColour, content, noteFor(body.Request), times).Scan(&saved.ID, &variant.ID, &version)
			if err != nil {
				return nil, err
			}
			if variant.Current, err = readVersion(ctx, tx, m, version); err != nil {
				return nil, err
			}
			saved.Variants = []recipeVariant{variant}
			return madeRecipe{Saved: true, Recipe: &saved, checked: check}, nil
		}, nil
	})
}

// forStoring are the two halves of what the model wrote, as recipe_version keeps them.
func forStoring(content tasks.Content, steps []tasks.StepTime) (raw, times json.RawMessage, err error) {
	if raw, err = json.Marshal(content); err == nil {
		times, err = json.Marshal(steps)
	}
	return raw, times, err
}

// noteFor is the history line of version 1. It is cut by character, so an emoji is never split.
func noteFor(request string) string {
	request = strings.TrimSpace(request)
	if chars := []rune(request); len(chars) > 280 {
		request = string(chars[:280]) + "…"
	}
	return `Written from "` + request + `"` // the app translates this
}

type editedRecipe struct {
	Saved   bool           `json:"saved"`
	Version *recipeVersion `json:"version"`
	Changes *changes       `json:"changes"`
	checked
}

// changes are the places of what is new or different in the new content.
type changes struct {
	Ingredients []int `json:"ingredients"`
	Steps       []int `json:"steps"`
}

// editRecipe applies the cook's change and saves the result as the variant's next version.
func (s *api) editRecipe(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		kitchenOptions
		source
		Change string `json:"change"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := errors.Join(body.kitchenOptions.check(), body.source.check()); err != nil {
		return err
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		var from variantNow
		kitchen, err := s.kitchen(ctx, m, body.kitchenOptions, func(tx db.Tx, _ []allergy.Eater) (err error) {
			from, err = findVariant(ctx, tx, m, body.source, false)
			return err
		})
		if err != nil {
			return nil, err
		}
		edited, err := tasks.Edit{Kitchen: kitchen, Recipe: from.Source, Change: body.Change}.Run(ctx, s.gateway)
		if err != nil {
			return nil, err
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			check, err := checkFor(ctx, tx, m, body.Eaters, edited.Content)
			if err != nil {
				return nil, err
			}
			if check.blocked() {
				return editedRecipe{checked: check}, nil
			}
			// Still the version the cook saw? Locked, so nobody can take the next number.
			if _, err := findVariant(ctx, tx, m, body.source, true); err != nil {
				return nil, err
			}
			content, times, err := forStoring(edited.Content, edited.Times)
			if err != nil {
				return nil, err
			}
			var id pgtype.UUID
			err = tx.QueryRow(ctx, `
				insert into public.recipe_version (household_id, recipe_variant_id, version, content, change_note, step_times, from_steps)
				values ($1, $2, $3, $4, $5, $6, $7) returning id`,
				m.household, body.VariantID, body.Version+1, content, edited.ChangeNote, times, edited.FromSteps).Scan(&id)
			if err != nil {
				return nil, err
			}
			version, err := readVersion(ctx, tx, m, id)
			if err != nil {
				return nil, err
			}
			different := changesBetween(from.Content, edited.Content)
			return editedRecipe{Saved: true, Version: version, Changes: &different, checked: check}, nil
		}, nil
	})
}

func changesBetween(before, after tasks.Content) changes {
	ingredients := func(c tasks.Content) []string {
		lines := make([]string, len(c.Ingredients))
		for i, in := range c.Ingredients {
			amount, _ := json.Marshal([]any{in.Quantity, in.Unit})
			lines[i] = allergy.Normalize(in.Name) + string(amount)
		}
		return lines
	}
	steps := func(c tasks.Content) []string {
		lines := make([]string, len(c.Steps))
		for i, step := range c.Steps {
			lines[i] = allergy.Normalize(step)
		}
		return lines
	}
	// A step that only moved, because one before it went away, isn't a change.
	return changes{notIn(ingredients(before), ingredients(after)), notIn(steps(before), steps(after))}
}

// notIn lists the places in after of what isn't in before, each of which counts once.
func notIn(before, after []string) []int {
	places := []int{}
	for i, line := range after {
		if at := slices.Index(before, line); at >= 0 {
			before = slices.Delete(before, at, at+1)
		} else {
			places = append(places, i)
		}
	}
	return places
}

type madeVariant struct {
	Saved   bool           `json:"saved"`
	Variant *recipeVariant `json:"variant"`
	checked
}

// makeVariant saves a named variant next to the one it is made from, which stays as it is.
func (s *api) makeVariant(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		kitchenOptions
		source
		Request string `json:"request"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := errors.Join(body.kitchenOptions.check(), body.source.check()); err != nil {
		return err
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		var from variantNow
		kitchen, err := s.kitchen(ctx, m, body.kitchenOptions, func(tx db.Tx, _ []allergy.Eater) (err error) {
			from, err = findVariant(ctx, tx, m, body.source, false)
			return err
		})
		if err != nil {
			return nil, err
		}
		made, err := tasks.Vary{Kitchen: kitchen, Recipe: from.Source, Request: body.Request}.Run(ctx, s.gateway)
		if err != nil {
			return nil, err
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			check, err := checkFor(ctx, tx, m, body.Eaters, made.Content)
			if err != nil {
				return nil, err
			}
			if check.blocked() {
				return madeVariant{checked: check}, nil
			}
			content, times, err := forStoring(made.Content, made.Times)
			if err != nil {
				return nil, err
			}
			var variant recipeVariant
			var version pgtype.UUID
			// It gets a number when the recipe has a variant with this name already.
			err = tx.QueryRow(ctx, `select variant_id, variant_name, version_id from public.create_recipe_variant($1, $2, $3, $4, $5, $6, $7)`,
				m.household, from.recipe, made.Name, content, made.ChangeNote, times, from.version).Scan(&variant.ID, &variant.Name, &version)
			if err != nil {
				return nil, err
			}
			if variant.Current, err = readVersion(ctx, tx, m, version); err != nil {
				return nil, err
			}
			return madeVariant{Saved: true, Variant: &variant, checked: check}, nil
		}, nil
	})
}

// addStepTimes asks once for the times of a recipe saved before there were any. They go into the version that is
// there: the recipe doesn't change, so it gets no new one.
func (s *api) addStepTimes(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		aiOptions
		source
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := errors.Join(body.aiOptions.check(), body.source.check()); err != nil {
		return err
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		var from variantNow
		err := s.db.AsUser(ctx, m.user, func(tx db.Tx) (err error) {
			from, err = findVariant(ctx, tx, m, body.source, false)
			return err
		})
		if err != nil {
			return nil, err
		}
		steps := from.Times
		if steps == nil { // else someone was faster, and there is nothing to pay for
			if steps, err = (tasks.Time{Locale: body.locale(), Household: m.household.String(), Recipe: from.Source}).Run(ctx, s.gateway); err != nil {
				return nil, err
			}
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			times, err := json.Marshal(steps)
			if err != nil {
				return nil, err
			}
			// When two people ask at once, the first answer stays and both get it.
			_, err = tx.Exec(ctx, `
				update public.recipe_version set step_times = $3
				where id = $1 and household_id = $2 and step_times is null`, from.version, m.household, times)
			if err != nil {
				return nil, err
			}
			version, err := readVersion(ctx, tx, m, from.version)
			return map[string]*recipeVersion{"version": version}, err
		}, nil
	})
}

// readItem is what was read, and the product of the catalogue it is.
type readItem struct {
	tasks.ListItem
	Product *productMatch `json:"product"` // null: nothing close enough
}

type productMatch struct {
	Ordinal     int         `json:"-"`
	ID          pgtype.UUID `json:"id"`
	Name        string      `json:"name"`
	DefaultUnit *string     `json:"default_unit"`
	Score       float64     `json:"score"` // 0.5 to 1; 1 is the same name
}

// readList turns a typed or dictated text into pantry changes or shopping list items, for the phone to show.
// Nothing is saved.
func (s *api) readList(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	var body struct {
		aiOptions
		Text     string `json:"text"`
		Shopping bool   `json:"shopping"`
	}
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	return s.askAI(w, r, session, body.ID, body, func(ctx context.Context, m member) (save, error) {
		found, err := tasks.ReadList{
			Locale: body.locale(), Household: m.household.String(), Text: body.Text, Today: body.today(), Shopping: body.Shopping,
		}.Run(ctx, s.gateway)
		if err != nil {
			return nil, err
		}
		items := make([]readItem, len(found))
		names := make([]string, len(found))
		for i, item := range found {
			items[i].ListItem = item
			names[i] = item.Name
		}
		// Not worth losing the answer for: without a match, saving adds a new product.
		err = s.db.AsUser(ctx, m.user, func(tx db.Tx) error {
			matches, err := rows[productMatch](ctx, tx, `
				select ordinal, product_id as id, canonical_name as name, default_unit, round(score::numeric, 2)::float8 as score
				from public.match_products($1)`, names)
			for _, match := range matches {
				if match.Ordinal >= 1 && match.Ordinal <= len(items) {
					items[match.Ordinal-1].Product = &match
				}
			}
			return err
		})
		if err != nil {
			s.log.ErrorContext(ctx, "couldn't match products", "id", requestID(ctx), "error", db.SafeError(err))
		}
		return func(context.Context, db.Tx, member) (any, error) {
			return map[string][]readItem{"items": items}, nil
		}, nil
	})
}

// aiProblem is how the gateway's error reaches the app. Never which provider it was, or what it said.
func aiProblem(err *ai.Error) *Problem {
	switch err.Code {
	case ai.BadRequest: // our own words about the request
		return invalid("%s.", strings.TrimSuffix(err.Message, "."))
	case ai.TooLong:
		return &Problem{Status: http.StatusBadRequest, Code: "text_too_long", Message: err.Message + "."}
	case ai.Refused:
		return aiRefused
	case ai.InvalidOutput:
		return aiInvalidOutput
	case ai.Timeout:
		return aiTimeout
	}
	return aiUnavailable
}

var (
	aiInvalidOutput = &Problem{Status: http.StatusBadGateway, Code: "invalid_output", Message: "The AI's answer couldn't be used. Try again."}
	aiRefused       = &Problem{Status: http.StatusBadRequest, Code: "ai_refused", Message: "The AI won't answer this text. Write it differently."}
	aiTimeout       = &Problem{Status: http.StatusGatewayTimeout, Code: "timeout", Message: "The AI took too long. Try again."}
	aiUnavailable   = &Problem{Status: http.StatusServiceUnavailable, Code: "ai_unavailable", Message: "The AI can't be reached right now. Try again later."}
)
