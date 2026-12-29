package store

import (
	"bytes"
	"encoding/base64"
	"errors"
	"log/slog"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/testdb"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

const (
	key    = "sk-made-up-0123456789-wxyz"
	adminA = "aaaaaaaa-0000-0000-0000-000000000001"
)

func newVault(t *testing.T, text string) *vault.Vault {
	t.Helper()
	v, err := vault.New([]byte(text))
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func newStore(t *testing.T) (*Store, *testdb.Database, *bytes.Buffer) {
	t.Helper()
	d := testdb.New(t)
	_, err := d.Owner.Exec(t.Context(), `
		with u as (insert into auth.users (id, email) values ('`+adminA+`', 'admin@example.test') returning id)
		insert into public.app_admin (user_id) select id from u`)
	if err != nil {
		t.Fatal(err)
	}
	var log bytes.Buffer
	return New(d.DB, newVault(t, "0123456789abcdef0123456789abcdef"), slog.New(slog.NewTextHandler(&log, nil))), d, &log
}

func TestKeysAreStoredEncrypted(t *testing.T) {
	s, d, log := newStore(t)
	admin := testdb.UUID(t, adminA)
	for _, p := range []ai.Provider{ai.Anthropic, ai.Meta} {
		if err := s.SaveKey(t.Context(), admin, p, key, map[string]any{"ok": true}, true); err != nil {
			t.Fatal(err)
		}
	}
	// Everything the tables hold, as a dump would have it.
	var dump string
	err := d.Owner.QueryRow(t.Context(), `
		select concat((select json_agg(p) from public.ai_provider p), (select json_agg(h) from public.ai_setting_history h),
			(select string_agg(encode(key_encrypted, 'escape'), ' ') from public.ai_provider))`).Scan(&dump)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(dump, key[:12]) || strings.Contains(dump, base64.StdEncoding.EncodeToString([]byte(key))) {
		t.Error("the database holds the key")
	}
	if !strings.Contains(dump, `"key_last4":"wxyz"`) {
		t.Error("the last 4 characters aren't stored")
	}

	settings, err := s.Settings(t.Context())
	want := ai.Settings{Chosen: true, Providers: []ai.Target{{Provider: ai.Anthropic, Key: key}, {Provider: ai.Meta, Key: key}}, Tasks: map[string]ai.Provider{}}
	if err != nil || !reflect.DeepEqual(settings, want) {
		t.Errorf("settings: %+v, %v", settings, err)
	}
	if got, err := s.Key(t.Context(), admin, ai.Meta); err != nil || got != key {
		t.Errorf("the key for a test: %q, %v", got, err)
	}
	state, err := s.State(t.Context(), admin)
	if err != nil || bytes.Contains(state, []byte(key[:12])) || bytes.Contains(state, []byte("encrypted")) {
		t.Errorf("state: %s, %v", state, err)
	}

	// Someone who can write to the database moves Meta's key to Anthropic's place, to have it sent there.
	_, err = d.Owner.Exec(t.Context(), `
		update public.ai_provider set key_encrypted = (select key_encrypted from public.ai_provider where provider = 'meta')
		where provider = 'anthropic'`)
	if err != nil {
		t.Fatal(err)
	}
	settings, err = s.Settings(t.Context())
	if err != nil || !reflect.DeepEqual(settings.Providers, want.Providers[1:]) {
		t.Errorf("with a swapped key: %+v, %v", settings, err)
	}
	if !strings.Contains(log.String(), "provider=anthropic") || strings.Contains(log.String(), key[:12]) {
		t.Errorf("log: %s", log)
	}
}

func TestOnlyAnAdminMayAskForAKey(t *testing.T) {
	s, d, _ := newStore(t)
	if err := s.SaveKey(t.Context(), testdb.UUID(t, adminA), ai.Meta, key, nil, false); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Owner.Exec(t.Context(), `delete from public.app_admin`); err != nil {
		t.Fatal(err)
	}
	if got, err := s.Key(t.Context(), testdb.UUID(t, adminA), ai.Meta); err == nil || got != "" {
		t.Errorf("got %q, %v", got, err)
	}
}

func TestStartingWithoutTheMasterKey(t *testing.T) {
	s, d, log := newStore(t)
	quiet := slog.New(slog.DiscardHandler)
	if err := New(d.DB, nil, quiet).Check(t.Context()); err != nil {
		t.Errorf("no key is stored, but: %v", err)
	}
	// Turned off, so it isn't among the routes, and counts all the same.
	if err := s.SaveKey(t.Context(), testdb.UUID(t, adminA), ai.Gemini, key, nil, false); err != nil {
		t.Fatal(err)
	}
	if err := New(d.DB, nil, quiet).Check(t.Context()); err == nil || !strings.Contains(err.Error(), "MERINDE_MASTER_KEY") {
		t.Errorf("a stored key and no master key: %v", err)
	}
	if err := s.Check(t.Context()); err != nil {
		t.Errorf("with the master key: %v", err)
	}
	if err := s.SaveKey(t.Context(), testdb.UUID(t, adminA), ai.Meta, key, nil, true); err != nil {
		t.Fatal(err)
	}
	other := New(d.DB, newVault(t, "another-master-key-0123456789abc"), s.log)
	if err := other.Check(t.Context()); err != nil || !strings.Contains(log.String(), "can't be read") {
		t.Errorf("with another master key: %v, log %s", err, log)
	}
	// Meta was chosen. That its key can't be read doesn't make it Anthropic's turn.
	router := ai.NewRouter(other.Settings, map[ai.Provider]string{ai.Anthropic: "env", ai.Meta: "env"}, s.log)
	if got := router.Targets(t.Context(), "recipe-generate"); len(got) != 0 {
		t.Errorf("with another master key, requests go to %s", got[0].Provider)
	}
	if !strings.Contains(log.String(), "none of the providers chosen") {
		t.Errorf("log: %s", log)
	}
}

func TestUsageRecords(t *testing.T) {
	s, d, _ := newStore(t)
	const home = "bbbbbbbb-0000-0000-0000-000000000001"
	if _, err := d.Owner.Exec(t.Context(), `insert into public.household (id, name) values ('`+home+`', 'Acasa')`); err != nil {
		t.Fatal(err)
	}
	in, out := 100, 20
	for _, household := range []string{home, "", "bbbbbbbb-0000-0000-0000-00000000dead"} {
		err := s.Record(t.Context(), ai.Usage{
			Household: household, Function: "recipe-edit", Provider: ai.Meta, Model: "muse-spark-1.3",
			OK: household == home, Duration: 1500 * time.Millisecond, PromptTokens: &in, CompletionTokens: &out,
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	var got string
	err := d.Owner.QueryRow(t.Context(), `
		select string_agg(concat_ws(' ', coalesce(household_id::text, '-'), function, provider, model, ok, duration_ms, prompt_tokens, completion_tokens), '; ' order by created_at)
		from public.ai_usage`).Scan(&got)
	rest := " recipe-edit meta muse-spark-1.3 "
	if want := home + rest + "t 1500 100 20; -" + rest + "f 1500 100 20; -" + rest + "f 1500 100 20"; err != nil || got != want {
		t.Errorf("got  %s, %v\nwant %s", got, err, want)
	}
}

// A request's login can reach neither the keys nor the backend's functions.
func TestRequestsCantReadSettings(t *testing.T) {
	_, d, _ := newStore(t)
	for _, sql := range []db.SQL{`select public.ai_routes()`, `select public.ai_has_keys()`, `select provider from public.ai_provider`} {
		err := d.AsUser(t.Context(), testdb.UUID(t, adminA), func(tx db.Tx) error {
			_, err := tx.Exec(t.Context(), sql)
			return err
		})
		if pg, ok := errors.AsType[*pgconn.PgError](err); !ok || pg.Code != "42501" {
			t.Errorf("%s: %v", sql, err)
		}
	}
}
