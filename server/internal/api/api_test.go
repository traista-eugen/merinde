package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/live"
	"github.com/traista-eugen/merinde/server/internal/photos"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}
func (l *lockedBuffer) String() string { l.mu.Lock(); defer l.mu.Unlock(); return l.b.String() }

type server struct {
	*httptest.Server
	t    *testing.T
	d    *testdb.Database
	auth *auth.Service
	log  *lockedBuffer
	hub  *live.Hub
	// photos is the store the server uses.
	photos *photos.Store
}

func newServer(t *testing.T) *server { return newServerWith(t, nil) }

// newServerWith lets a test change the server before it starts.
func newServerWith(t *testing.T, change func(*api, *http.Server)) *server {
	d := testdb.New(t)
	// Nothing answers there: these tests don't get as far as a key.
	a := auth.New(d.Backend(), auth.Options{AppleAudience: "app.merinde.ios", AppleKeysURL: "http://127.0.0.1:1/keys", PasswordMemoryKiB: 64})
	log := &lockedBuffer{}
	logger := slog.New(slog.NewJSONHandler(log, &slog.HandlerOptions{Level: slog.LevelDebug}))
	hub := live.New(logger)
	inside := &api{db: d.DB, auth: a, live: hub, gateway: aitest.New().Gateway(aitest.Spark), jobs: newJobs(logger), photos: photos.New(t.TempDir()), log: logger, times: defaultLiveTimes, photoTime: photoTime, scans: make(chan struct{}, scansArriving)}
	s := httptest.NewUnstartedServer(nil)
	if change != nil {
		change(inside, s.Config)
	}
	s.Config.Handler = handlerFor(inside)
	s.Start()
	t.Cleanup(s.Close)
	return &server{s, t, d, a, log, hub, inside.photos}
}

// do returns the status, the answer and its headers.
func (s *server) do(method, path, token, body string) (int, map[string]any, http.Header) {
	s.t.Helper()
	r, err := http.NewRequest(method, s.URL+path, strings.NewReader(body))
	if err != nil {
		s.t.Fatal(err)
	}
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	res, err := s.Client().Do(r)
	if err != nil {
		s.t.Fatal(err)
	}
	defer res.Body.Close()
	raw, err := io.ReadAll(res.Body)
	if err != nil {
		s.t.Fatal(err)
	}
	var answer map[string]any
	if res.Header.Get("Content-Type") == "image/jpeg" {
		return res.StatusCode, nil, res.Header
	}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &answer); err != nil || res.Header.Get("Content-Type") != "application/json" {
			s.t.Errorf("%s %s: not JSON: %q", method, path, raw)
		}
	}
	return res.StatusCode, answer, res.Header
}

func (s *server) refused(method, path, token, body string, status int, code string) http.Header {
	s.t.Helper()
	got, answer, header := s.do(method, path, token, body)
	problem, _ := answer["error"].(map[string]any)
	if got != status || problem["code"] != code || problem["message"] == "" || len(answer) != 1 || len(problem) != 2 {
		s.t.Errorf("%s %s: got %d %v, want %d %s", method, path, got, answer, status, code)
	}
	return header
}

func (s *server) add(email, password string) {
	s.t.Helper()
	if err := s.auth.AddUser(s.t.Context(), email, password); err != nil {
		s.t.Fatal(err)
	}
}

const ana = `{"email": "ana@example.test", "password": "s3cret of Ana"}`

func TestFromSignInToSignOut(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	s.add("ana@example.test", "s3cret of Ana")

	status, answer, header := s.do("POST", "/v1/auth/sign-in", "", ana)
	token, _ := answer["token"].(string)
	user, _ := answer["user"].(map[string]any)
	if status != 200 || token == "" || len(answer) != 2 || user["email"] != "ana@example.test" {
		t.Fatalf("sign in: %d %v", status, answer)
	}
	if header.Get("Cache-Control") != "no-store" {
		t.Error("the answer with the token may be cached")
	}
	status, me, _ := s.do("GET", "/v1/me", token, "")
	if status != 200 || me["id"] != user["id"] || me["email"] != user["email"] || len(me) != 2 {
		t.Errorf("me: %d %v", status, me)
	}
	if status, answer, _ := s.do("POST", "/v1/auth/sign-out", token, ""); status != 204 || answer != nil {
		t.Errorf("sign out: %d %v", status, answer)
	}
	s.refused("GET", "/v1/me", token, "", 401, "not_signed_in")
	if status, _, _ := s.do("POST", "/v1/auth/sign-out", token, ""); status != 204 {
		t.Errorf("sign out again: %d", status)
	}
}

func TestAccountWithoutAnEmail(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	s.add("ana@example.test", "s3cret of Ana")
	_, answer, _ := s.do("POST", "/v1/auth/sign-in", "", ana)
	if _, err := s.d.Owner.Exec(t.Context(), `update auth.users set email = null`); err != nil {
		t.Fatal(err)
	}
	status, me, _ := s.do("GET", "/v1/me", answer["token"].(string), "")
	if email, there := me["email"]; status != 200 || !there || email != nil {
		t.Errorf("%d %v, want email null", status, me)
	}
}

func TestRefusals(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	s.add("ana@example.test", "s3cret of Ana")
	s.add("new@example.test", "s3cret of New")
	if _, err := s.d.Owner.Exec(t.Context(), `update auth.users set email_confirmed_at = null where email = 'new@example.test'`); err != nil {
		t.Fatal(err)
	}

	signIn := "/v1/auth/sign-in"
	s.refused("POST", signIn, "", `{"email": "ana@example.test", "password": "wrong"}`, 401, "wrong_credentials")
	s.refused("POST", signIn, "", `{"email": "nobody@example.test", "password": "wrong"}`, 401, "wrong_credentials")
	s.refused("POST", signIn, "", `{"email": "new@example.test", "password": "s3cret of New"}`, 403, "email_not_confirmed")
	for _, body := range []string{"", "{", "[]", `"x"`, "null", "{}", `{"email": "ana@example.test"}`, `{"email": 1, "password": "x"}`, ana + ana} {
		s.refused("POST", signIn, "", body, 400, "invalid_request")
	}
	s.refused("POST", signIn, "", `{"email": "`+strings.Repeat("a", 20_000)+`"}`, 413, "too_large")
	s.refused("POST", "/v1/auth/sign-up", "", ana, 403, "sign_up_closed")
	s.refused("POST", "/v1/auth/apple", "", `{"identity_token": "x"}`, 400, "invalid_request")
	s.refused("POST", "/v1/auth/apple", "", `{"identity_token": "x.y.z", "nonce": "n"}`, 401, "apple_refused")
	header := s.refused("POST", "/v1/auth/apple", "", `{"identity_token": "eyJhbGciOiJSUzI1NiIsImtpZCI6ImsifQ.e30.eA", "nonce": "n"}`, 503, "unavailable")
	if header.Get("Retry-After") == "" {
		t.Error("no Retry-After")
	}

	for _, token := range []string{"", "x", "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"} {
		if s.refused("GET", "/v1/me", token, "", 401, "not_signed_in").Get("WWW-Authenticate") != "Bearer" {
			t.Error("no WWW-Authenticate")
		}
	}
	s.refused("POST", "/v1/auth/sign-out", "", "", 401, "not_signed_in")

	s.refused("GET", "/", "", "", 404, "not_found")
	s.refused("GET", "/v1/nothing", "", "", 404, "not_found")
	if allow := s.refused("GET", signIn, "", "", 405, "method_not_allowed").Get("Allow"); allow != "POST" {
		t.Errorf("Allow: %q", allow)
	}
}

func TestTooManyAttempts(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	wrong := `{"email": "ana@example.test", "password": "wrong"}`
	for range 10 {
		s.refused("POST", "/v1/auth/sign-in", "", wrong, 401, "wrong_credentials")
	}
	header := s.refused("POST", "/v1/auth/sign-in", "", wrong, 429, "too_many_attempts")
	if wait := header.Get("Retry-After"); wait != "360" {
		t.Errorf("Retry-After: %q", wait)
	}
	// What the client says about its address counts for nothing.
	r, _ := http.NewRequest("POST", s.URL+"/v1/auth/sign-in", strings.NewReader(wrong))
	r.Header.Set("X-Forwarded-For", "192.0.2.99")
	res, err := s.Client().Do(r)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.StatusCode != 429 {
		t.Errorf("with X-Forwarded-For: %d", res.StatusCode)
	}
}

func TestHealth(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	if status, answer, _ := s.do("GET", "/v1/health", "", ""); status != 200 || answer["status"] != "ok" {
		t.Errorf("%d %v", status, answer)
	}
	// Without the database: every answer that needs it says so, and nothing about why.
	s.d.DB.Close()
	s.refused("GET", "/v1/health", "", "", 503, "unavailable")
	s.refused("POST", "/v1/auth/sign-in", "", ana, 500, "internal")
}

func TestPanicAnswersAndTheNextRequestWorks(t *testing.T) {
	t.Parallel()
	log := &lockedBuffer{}
	s := &api{log: slog.New(slog.NewJSONHandler(log, nil))}
	h := s.answer(func(http.ResponseWriter, *http.Request) error { panic("s3cret") }, requestTime)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/", nil))
	if w.Code != 500 || !strings.Contains(w.Body.String(), `"internal"`) {
		t.Errorf("%d %s", w.Code, w.Body)
	}
	if got := log.String(); strings.Contains(got, "s3cret") || !strings.Contains(got, "TestPanicAnswers") {
		t.Errorf("log: %s", got)
	}
}

func TestErrorsFromInsideStayInside(t *testing.T) {
	for _, err := range []error{errors.New("s3cret"), auth.ErrBadEmail} {
		if p := problemFor(err); p != internal || strings.Contains(p.Message, "s3cret") {
			t.Errorf("%v: %v", err, p)
		}
	}
}

func TestLogKeepsSecretsOut(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	s.add("ana@example.test", "s3cret of Ana")
	_, answer, header := s.do("POST", "/v1/auth/sign-in", "", ana)
	token := answer["token"].(string)
	s.do("GET", "/v1/me?email=ana@example.test", token, "")
	s.do("POST", "/v1/auth/sign-in", "", `{"email": "ana@example.test", "password": "s3cret wrong"}`)
	s.do("POST", "/v1/auth/sign-in", "", `{"email": "ana@example.test", "password": s3cret}`)
	s.do("GET", "/v1/ana@example.test/s3cret", "", "")
	s.do("POST", "/v1/auth/apple", "", `{"identity_token": "eyJhbGciOiJSUzI1NiIsImtpZCI6ImsifQ.e30.eA", "nonce": "s3cret"}`)
	s.do("POST", "/v1/auth/sign-out", token, "")
	s.Close() // so every line is written

	log := s.log.String()
	for _, secret := range []string{"ana", "example.test", "s3cret", token, "eyJ"} {
		if strings.Contains(log, secret) {
			t.Errorf("the log contains %q:\n%s", secret, log)
		}
	}
	if !strings.Contains(log, `"route":"POST /v1/auth/sign-in","status":200`) || !strings.Contains(log, header.Get("X-Request-Id")) {
		t.Errorf("the log misses the request:\n%s", log)
	}
}
