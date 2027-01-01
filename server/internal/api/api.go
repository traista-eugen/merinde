// Package api answers HTTP requests under /v1.
package api

import (
	"context"
	"crypto/rand"
	"errors"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/live"
	"github.com/traista-eugen/merinde/server/internal/panics"
	"github.com/traista-eugen/merinde/server/internal/photos"
)

// requestTime is how long a normal request may take, waiting for the database included.
const requestTime = 20 * time.Second

type api struct {
	db      *db.DB
	auth    *auth.Service
	live    *live.Hub
	gateway *ai.Gateway
	jobs    *jobs
	photos  *photos.Store // nil: photos are off
	log     *slog.Logger
	// These are shorter in tests.
	times     liveTimes
	photoTime time.Duration
	scanTime  time.Duration
	scans     arrivals
}

// API answers the requests.
type API struct {
	http.Handler
	inside *api
}

// New makes the whole API. Without a store for them (nil), it has no photos.
func New(d *db.DB, a *auth.Service, l *live.Hub, g *ai.Gateway, p *photos.Store, log *slog.Logger) *API {
	inside := &api{db: d, auth: a, live: l, gateway: g, jobs: newJobs(log), photos: p, log: log, times: defaultLiveTimes, photoTime: photoTime, scanTime: scanTime}
	return &API{handlerFor(inside), inside}
}

// Finish waits for AI requests that are running, also those no phone waits for any more, and takes no new ones.
// Call it together with the server's Shutdown.
func (a *API) Finish(ctx context.Context) error { return a.inside.jobs.finish(ctx) }

// Clean deletes the answers of AI requests a day after they were asked, and photos nothing shows, now and every hour.
// It returns when ctx ends.
func (a *API) Clean(ctx context.Context) {
	for {
		if err := a.inside.cleanAIRequests(ctx); err != nil && ctx.Err() == nil {
			a.inside.log.WarnContext(ctx, "couldn't delete old AI answers", "error", db.SafeError(err))
		}
		if err := a.inside.cleanPhotos(ctx); err != nil && ctx.Err() == nil {
			a.inside.log.WarnContext(ctx, "couldn't delete unused photos", "error", db.SafeError(err))
		}
		select {
		case <-time.After(time.Hour):
		case <-ctx.Done():
			return
		}
	}
}

func handlerFor(s *api) http.Handler {
	mux := http.NewServeMux()
	open := func(pattern string, h handler) { mux.Handle(pattern, s.answer(h, requestTime)) }
	signedIn := func(pattern string, h userHandler) { mux.Handle(pattern, s.answer(s.needsUser(h), requestTime)) }

	open("GET /v1/health", s.health)
	open("POST /v1/auth/sign-in", s.signIn)
	open("POST /v1/auth/apple", s.signInWithApple)
	open("POST /v1/auth/sign-up", s.signUp)
	open("POST /v1/auth/sign-out", s.signOut)
	signedIn("GET /v1/me", s.me)
	signedIn("GET /v1/me/calorie-goal", s.goal)
	signedIn("PUT /v1/me/calorie-goal", s.setGoal)
	signedIn("DELETE /v1/me/calorie-goal", s.deleteGoal)

	signedIn("GET /v1/household", s.household)
	signedIn("POST /v1/household", s.createHousehold)
	signedIn("PATCH /v1/household", s.editHousehold)
	signedIn("POST /v1/household/join", s.joinHousehold)
	signedIn("PATCH /v1/household/me", s.editMember)
	signedIn("PATCH /v1/household/members/{id}", s.setPortion)
	signedIn("GET /v1/household/invites", s.invites)
	signedIn("POST /v1/household/invites", s.createInvite)
	signedIn("DELETE /v1/household/invites/{id}", s.revokeInvite)

	signedIn("GET /v1/pantry", s.pantry)
	signedIn("PATCH /v1/pantry/{id}", s.editPantryItem)
	signedIn("DELETE /v1/pantry/{id}", s.deletePantryItem)
	signedIn("GET /v1/pantry/{id}/events", s.pantryEvents)
	signedIn("PUT /v1/pantry/batches/{id}", s.changePantry)
	signedIn("DELETE /v1/pantry/batches/{id}", s.undoPantryChanges)

	signedIn("GET /v1/recipes", s.recipes)
	signedIn("PATCH /v1/recipes/{id}", s.editRecipeCover)
	signedIn("DELETE /v1/recipes/{id}", s.deleteRecipe)
	signedIn("PATCH /v1/variants/{id}", s.editVariant)
	signedIn("DELETE /v1/variants/{id}", s.deleteVariant)
	signedIn("GET /v1/variants/{id}/versions", s.versions)
	signedIn("POST /v1/variants/{id}/versions", s.restoreVersion)
	signedIn("POST /v1/variants/{id}/photos", s.addStepPhoto)
	signedIn("POST /v1/variants/{id}/photos/move", s.moveStepPhoto)
	signedIn("POST /v1/variants/{id}/photos/remove", s.takeOffPhoto)

	signedIn("GET /v1/plan", s.plan)
	signedIn("POST /v1/plan", s.planMeals)
	signedIn("PATCH /v1/plan/{id}", s.editMeal)
	signedIn("PUT /v1/plan/{id}/part", s.setPart)
	signedIn("POST /v1/plan/remove", s.removeMeals)

	mux.Handle("POST /v1/photos", s.answer(s.needsUser(s.addPhoto), s.photoTime+uploadRest))
	signedIn("GET /v1/photos/{id}", s.photo)
	signedIn("PATCH /v1/photos/{id}", s.editPhoto)
	signedIn("DELETE /v1/photos/{id}", s.deletePhoto)

	signedIn("GET /v1/list", s.list)
	signedIn("POST /v1/list", s.addToList)
	signedIn("POST /v1/list/undo", s.undoAdditions)
	signedIn("POST /v1/list/ticks", s.tick)
	signedIn("POST /v1/list/clear", s.clearList)
	signedIn("PATCH /v1/list/{id}", s.setAmount)
	signedIn("PUT /v1/list/{id}", s.restoreListItem)
	signedIn("DELETE /v1/list/{id}", s.deleteListItem)

	signedIn("GET /v1/receipts", s.receipts)
	signedIn("GET /v1/receipts/{id}", s.receipt)
	signedIn("PUT /v1/receipts/{id}", s.saveReceipt)
	signedIn("DELETE /v1/receipts/{id}", s.deleteReceipt)
	signedIn("GET /v1/products", s.products)
	signedIn("GET /v1/products/{id}/prices", s.productPrices)
	signedIn("GET /v1/spending", s.spending)
	signedIn("GET /v1/waste", s.waste)
	signedIn("GET /v1/price-changes", s.priceChanges)
	signedIn("GET /v1/list/shops", s.listShops)

	// These wait for a provider, so they have their own limits (ai.go).
	slow := func(pattern string, h userHandler) { mux.Handle(pattern, s.answer(s.needsUser(h), aiWait)) }
	slow("POST /v1/ai/recipes", s.makeRecipe)
	slow("POST /v1/ai/edits", s.editRecipe)
	slow("POST /v1/ai/variants", s.makeVariant)
	slow("POST /v1/ai/step-times", s.addStepTimes)
	slow("POST /v1/ai/nutrition", s.estimateNutrition)
	slow("POST /v1/ai/plan", s.planWithAI)
	slow("POST /v1/ai/list", s.readList)
	mux.Handle("POST /v1/ai/receipts", s.answer(s.needsUser(s.scanReceipt), scanTime+aiWait))
	signedIn("DELETE /v1/ai/requests/{id}", s.stopAI)

	// No time limit: it stays open.
	mux.Handle("GET /v1/live", s.answer(s.needsUser(s.follow), 0))

	return s.logged(jsonNotFound(mux))
}

// A handler writes its answer, or returns an error before writing anything.
type handler func(w http.ResponseWriter, r *http.Request) error

type userHandler func(w http.ResponseWriter, r *http.Request, session auth.Session) error

// answer gives a request its time limit (0 for none) and turns an error or a panic into a Problem.
func (s *api) answer(h handler, limit time.Duration) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		if limit > 0 {
			var cancel context.CancelFunc
			ctx, cancel = context.WithTimeout(ctx, limit)
			defer cancel()
		}
		defer func() {
			if p := recover(); p != nil {
				if p == http.ErrAbortHandler {
					panic(p)
				}
				// Its value isn't logged: it could hold anything. The place is enough to find it.
				s.log.ErrorContext(ctx, "panic", "id", requestID(ctx), "at", panics.Place())
				internal.write(w)
			}
		}()
		err := h(w, r.WithContext(ctx))
		if err == nil {
			return
		}
		p := problemFor(err)
		if p.Status >= 500 && r.Context().Err() == nil { // not when the client left
			s.log.ErrorContext(ctx, "request failed", "id", requestID(ctx), "error", db.SafeError(err))
		}
		p.write(w)
	})
}

func (s *api) needsUser(h userHandler) handler {
	return func(w http.ResponseWriter, r *http.Request) error {
		token, ok := bearer(r)
		if !ok {
			return auth.ErrNotSignedIn
		}
		session, err := s.auth.Session(r.Context(), token, address(r))
		if err != nil {
			return err
		}
		return h(w, r, session)
	}
}

func bearer(r *http.Request) (string, bool) {
	scheme, token, ok := strings.Cut(r.Header.Get("Authorization"), " ")
	return token, ok && strings.EqualFold(scheme, "Bearer") && token != ""
}

// address is who is asking. The program is reached directly, without a proxy in front, so a header such as
// X-Forwarded-For would only be what the client made up.
func address(r *http.Request) netip.Addr {
	from, _ := netip.ParseAddrPort(r.RemoteAddr)
	return from.Addr()
}

// jsonNotFound replaces the plain text answers of the mux for an unknown address or method.
func jsonNotFound(mux *http.ServeMux) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h, pattern := mux.Handler(r)
		if pattern != "" {
			mux.ServeHTTP(w, r)
			return
		}
		plain := &discard{header: http.Header{}}
		h.ServeHTTP(plain, r)
		if plain.status == http.StatusMethodNotAllowed {
			w.Header().Set("Allow", plain.header.Get("Allow"))
			methodNotAllowed.write(w)
			return
		}
		notFound.write(w)
	})
}

type discard struct {
	header http.Header
	status int
}

func (d *discard) Header() http.Header         { return d.header }
func (d *discard) Write(b []byte) (int, error) { return len(b), nil }
func (d *discard) WriteHeader(status int)      { d.status = status }

type requestIDKey struct{}

func requestID(ctx context.Context) string {
	id, _ := ctx.Value(requestIDKey{}).(string)
	return id
}

// logged writes one line per request: never a body, a header, a full address (it could hold anything someone
// typed) or who asked. The id is in the answer too, to find the line for a problem someone reports.
func (s *api) logged(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		id := rand.Text()[:12]
		h := w.Header()
		h.Set("X-Request-Id", id)
		h.Set("Cache-Control", "no-store")
		h.Set("X-Content-Type-Options", "nosniff")
		counted := &counting{ResponseWriter: w}
		r = r.WithContext(context.WithValue(r.Context(), requestIDKey{}, id))
		next.ServeHTTP(counted, r)

		route := r.Pattern
		if route == "" {
			route = "none"
		}
		level := slog.LevelInfo
		if route == "GET /v1/health" && counted.status == http.StatusOK {
			level = slog.LevelDebug
		}
		s.log.LogAttrs(r.Context(), level, "request", slog.String("id", id), slog.String("route", route),
			slog.Int("status", counted.status), slog.Int64("bytes", counted.bytes),
			slog.Int64("ms", time.Since(start).Milliseconds()))
	})
}

type counting struct {
	http.ResponseWriter
	status int
	bytes  int64
}

func (c *counting) WriteHeader(status int) {
	if c.status == 0 {
		c.status = status
	}
	c.ResponseWriter.WriteHeader(status)
}

func (c *counting) Write(b []byte) (int, error) {
	if c.status == 0 {
		c.status = http.StatusOK
	}
	n, err := c.ResponseWriter.Write(b)
	c.bytes += int64(n)
	return n, err
}

// Unwrap lets http.ResponseController reach the connection: flushing and longer deadlines for live updates.
func (c *counting) Unwrap() http.ResponseWriter { return c.ResponseWriter }

func (s *api) health(w http.ResponseWriter, r *http.Request) error {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	if err := s.db.Check(ctx); err != nil {
		return errors.Join(unavailable, err)
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	return nil
}
