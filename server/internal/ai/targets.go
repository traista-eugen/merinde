package ai

import (
	"context"
	"log/slog"
	"slices"
	"sync"
	"time"
)

// Settings are what an admin set on the website.
type Settings struct {
	// Chosen: an admin chose the providers. It says so also when none of them
	// can be used, so nobody else gets the request instead.
	Chosen bool
	// Providers in use, the primary first. An empty model or key means the
	// default model and the key in the server's settings.
	Providers []Target
	// Tasks has the provider that goes first for a task group.
	Tasks map[string]Provider
}

const (
	// settingsTime: another program's change is picked up within this time.
	settingsTime    = time.Minute
	settingsTimeout = 5 * time.Second
)

// Router finds the providers for a task: the admin's settings (decisions 0008
// and 0009), or the keys in the server's settings when nothing is set there.
//
// It keeps the settings for a minute. When they can't be read it uses the last
// ones it had: a database hiccup must not stop every AI feature. But it never
// guesses. Before the first successful read, and after a change it hasn't read
// yet, there is no provider at all: names and allergies must not go to one the
// admin may have turned off.
type Router struct {
	read func(ctx context.Context) (Settings, error)
	keys map[Provider]string
	log  *slog.Logger
	now  func() time.Time

	mu     sync.Mutex
	known  bool
	cached Settings
	next   time.Time
}

// NewRouter reads the settings through read; keys are the server's own.
func NewRouter(read func(ctx context.Context) (Settings, error), keys map[Provider]string, log *slog.Logger) *Router {
	return &Router{read: read, keys: keys, log: log, now: time.Now}
}

// Forget is for after a change: what was read before doesn't count any more.
func (r *Router) Forget() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.known, r.next = false, time.Time{}
}

// Targets lists the providers for a task, the primary first.
func (r *Router) Targets(ctx context.Context, task string) []Target {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.now().Before(r.next) {
		r.refresh(ctx)
	}
	if !r.known {
		return nil
	}
	if !r.cached.Chosen {
		return r.fallback()
	}
	first := r.cached.Tasks[groupOf(task)]
	targets := slices.Clone(r.cached.Providers)
	slices.SortStableFunc(targets, func(a, b Target) int {
		switch {
		case a.Provider == b.Provider:
			return 0
		case a.Provider == first:
			return -1
		case b.Provider == first:
			return 1
		}
		return 0
	})
	return targets
}

// refresh reads the settings. Calls that come meanwhile wait for it.
func (r *Router) refresh(ctx context.Context) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), settingsTimeout)
	defer cancel()
	settings, err := r.read(ctx)
	if err != nil {
		// Not the error's text: this read has the keys.
		if r.known {
			r.log.ErrorContext(ctx, "ai: couldn't read the AI settings; the last ones stay in use")
			r.next = r.now().Add(settingsTime)
		} else {
			r.log.ErrorContext(ctx, "ai: couldn't read the AI settings; no provider is used until they can be read")
		}
		return
	}
	r.known, r.next = true, r.now().Add(settingsTime)
	r.cached = Settings{Chosen: settings.Chosen || len(settings.Providers) > 0, Tasks: settings.Tasks}
	for _, t := range settings.Providers {
		if _, ok := Catalogue[t.Provider]; !ok {
			r.log.ErrorContext(ctx, "ai: skipping an unknown provider", "provider", t.Provider)
			continue
		}
		if t.Model == "" {
			t.Model = DefaultModel(t.Provider)
		}
		if t.Key == "" {
			t.Key = r.keys[t.Provider]
		}
		switch {
		case !IsListed(t.Provider, t.Model):
			r.log.ErrorContext(ctx, "ai: skipping a provider, its model isn't in the list", "provider", t.Provider, "model", t.Model)
		case t.Key == "":
			r.log.ErrorContext(ctx, "ai: skipping a provider without a key", "provider", t.Provider)
		default:
			r.cached.Providers = append(r.cached.Providers, t)
		}
	}
	if r.cached.Chosen && len(r.cached.Providers) == 0 {
		r.log.ErrorContext(ctx, "ai: none of the providers chosen on the admin website can be used, so every AI request fails; "+
			"the keys in the server's settings aren't used instead")
	}
}

// fallback is for when no admin has chosen yet.
func (r *Router) fallback() []Target {
	var targets []Target
	for _, p := range defaultOrder {
		if key := r.keys[p]; key != "" {
			targets = append(targets, Target{Provider: p, Model: DefaultModel(p), Key: key})
		}
	}
	return targets
}
