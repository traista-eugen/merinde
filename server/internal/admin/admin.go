// Package admin is the admin website: its pages, its sign-in and the AI settings behind it. It has its own host
// name, and shares nothing with the app's API but the accounts.
package admin

import (
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"log/slog"
	"math"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
	"rsc.io/qr"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/store"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/https"
	"github.com/traista-eugen/merinde/server/internal/panics"
)

//go:embed site
var files embed.FS

// Options are what the website works with.
type Options struct {
	// Host is its name, without a port.
	Host    string
	Admins  *auth.Admins
	Store   *store.Store
	Gateway *ai.Gateway
	// Keys are those in the server's settings, used while none is saved here.
	Keys map[ai.Provider]string
	// Changed is called after a change, and when one may have been saved, so it works at once.
	Changed func()
	// Server is how the server itself is doing.
	Server func() Server
	Log    *slog.Logger
}

// Server is what the page shows about the server itself. Nil parts aren't looked after by this program.
type Server struct {
	Certificates []https.Certificate `json:"certificates"`
	Backup       *Backup             `json:"backup"`
	Disk         *Disk               `json:"disk,omitempty"`
}

// Disk is the room that is left where the photos are.
type Disk struct {
	Free uint64 `json:"free"` // bytes
	// NoPhotos: it is so little that new photos are refused.
	NoPhotos bool `json:"no_photos"`
}

// Backup has when the last good one was made, or null for none.
type Backup struct {
	At *time.Time `json:"at"`
	// Aside has the files with data that went missing from the app when an update went back.
	Aside []string `json:"aside,omitempty"`
}

type site struct {
	Options
	now func() time.Time
}

// headers go out with every answer. Nothing may come from another address, and no other page may show this one.
var headers = map[string]string{
	"Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src data:; connect-src 'self'; " +
		"base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
	"Strict-Transport-Security":    "max-age=31536000",
	"X-Content-Type-Options":       "nosniff",
	"X-Frame-Options":              "DENY",
	"X-Robots-Tag":                 "noindex, nofollow",
	"Referrer-Policy":              "no-referrer",
	"Permissions-Policy":           "camera=(), microphone=(), geolocation=()",
	"Cross-Origin-Opener-Policy":   "same-origin",
	"Cross-Origin-Resource-Policy": "same-origin",
	"Cache-Control":                "no-store",
}

// Split sends requests for the website's host name to it, and all others to the rest.
func Split(o Options, others http.Handler) http.Handler {
	website := newSite(o).handler()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.EqualFold(hostName(r.Host), o.Host) {
			website.ServeHTTP(w, r)
			return
		}
		others.ServeHTTP(w, r)
	})
}

func hostName(host string) string {
	if name, _, err := net.SplitHostPort(host); err == nil {
		return name
	}
	return host
}

func newSite(o Options) *site { return &site{o, time.Now} }

func (s *site) handler() http.Handler {
	mux := http.NewServeMux()
	entries, err := fs.ReadDir(files, "site")
	if err != nil {
		panic(err) // it is in the program
	}
	for _, e := range entries {
		address := "/" + e.Name()
		if e.Name() == "index.html" {
			address = "/{$}"
		}
		mux.HandleFunc("GET "+address, page(e.Name()))
	}
	mux.HandleFunc("POST /api/sign-in", s.answer(s.signIn))
	mux.HandleFunc("POST /api/code", s.answer(s.confirm))
	mux.HandleFunc("POST /api/sign-out", s.answer(s.signOut))
	mux.HandleFunc("POST /api/touch", s.answer(s.touch))
	mux.HandleFunc("POST /api/settings", s.answer(s.settings))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for name, value := range headers {
			w.Header().Set(name, value)
		}
		start := time.Now()
		seen := &status{ResponseWriter: w}
		mux.ServeHTTP(seen, r)
		if r.Method != http.MethodGet { // never a body, a header or who asked
			s.Log.InfoContext(r.Context(), "admin request", "route", r.Pattern, "status", seen.code, "ms", time.Since(start).Milliseconds())
		}
	})
}

type status struct {
	http.ResponseWriter
	code int
}

func (s *status) WriteHeader(code int)        { s.code = code; s.ResponseWriter.WriteHeader(code) }
func (s *status) Unwrap() http.ResponseWriter { return s.ResponseWriter }

var types = map[string]string{
	".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8",
}

func page(name string) http.HandlerFunc {
	body, err := files.ReadFile("site/" + name)
	kind := types[path.Ext(name)]
	if err != nil || kind == "" {
		panic("admin: a file of the website that can't be served: " + name)
	}
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", kind)
		w.Write(body)
	}
}

// refusal is an answer other than 200. Code is for the page, which has the words.
type refusal struct {
	Status int    `json:"-"`
	Code   string `json:"error"`
	// Reason is why a key's test failed, and Message the database's word for a change that can't be.
	Reason  string        `json:"reason,omitempty"`
	Message string        `json:"message,omitempty"`
	Wait    time.Duration `json:"-"`
}

func (r *refusal) Error() string   { return "admin: " + r.Code }
func (r *refusal) LogText() string { return "admin: " + r.Code }

func refuse(status int, code string) *refusal { return &refusal{Status: status, Code: code} }

type call struct {
	w    http.ResponseWriter
	r    *http.Request
	body []byte
}

const maxBody = 10_000

// answer guards what the page calls: only from the page itself, and with a small body.
//
// The cookie is SameSite=Strict, so another site's page can't use it. A page under a neighbouring name (another
// part of the same domain) could, which is why the exact origin is checked too. Browsers send it with every POST.
func (s *site) answer(do func(call) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if p := recover(); p != nil {
				if p == http.ErrAbortHandler {
					panic(p)
				}
				s.Log.ErrorContext(r.Context(), "panic", "at", panics.Place()) // not its value: it could hold a key
				write(w, http.StatusInternalServerError, refuse(0, "internal"))
			}
		}()
		var answer any
		body, err := read(w, r)
		if err == nil {
			answer, err = do(call{w, r, body})
		}
		if err == nil {
			write(w, http.StatusOK, answer)
			return
		}
		no := refusalFor(err)
		if no.Status >= 500 && r.Context().Err() == nil {
			s.Log.ErrorContext(r.Context(), "admin request failed", "route", r.Pattern, "code", no.Code, "error", db.SafeError(err))
		}
		if no.Wait > 0 {
			w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(no.Wait.Seconds()))))
		}
		write(w, no.Status, no)
	}
}

func read(w http.ResponseWriter, r *http.Request) ([]byte, error) {
	from, err := url.Parse(r.Header.Get("Origin"))
	secure := err == nil && (from.Scheme == "https" || isLocal(from.Hostname()))
	if !secure || !strings.EqualFold(from.Host, r.Host) || r.Header.Get("Sec-Fetch-Site") == "cross-site" {
		return nil, refuse(http.StatusForbidden, "wrong_origin")
	}
	// A page elsewhere can't send this without asking first, and nobody here says yes.
	if kind, _, _ := strings.Cut(r.Header.Get("Content-Type"), ";"); kind != "application/json" {
		return nil, refuse(http.StatusUnsupportedMediaType, "bad_request")
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
	if _, ok := errors.AsType[*http.MaxBytesError](err); ok {
		return nil, refuse(http.StatusRequestEntityTooLarge, "too_large")
	}
	return body, err
}

// isLocal: a browser treats these like HTTPS, because nothing leaves the computer.
func isLocal(host string) bool { return host == "localhost" || strings.HasSuffix(host, ".localhost") }

func (c call) read(into any) error {
	if len(c.body) == 0 || c.body[0] != '{' || json.Unmarshal(c.body, into) != nil {
		return refuse(http.StatusBadRequest, "bad_request") // never the text: it can hold a key
	}
	return nil
}

func write(w http.ResponseWriter, code int, value any) {
	body, err := json.Marshal(value)
	if err != nil {
		panic(err) // our own types always encode
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	w.Write(body)
}

func refusalFor(err error) *refusal {
	if r, ok := errors.AsType[*refusal](err); ok {
		return r
	}
	if t, ok := errors.AsType[auth.TooManyAttempts](err); ok {
		return &refusal{Status: http.StatusTooManyRequests, Code: "too_many_attempts", Wait: t.Wait}
	}
	for _, known := range []struct {
		err    error
		status int
		code   string
	}{
		{auth.ErrNotSignedIn, http.StatusUnauthorized, "unauthorized"},
		{auth.ErrCredentials, http.StatusForbidden, "wrong_credentials"},
		{auth.ErrEmailNotConfirmed, http.StatusForbidden, "email_not_confirmed"},
		{auth.ErrNotAdmin, http.StatusForbidden, "not_admin"},
		{auth.ErrNoCode, http.StatusForbidden, "code_missing"},
		{auth.ErrWrongCode, http.StatusForbidden, "wrong_code"},
		{auth.ErrSetupClosed, http.StatusForbidden, "setup_closed"},
		{auth.ErrBusy, http.StatusServiceUnavailable, "internal"},
	} {
		if errors.Is(err, known.err) {
			return refuse(known.status, known.code)
		}
	}
	return refuse(http.StatusInternalServerError, "internal")
}

// --- Sign-in ---

// cookieName: with __Host- a browser takes it only over HTTPS, for the whole host and for no other one. It also
// takes it from http://admin.localhost.
const cookieName = "__Host-merinde-admin"

func setCookie(w http.ResponseWriter, token string) {
	c := &http.Cookie{Name: cookieName, Value: token, Path: "/", HttpOnly: true, Secure: true, SameSite: http.SameSiteStrictMode}
	if token == "" {
		c.MaxAge = -1
	}
	http.SetCookie(w, c) // until the browser closes; the session behind it ends sooner
}

func (c call) token() string {
	cookie, err := c.r.Cookie(cookieName)
	if err != nil {
		return ""
	}
	return cookie.Value
}

type setup struct {
	QR     string `json:"qr"` // a PNG as a data: address
	Secret string `json:"secret"`
}

func (s *site) signIn(c call) (any, error) {
	var body struct{ Email, Password, Code string }
	if err := c.read(&body); err != nil {
		return nil, err
	}
	// Reached directly, as the API is: a header such as X-Forwarded-For would only be what someone made up.
	from, _ := netip.ParseAddrPort(c.r.RemoteAddr)
	token, first, err := s.Admins.SignIn(c.r.Context(), body.Email, body.Password, body.Code, from.Addr())
	if err != nil {
		return nil, err
	}
	setCookie(c.w, token)
	if first == nil {
		return map[string]any{"setup": nil}, nil
	}
	code, err := qr.Encode(auth.SetupAddress(first.Email, first.Secret), qr.M)
	if err != nil {
		return nil, errors.New("couldn't draw the QR code")
	}
	code.Scale = 6
	return map[string]any{"setup": setup{"data:image/png;base64," + base64.StdEncoding.EncodeToString(code.PNG()), first.Secret}}, nil
}

func (s *site) confirm(c call) (any, error) {
	var body struct{ Code string }
	if err := c.read(&body); err != nil {
		return nil, err
	}
	token, err := s.Admins.Confirm(c.r.Context(), c.token(), body.Code)
	if err != nil {
		return nil, err
	}
	setCookie(c.w, token)
	return struct{}{}, nil
}

func (s *site) signOut(c call) (any, error) {
	setCookie(c.w, "")
	return struct{}{}, s.Admins.SignOut(c.r.Context(), c.token())
}

// touch keeps the session alive while someone uses the page without changing anything.
func (s *site) touch(c call) (any, error) {
	_, err := s.admin(c)
	return struct{}{}, err
}

// admin is who asks, signed in with both steps. The database functions check again that they are one.
func (s *site) admin(c call) (pgtype.UUID, error) { return s.Admins.Session(c.r.Context(), c.token()) }
