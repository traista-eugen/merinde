// Package store keeps the AI settings, the providers' keys and the usage records in the database. The keys are
// encrypted here; the database never sees one.
package store

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

// Store reads and writes them.
type Store struct {
	db    *db.DB
	vault *vault.Vault // nil without a master key
	log   *slog.Logger
}

// New makes a store; v is nil when the settings have no master key.
func New(d *db.DB, v *vault.Vault, log *slog.Logger) *Store { return &Store{d, v, log} }

// errNoMasterKey is what someone reads who starts the program without the key it had.
var errNoMasterKey = errors.New("AI provider keys are stored encrypted, but MERINDE_MASTER_KEY isn't set: " +
	"set the one they were saved with")

// Check runs at the start, so a forgotten master key shows then and not at the first recipe. A wrong one only
// logs an error: keys can still be saved again on the admin website.
func (s *Store) Check(ctx context.Context) error {
	var saved bool
	err := s.db.AsService(ctx, func(tx db.Tx) error {
		return tx.QueryRow(ctx, `select public.ai_has_keys()`).Scan(&saved)
	})
	if err != nil {
		return fmt.Errorf("the AI settings: %w", err)
	}
	if saved && s.vault == nil {
		return errNoMasterKey
	}
	_, err = s.Settings(ctx)
	return err
}

type routes struct {
	Providers []struct {
		Provider ai.Provider `json:"provider"`
		Model    *string     `json:"model"`
		Key      *string     `json:"key_encrypted"` // hexadecimal
	} `json:"providers"`
	Tasks map[string]ai.Provider `json:"tasks"`
}

func (s *Store) routes(ctx context.Context) (r routes, err error) {
	var raw []byte
	err = s.db.AsService(ctx, func(tx db.Tx) error {
		return tx.QueryRow(ctx, `select public.ai_routes()`).Scan(&raw)
	})
	if err != nil {
		return r, err
	}
	return r, json.Unmarshal(raw, &r)
}

// Settings are what an admin set, for ai.NewRouter. A provider whose key can't be decrypted is left out: the
// others go on, and it doesn't quietly use the key in the server's settings instead. When none is left, Chosen
// still says that there was a choice.
func (s *Store) Settings(ctx context.Context) (ai.Settings, error) {
	r, err := s.routes(ctx)
	if err != nil {
		return ai.Settings{}, err
	}
	settings := ai.Settings{Chosen: len(r.Providers) > 0, Tasks: r.Tasks}
	for _, p := range r.Providers {
		target := ai.Target{Provider: p.Provider}
		if p.Model != nil {
			target.Model = *p.Model
		}
		if p.Key != nil {
			sealed, err := hex.DecodeString(*p.Key)
			if err == nil {
				target.Key, err = s.open(p.Provider, sealed)
			}
			if err != nil {
				s.log.ErrorContext(ctx, "ai: a provider's key can't be read, so it isn't used; save it again on the admin website",
					"provider", p.Provider)
				continue
			}
		}
		settings.Providers = append(settings.Providers, target)
	}
	return settings, nil
}

// keyName binds a stored key to its provider.
func keyName(p ai.Provider) string { return "ai key " + string(p) }

func (s *Store) open(p ai.Provider, sealed []byte) (string, error) {
	if s.vault == nil {
		return "", vault.ErrUnreadable
	}
	return s.vault.Open(keyName(p), sealed)
}

// Record writes one call to a provider, for ai.Gateway.
func (s *Store) Record(ctx context.Context, u ai.Usage) error {
	var household pgtype.UUID
	if u.Household != "" {
		if err := household.Scan(u.Household); err != nil {
			return err
		}
	}
	return s.db.AsService(ctx, func(tx db.Tx) error {
		// A household that was deleted meanwhile must not lose the record of what was paid.
		_, err := tx.Exec(ctx, `
			insert into public.ai_usage (household_id, function, provider, model, ok, duration_ms, prompt_tokens, completion_tokens)
			values ((select id from public.household where id = $1), $2, $3, $4, $5, $6, $7, $8)`,
			household, u.Function, u.Provider, u.Model, u.OK, u.Duration.Milliseconds(), u.PromptTokens, u.CompletionTokens)
		return err
	})
}

// --- For the admin website. The database functions check again that actor is an admin. ---

// Key is a provider's saved key; "" when there is none.
func (s *Store) Key(ctx context.Context, actor pgtype.UUID, p ai.Provider) (string, error) {
	var sealed []byte
	err := s.db.AsService(ctx, func(tx db.Tx) error {
		return tx.QueryRow(ctx, `select public.ai_provider_key($1, $2)`, actor, p).Scan(&sealed)
	})
	if err != nil || sealed == nil {
		return "", err
	}
	return s.open(p, sealed)
}

// SaveKey encrypts and stores a key that passed its test. turnOn puts a provider that isn't in use yet last in
// the order.
func (s *Store) SaveKey(ctx context.Context, actor pgtype.UUID, p ai.Provider, key string, test any, turnOn bool) error {
	if s.vault == nil {
		return errNoMasterKey
	}
	return s.db.AsService(ctx, func(tx db.Tx) error {
		_, err := tx.Exec(ctx, `select public.ai_save_key($1, $2, $3, $4, $5, $6)`,
			actor, p, s.vault.Seal(keyName(p), key), key[max(0, len(key)-4):], test, turnOn)
		return err
	})
}

// State is what the website shows, without any key.
func (s *Store) State(ctx context.Context, actor pgtype.UUID) (raw []byte, err error) {
	err = s.db.AsService(ctx, func(tx db.Tx) error {
		return tx.QueryRow(ctx, `select public.ai_admin_state($1)`, actor).Scan(&raw)
	})
	return raw, err
}

// RemoveKey deletes the saved key of a provider that isn't in use.
func (s *Store) RemoveKey(ctx context.Context, actor pgtype.UUID, p ai.Provider) error {
	return s.change(ctx, `select public.ai_remove_key($1, $2)`, actor, p)
}

// SetOrder sets the providers in use, the primary first. expected is what the page showed.
func (s *Store) SetOrder(ctx context.Context, actor pgtype.UUID, expected, order []ai.Provider) error {
	return s.change(ctx, `select public.ai_set_order($1, $2, $3)`, actor, expected, order)
}

// SetModel changes a provider's model.
func (s *Store) SetModel(ctx context.Context, actor pgtype.UUID, p ai.Provider, model string) error {
	return s.change(ctx, `select public.ai_set_model($1, $2, $3)`, actor, p, model)
}

// SetTask sends a task group to a provider; nil sends it back to the primary.
func (s *Store) SetTask(ctx context.Context, actor pgtype.UUID, group string, p *ai.Provider) error {
	return s.change(ctx, `select public.ai_set_task_provider($1, $2, $3)`, actor, group, p)
}

// SaveTest stores the last tests; nil leaves one as it was.
func (s *Store) SaveTest(ctx context.Context, actor pgtype.UUID, p ai.Provider, key, samples any) error {
	return s.change(ctx, `select public.ai_save_test($1, $2, $3, $4)`, actor, p, key, samples)
}

func (s *Store) change(ctx context.Context, sql db.SQL, args ...any) error {
	return s.db.AsService(ctx, func(tx db.Tx) error {
		_, err := tx.Exec(ctx, sql, args...)
		return err
	})
}
