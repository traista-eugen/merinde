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
	// Providers in use, the primary first. An empty model or key means the
	// default model and the key in the server's settings.
	Providers []Target
	// Tasks has the provider that goes first for a task group.
	Tasks map[string]Provider
}

const (
	// settingsTime: another program's change is picked up within this time.
	settingsTime = time.Minute
	// settingsRetry: until the first successful read, a failed one is tried
	// again after this.
	settingsRetry   = 2 * time.Second
	settingsTimeout = 5 * time.Second
)

// Router finds the providers for a task: the admin's settings (decisions 0008
// and 0009), or the keys in the server's settings when nothing is set there.
//
// It keeps the settings for a minute. When they can't be read it uses the last
// ones it had, however old, and before the first successful read the server's
// own keys: a database hiccup must not stop every AI feature.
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

// Forget makes the next call read the settings again, after a change.
func (r *Router) Forget() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.next = time.Time{}
}

// Targets lists the providers for a task, the primary first.
func (r *Router) Targets(ctx context.Context, task string) []Target {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.now().Before(r.next) {
		r.refresh(ctx)
	}
	if !r.known || len(r.cached.Providers) == 0 {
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
		r.log.ErrorContext(ctx, "ai: couldn't read the AI settings", "known", r.known)
		switch {
		case r.known:
			r.next = r.now().Add(settingsTime)
		case len(r.fallback()) > 0:
			r.next = r.now().Add(settingsRetry)
		}
		return
	}
	r.known, r.next = true, r.now().Add(settingsTime)
	r.cached = Settings{Tasks: settings.Tasks}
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
}

func (r *Router) fallback() []Target {
	var targets []Target
	for _, p := range defaultOrder {
		if key := r.keys[p]; key != "" {
			targets = append(targets, Target{Provider: p, Model: DefaultModel(p), Key: key})
		}
	}
	return targets
}
