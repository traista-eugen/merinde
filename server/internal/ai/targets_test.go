package ai

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"reflect"
	"strings"
	"testing"
	"time"
)

// The counterparts of targets_test.ts.

var saved = Settings{
	Providers: []Target{
		{Anthropic, "claude-haiku-5-5", "a"}, {OpenAI, "gpt-6-luna", "o"}, {Meta, "muse-spark-1.3", "m"},
	},
	Tasks: map[string]Provider{"receipts": OpenAI},
}

type settingsFake struct {
	answers []any // Settings or error
	reads   int
	now     time.Time
	log     bytes.Buffer
	router  *Router
}

func newSettings(keys map[Provider]string, answers ...any) *settingsFake {
	f := &settingsFake{answers: answers, now: time.Unix(0, 0)}
	f.router = NewRouter(func(context.Context) (Settings, error) {
		answer := f.answers[f.reads]
		f.reads++
		if err, ok := answer.(error); ok {
			return Settings{}, err
		}
		return answer.(Settings), nil
	}, keys, slog.New(slog.NewTextHandler(&f.log, nil)))
	f.router.now = func() time.Time { return f.now }
	return f
}

func (f *settingsFake) expect(t *testing.T, task string, want ...Provider) {
	t.Helper()
	var got []Provider
	for _, target := range f.router.Targets(t.Context(), task) {
		got = append(got, target.Provider)
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("%s: got %v, want %v", task, got, want)
	}
}

func TestTheAdminsOrderWithATasksOwnProviderFirst(t *testing.T) {
	f := newSettings(nil, saved)
	if got := f.router.Targets(t.Context(), "recipe-generate")[0]; got != saved.Providers[0] {
		t.Errorf("got %v", got.Provider)
	}
	f.expect(t, "recipe-edit", Anthropic, OpenAI, Meta)
	f.expect(t, "receipt-parse", OpenAI, Anthropic, Meta)
	f.expect(t, "other", Anthropic, OpenAI, Meta)
	if f.reads != 1 {
		t.Errorf("%d reads", f.reads)
	}
}

func TestAChangeIsPickedUpWithinAMinute(t *testing.T) {
	changed := Settings{Providers: saved.Providers[1:2]}
	f := newSettings(nil, saved, changed, saved)
	f.expect(t, "x", Anthropic, OpenAI, Meta)
	f.now = f.now.Add(time.Minute - 1)
	f.expect(t, "x", Anthropic, OpenAI, Meta)
	f.now = f.now.Add(1)
	f.expect(t, "x", OpenAI)
	// A change made here counts at once.
	f.router.Forget()
	f.expect(t, "x", Anthropic, OpenAI, Meta)
}

func TestUnreadableSettingsFallBack(t *testing.T) {
	down := errors.New("down")
	f := newSettings(map[Provider]string{OpenAI: "env-o"}, saved, down)
	f.expect(t, "x", Anthropic, OpenAI, Meta)
	f.now = f.now.Add(10 * time.Minute)
	f.expect(t, "x", Anthropic, OpenAI, Meta)

	f = newSettings(map[Provider]string{Meta: "env-m", OpenAI: "env-o"}, down)
	want := []Target{{OpenAI, "gpt-6-luna", "env-o"}, {Meta, "muse-spark-1.3", "env-m"}}
	if got := f.router.Targets(t.Context(), "x"); !reflect.DeepEqual(got, want) {
		t.Errorf("got %d targets", len(got))
	}
}

func TestAFailedFirstReadIsTriedAgainSoon(t *testing.T) {
	down := errors.New("down")
	// The keys are only on the admin website: nothing else to go on.
	f := newSettings(nil, down, saved)
	f.expect(t, "x")
	f.expect(t, "x", Anthropic, OpenAI, Meta)

	f = newSettings(map[Provider]string{OpenAI: "env-o"}, down, saved)
	f.expect(t, "x", OpenAI)
	f.now = f.now.Add(settingsRetry - 1)
	f.expect(t, "x", OpenAI)
	if f.reads != 1 {
		t.Errorf("%d reads", f.reads)
	}
	f.now = f.now.Add(1)
	f.expect(t, "x", Anthropic, OpenAI, Meta)
}

func TestNothingSetUsesTheServersKeysAndNeverGemini(t *testing.T) {
	newSettings(map[Provider]string{Gemini: "env-g", Anthropic: "env-a"}, Settings{}).expect(t, "x", Anthropic)
}

func TestAProviderThatCantBeUsedIsSkippedWithoutLoggingItsKey(t *testing.T) {
	f := newSettings(nil, Settings{Providers: []Target{
		{Meta, "muse-spark-1.3-contributor", "sk-hidden"}, {"nobody", "x", "sk-hidden"}, saved.Providers[1],
	}})
	f.expect(t, "x", OpenAI)
	if log := f.log.String(); strings.Contains(log, "sk-hidden") || strings.Count(log, "skipping") != 2 {
		t.Errorf("logged %q", log)
	}
}

func TestMissingModelAndKeyUseTheDefaults(t *testing.T) {
	f := newSettings(map[Provider]string{OpenAI: "env-o"}, Settings{Providers: []Target{{Provider: OpenAI}, {Provider: Meta}}})
	want := []Target{{OpenAI, "gpt-6-luna", "env-o"}}
	if got := f.router.Targets(t.Context(), "x"); !reflect.DeepEqual(got, want) {
		t.Errorf("got %d targets", len(got))
	}
}
