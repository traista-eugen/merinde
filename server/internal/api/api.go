// Package api answers HTTP requests under /v1.
package api

import (
	"context"
	"crypto/rand"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"time"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// requestTime is how long a normal request may take, waiting for the database included.
const requestTime = 20 * time.Second

type api struct {
	db   *db.DB
	auth *auth.Service
	log  *slog.Logger
}

// New returns the handler for the whole API.
func New(d *db.DB, a *auth.Service, log *slog.Logger) http.Handler {
	s := &api{db: d, auth: a, log: log}
	mux := http.NewServeMux()
	open := func(pattern string, h handler) { mux.Handle(pattern, s.answer(h)) }
	signedIn := func(pattern string, h userHandler) { mux.Handle(pattern, s.answer(s.needsUser(h))) }

	open("GET /v1/health", s.health)
	open("POST /v1/auth/sign-in", s.signIn)
	open("POST /v1/auth/apple", s.signInWithApple)
	open("POST /v1/auth/sign-up", s.signUp)
	open("POST /v1/auth/sign-out", s.signOut)
	signedIn("GET /v1/me", s.me)

	return s.logged(jsonNotFound(mux))
}

// A handler writes its answer, or returns an error before writing anything.
type handler func(w http.ResponseWriter, r *http.Request) error

type userHandler func(w http.ResponseWriter, r *http.Request, session auth.Session) error

// answer gives a request its time limit and turns an error or a panic into a Problem.
func (s *api) answer(h handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), requestTime)
		defer cancel()
		defer func() {
			if p := recover(); p != nil {
				if p == http.ErrAbortHandler {
					panic(p)
				}
				// Its value isn't logged: it could hold anything. The place is enough to find it.
				s.log.ErrorContext(ctx, "panic", "id", requestID(ctx), "at", panicPlace())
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
		session, err := s.auth.Session(r.Context(), token)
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
		s.log.ErrorContext(ctx, "the database doesn't answer", "id", requestID(ctx), "error", db.SafeError(err))
		return unavailable
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	return nil
}
