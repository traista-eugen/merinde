package admin

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

const (
	// A passed key test this fresh isn't repeated, so Undo is immediate.
	testFresh = 10 * time.Minute
	// settingsTime has room for the tests on sample data and the database around them.
	settingsTime = primaryTime + 30*time.Second
)

// keyFormat: no spaces or line breaks, and long enough that the 4 characters shown give nothing away.
var keyFormat = regexp.MustCompile(`^[\x21-\x7e]{16,400}$`)

// request is what the page asks for. Every action answers with the settings after it.
//
//	state
//	save_key       provider, key
//	remove_key     provider
//	set_order      expected, order; age_rule_settled to turn on Gemini
//	set_model      provider, model
//	set_task       task, provider or null
//	test_samples   provider
type request struct {
	Action   string          `json:"action"`
	Provider *string         `json:"provider"`
	Key      json.RawMessage `json:"key"`
	Expected []string        `json:"expected"`
	Order    []string        `json:"order"`
	AgeRule  bool            `json:"age_rule_settled"`
	Model    string          `json:"model"`
	Task     string          `json:"task"`
}

// stored is what the database has. A key is never in it.
type stored struct {
	Order     []ai.Provider `json:"order"`
	Providers map[ai.Provider]struct {
		Model      *string         `json:"model"`
		KeyLast4   *string         `json:"key_last4"`
		KeySavedAt *time.Time      `json:"key_saved_at"`
		KeySavedBy *string         `json:"key_saved_by"`
		KeyTest    *keyTest        `json:"key_test"`
		SampleTest json.RawMessage `json:"sample_test"`
	} `json:"providers"`
	Tasks      json.RawMessage `json:"tasks"`
	MonthStart time.Time       `json:"month_start"`
	Usage      []struct {
		Provider         ai.Provider `json:"provider"`
		Model            string      `json:"model"`
		Calls            int64       `json:"calls"`
		Failed           int64       `json:"failed"`
		TotalMs          int64       `json:"total_ms"`
		TimedCalls       int64       `json:"timed_calls"`
		PromptTokens     int64       `json:"prompt_tokens"`
		CompletionTokens int64       `json:"completion_tokens"`
	} `json:"usage"`
	History json.RawMessage `json:"history"`
	// unreadable are the providers whose saved key this server can't decrypt.
	unreadable []ai.Provider
}

func (s stored) model(p ai.Provider) string {
	if m := s.Providers[p].Model; m != nil && ai.IsListed(p, *m) {
		return *m
	}
	return ai.DefaultModel(p)
}

// settings does one action of the page. `saved_not_read` means the change was saved but the settings after it
// couldn't be read; any other 5xx says nothing about whether it was.
func (s *site) settings(c call) (any, error) {
	http.NewResponseController(c.w).SetWriteDeadline(time.Now().Add(settingsTime + 5*time.Second))
	ctx, cancel := context.WithTimeout(c.r.Context(), settingsTime)
	defer cancel()
	admin, err := s.admin(c)
	if err != nil {
		return nil, err
	}
	var r request
	if err := c.read(&r); err != nil {
		return nil, err
	}
	before, err := s.state(ctx, admin)
	if err != nil {
		return nil, databaseRefusal(err)
	}
	after := before
	if r.Action != "state" {
		err := databaseRefusal(s.act(ctx, admin, r, before))
		// Without a clear refusal it may have been saved, for example when the connection broke during the commit.
		if _, refused := errors.AsType[*refusal](err); !refused {
			s.Changed()
		}
		if err != nil {
			return nil, err
		}
		if after, err = s.state(ctx, admin); err != nil {
			return nil, errors.Join(refuse(http.StatusBadGateway, "saved_not_read"), err)
		}
	}
	return map[string]any{"state": s.describe(after)}, nil
}

func (s *site) state(ctx context.Context, admin pgtype.UUID) (state stored, err error) {
	raw, err := s.Store.State(ctx, admin)
	if err != nil {
		return state, err
	}
	if err := json.Unmarshal(raw, &state); err != nil {
		return state, err
	}
	for p, row := range state.Providers {
		if row.KeyLast4 == nil {
			continue
		}
		if _, err := s.Store.Key(ctx, admin, p); errors.Is(err, vault.ErrUnreadable) {
			state.unreadable = append(state.unreadable, p)
		} else if err != nil {
			return state, err
		}
	}
	return state, nil
}

func databaseRefusal(err error) error {
	pg, ok := errors.AsType[*pgconn.PgError](err)
	if !ok {
		return err
	}
	switch {
	case pg.Code == "PT409":
		return refuse(http.StatusConflict, "conflict")
	case pg.Code == "42501" && pg.Routine == "exec_stmt_raise":
		return refuse(http.StatusForbidden, "not_admin")
	case pg.Code == "22023" && pg.Routine == "exec_stmt_raise": // our own words
		return &refusal{Status: http.StatusBadRequest, Code: "not_possible", Message: pg.Message}
	}
	return err
}

func bad(code string) error { return refuse(http.StatusBadRequest, code) }

func provider(name *string) (ai.Provider, error) {
	if name == nil || !slices.Contains(ai.Providers, ai.Provider(*name)) {
		return "", bad("unknown_provider")
	}
	return ai.Provider(*name), nil
}

func providers(names []string) ([]ai.Provider, error) {
	if names == nil {
		return nil, bad("bad_request")
	}
	list := make([]ai.Provider, len(names))
	for i, name := range names {
		var err error
		if list[i], err = provider(&name); err != nil {
			return nil, err
		}
	}
	return list, nil
}

func (s *site) act(ctx context.Context, admin pgtype.UUID, r request, state stored) error {
	switch r.Action {
	case "save_key":
		p, err := provider(r.Provider)
		if err != nil {
			return err
		}
		var key string
		if json.Unmarshal(r.Key, &key) != nil || !keyFormat.MatchString(strings.TrimSpace(key)) {
			return bad("bad_key_format")
		}
		key = strings.TrimSpace(key)
		test := testKey(ctx, s.Gateway, ai.Target{Provider: p, Model: state.model(p), Key: key})
		if !test.OK {
			return failedTest(test)
		}
		// Gemini waits for its age rule, so a key alone doesn't turn it on.
		return s.Store.SaveKey(ctx, admin, p, key, test, p != ai.Gemini)

	case "remove_key":
		p, err := provider(r.Provider)
		if err != nil {
			return err
		}
		return s.Store.RemoveKey(ctx, admin, p)

	case "set_order":
		expected, err := providers(r.Expected)
		if err != nil {
			return err
		}
		order, err := providers(r.Order)
		if err != nil {
			return err
		}
		turnedOn := func(p ai.Provider) bool { return !slices.Contains(expected, p) }
		if slices.Contains(order, ai.Gemini) && turnedOn(ai.Gemini) && !r.AgeRule {
			return bad("age_rule")
		}
		for i, p := range order {
			newFirst := i == 0 && (len(expected) == 0 || p != expected[0])
			if turnedOn(p) || newFirst {
				if err := s.needsWorkingKey(ctx, admin, state, p, state.model(p)); err != nil {
					return err
				}
			}
		}
		return s.Store.SetOrder(ctx, admin, expected, order)

	case "set_model":
		p, err := provider(r.Provider)
		if err != nil {
			return err
		}
		if !ai.IsListed(p, r.Model) {
			return bad("unknown_model")
		}
		// An account can have a working key and no access to this model.
		if slices.Contains(state.Order, p) {
			if err := s.needsWorkingKey(ctx, admin, state, p, r.Model); err != nil {
				return err
			}
		}
		return s.Store.SetModel(ctx, admin, p, r.Model)

	case "set_task":
		if _, ok := ai.TaskGroups[r.Task]; !ok {
			return bad("unknown_task")
		}
		if r.Provider == nil {
			return s.Store.SetTask(ctx, admin, r.Task, nil)
		}
		p, err := provider(r.Provider)
		if err != nil {
			return err
		}
		return s.Store.SetTask(ctx, admin, r.Task, &p)

	case "test_samples":
		p, err := provider(r.Provider)
		if err != nil {
			return err
		}
		key, err := s.key(ctx, admin, p)
		if err != nil {
			return err
		}
		samples := testOnSamples(ctx, s.Gateway, ai.Target{Provider: p, Model: state.model(p), Key: key}, s.now())
		return s.Store.SaveTest(ctx, admin, p, nil, samples)
	}
	return bad("unknown_action")
}

func failedTest(test keyTest) error {
	return &refusal{Status: http.StatusUnprocessableEntity, Code: "key_test_failed", Reason: *test.Error}
}

// needsWorkingKey tests the key a provider would run on, unless it just passed.
func (s *site) needsWorkingKey(ctx context.Context, admin pgtype.UUID, state stored, p ai.Provider, model string) error {
	if last := state.Providers[p].KeyTest; last != nil && last.OK && last.Model == model && s.now().Sub(last.At) < testFresh {
		return nil
	}
	key, err := s.key(ctx, admin, p)
	if err != nil {
		return err
	}
	test := testKey(ctx, s.Gateway, ai.Target{Provider: p, Model: model, Key: key})
	// A failed try of another model says nothing about the model in use.
	if test.OK || model == state.model(p) {
		if err := s.Store.SaveTest(ctx, admin, p, test, nil); err != nil {
			return err
		}
	}
	if !test.OK {
		return failedTest(test)
	}
	return nil
}

// key is the one saved here, or else the one in the server's settings.
func (s *site) key(ctx context.Context, admin pgtype.UUID, p ai.Provider) (string, error) {
	key, err := s.Store.Key(ctx, admin, p)
	switch {
	case errors.Is(err, vault.ErrUnreadable):
		s.Log.ErrorContext(ctx, "a provider's key can't be read", "provider", p, "error", db.SafeError(err))
		return "", bad("key_unreadable")
	case err != nil:
		return "", err
	case key != "":
		return key, nil
	case s.Keys[p] != "":
		return s.Keys[p], nil
	}
	return "", bad("no_key")
}

// --- What the page shows ---

type shownProvider struct {
	ID         ai.Provider     `json:"id"`
	Label      string          `json:"label"`
	Model      string          `json:"model"`
	Models     []ai.Model      `json:"models"`
	Key        *shownKey       `json:"key"`
	KeyTest    *keyTest        `json:"key_test"`
	SampleTest json.RawMessage `json:"sample_test"`
}

type shownKey struct {
	// Source is "saved" here, or "secret": in the server's settings.
	Source  string     `json:"source"`
	Last4   string     `json:"last4,omitempty"`
	SavedAt *time.Time `json:"saved_at,omitempty"`
	SavedBy *string    `json:"saved_by,omitempty"`
	// Unreadable: not with this master key. The provider isn't used until the key is saved again.
	Unreadable bool `json:"unreadable,omitempty"`
}

type shownUsage struct {
	Provider   ai.Provider `json:"provider"`
	Calls      int64       `json:"calls"`
	Failed     int64       `json:"failed"`
	TotalMs    int64       `json:"total_ms"`
	TimedCalls int64       `json:"timed_calls"`
	CostUSD    float64     `json:"cost_usd"`
}

// describe adds names, models and prices to the stored settings.
func (s *site) describe(state stored) any {
	list := []shownProvider{}
	usage := []shownUsage{}
	for _, p := range ai.Providers {
		row := state.Providers[p]
		one := shownProvider{ID: p, Label: ai.Catalogue[p].Label, Model: state.model(p), Models: ai.Catalogue[p].Models,
			KeyTest: row.KeyTest, SampleTest: row.SampleTest}
		if row.KeyLast4 != nil {
			one.Key = &shownKey{"saved", *row.KeyLast4, row.KeySavedAt, row.KeySavedBy, slices.Contains(state.unreadable, p)}
		} else if s.Keys[p] != "" {
			one.Key = &shownKey{Source: "secret"}
		}
		list = append(list, one)

		sum := shownUsage{Provider: p}
		for _, u := range state.Usage {
			if u.Provider != p {
				continue
			}
			// Models outside the list (Spark 1.2, for audio) cost the same as the first one.
			models := ai.Catalogue[p].Models
			price := models[max(0, slices.IndexFunc(models, func(m ai.Model) bool { return m.ID == u.Model }))].Price
			sum.Calls += u.Calls
			sum.Failed += u.Failed
			sum.TotalMs += u.TotalMs
			sum.TimedCalls += u.TimedCalls
			sum.CostUSD += (float64(u.PromptTokens)*price.Input + float64(u.CompletionTokens)*price.Output) / 1_000_000
		}
		if sum.Calls > 0 {
			usage = append(usage, sum)
		}
	}
	order := state.Order
	if order == nil {
		order = []ai.Provider{}
	}
	return map[string]any{
		"order": order, "providers": list, "tasks": state.Tasks, "month_start": state.MonthStart, "usage": usage, "history": state.History,
		"server": s.Server(),
	}
}
