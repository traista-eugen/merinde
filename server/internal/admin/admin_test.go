package admin

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io/fs"
	"log/slog"
	"maps"
	"net/http"
	"net/http/httptest"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/ai/store"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/nutrition"
	"github.com/traista-eugen/merinde/server/internal/testdb"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

const (
	host     = "admin.example.test"
	origin   = "https://" + host
	email    = "eva@example.test"
	password = "a made-up password"
	newKey   = "test-new-key-0123456789-WXYZ"
	savedKey = "test-saved-key-0123456789-7Q4A"
)

type website struct {
	*testing.T
	d       *testdb.Database
	ai      *aitest.Fake
	log     *bytes.Buffer
	handler http.Handler
	changed int
	// cookie is the browser's, and origin where its page is from.
	cookie, origin string
}

func newWebsite(t *testing.T, keys map[ai.Provider]string) *website {
	t.Helper()
	w := &website{T: t, d: testdb.New(t), ai: aitest.New(), log: &bytes.Buffer{}, origin: origin}
	v, err := vault.New([]byte("0123456789abcdef0123456789abcdef"))
	if err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(w.log, nil))
	accounts := auth.New(w.d.Backend(), auth.Options{PasswordMemoryKiB: 64})
	for _, address := range []string{email, "ana@example.test"} {
		if err := accounts.AddUser(t.Context(), address, password); err != nil {
			t.Fatal(err)
		}
	}
	w.owner(func(tx pgx.Tx) error { return auth.AddAdmin(t.Context(), tx, email) })
	gateway := w.ai.Gateway()
	gateway.Log = log
	w.handler = Split(Options{
		Host: host, Admins: auth.NewAdmins(accounts, v, log), Store: store.New(w.d.DB, v, log),
		Gateway: gateway, Keys: keys, Changed: func() { w.changed++ }, Log: log,
		Server: func() Server { return Server{Backup: &Backup{At: new(time.Date(2026, 12, 27, 3, 15, 0, 0, time.UTC))}} },
	}, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { fmt.Fprint(w, "the API") }))
	return w
}

func (w *website) owner(fn func(pgx.Tx) error) {
	w.Helper()
	if err := pgx.BeginFunc(w.Context(), w.d.Owner, fn); err != nil {
		w.Fatal(err)
	}
}

func (w *website) exec(sql string, args ...any) {
	w.Helper()
	if _, err := w.d.Owner.Exec(w.Context(), sql, args...); err != nil {
		w.Fatal(err)
	}
}

// signedIn makes the session of an admin who did both steps.
func (w *website) signedIn() {
	w.Helper()
	raw := []byte("a made-up token of thirty-two by")
	hash := sha256.Sum256(raw)
	w.exec(`insert into auth.admin_sessions (user_id, token_hash, expires_at, second_factor_at)
		select id, $1, now() + interval '30 minutes', now() from auth.users where email = $2`, hash[:], email)
	w.cookie = cookieName + "=" + base64.RawURLEncoding.EncodeToString(raw)
}

func (w *website) request(method, path string, body []byte) *http.Request {
	r := httptest.NewRequest(method, "https://"+host+path, bytes.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	if w.origin != "" {
		r.Header.Set("Origin", w.origin)
	}
	if w.cookie != "" {
		r.Header.Set("Cookie", w.cookie)
	}
	return r
}

type object = map[string]any

// post sends a body, a string as it is, and takes the cookie of the answer.
func (w *website) post(path string, body any) (int, object) {
	w.Helper()
	raw, isText := body.(string)
	if !isText {
		encoded, err := json.Marshal(body)
		if err != nil {
			w.Fatal(err)
		}
		raw = string(encoded)
	}
	res := httptest.NewRecorder()
	w.handler.ServeHTTP(res, w.request("POST", path, []byte(raw)))
	if set := res.Header().Get("Set-Cookie"); set != "" {
		w.cookie, _, _ = strings.Cut(set, ";")
		for _, part := range []string{"Path=/", "HttpOnly", "Secure", "SameSite=Strict"} {
			if !strings.Contains(set, "; "+part) {
				w.Errorf("the cookie isn't %s: %s", part, set)
			}
		}
		if strings.Contains(set, "Domain") {
			w.Error("the cookie is for other hosts too")
		}
	}
	var answer object
	if err := json.Unmarshal(res.Body.Bytes(), &answer); err != nil {
		w.Fatalf("%s: %d %s", path, res.Code, res.Body)
	}
	return res.Code, answer
}

func (w *website) act(body any) (int, object) { w.Helper(); return w.post("/api/settings", body) }

func (w *website) want(what string, status int, answer object, wantStatus int, want object) {
	w.Helper()
	if status != wantStatus || !reflect.DeepEqual(answer, want) {
		w.Errorf("%s: %d %v, want %d %v", what, status, answer, wantStatus, want)
	}
}

func (w *website) works(body object) object {
	w.Helper()
	status, answer := w.act(body)
	state, _ := answer["state"].(object)
	if status != 200 || state == nil {
		w.Fatalf("%v: %d %v", body["action"], status, answer)
	}
	return state
}

func (w *website) one(sql string) string {
	w.Helper()
	var text *string
	if err := w.d.Owner.QueryRow(w.Context(), sql).Scan(&text); err != nil {
		w.Fatal(err)
	}
	if text == nil {
		return ""
	}
	return *text
}

func (w *website) order() string {
	return w.one(`select string_agg(provider, ' ' order by position) from public.ai_provider where position is not null`)
}

var good = aitest.Chat(`{"ok": true}`)

// withTwo has Anthropic first and OpenAI behind it, both with a key whose test is an hour old.
func (w *website) withTwo() {
	w.Helper()
	w.ai.Add(aitest.Message(`{"ok": true}`), good)
	w.works(object{"action": "save_key", "provider": "anthropic", "key": savedKey})
	w.works(object{"action": "save_key", "provider": "openai", "key": savedKey})
	w.exec(`update public.ai_provider set key_test = jsonb_set(key_test, '{at}', to_jsonb(now() - interval '1 hour')) where key_test is not null`)
	w.changed = 0
}

func (w *website) calls() int { return len(w.ai.Requests()) }

// --- The pages ---

func TestPagesAndHeaders(t *testing.T) {
	w := newWebsite(t, nil)
	for path, kind := range map[string]string{"/": "text/html", "/app.js": "text/javascript", "/styles.css": "text/css", "/nothing.js": "text/plain"} {
		res := httptest.NewRecorder()
		w.handler.ServeHTTP(res, w.request("GET", path, nil))
		if (res.Code == 200) == (path == "/nothing.js") || !strings.HasPrefix(res.Header().Get("Content-Type"), kind) {
			t.Errorf("%s: %d %s", path, res.Code, res.Header().Get("Content-Type"))
		}
		for name, value := range headers {
			if res.Header().Get(name) != value {
				t.Errorf("%s: %s is %q", path, name, res.Header().Get(name))
			}
		}
	}
	policy := headers["Content-Security-Policy"]
	if regexp.MustCompile(`unsafe|\*|https?:`).MatchString(policy) || !strings.HasPrefix(policy, "default-src 'none'") || !strings.Contains(policy, "frame-ancestors 'none'") {
		t.Errorf("policy: %s", policy)
	}
}

func TestOnlyUnderItsOwnName(t *testing.T) {
	w := newWebsite(t, nil)
	get := func(host, path string) string {
		r := w.request("GET", path, nil)
		r.Host = host
		res := httptest.NewRecorder()
		w.handler.ServeHTTP(res, r)
		return res.Body.String()
	}
	for _, name := range []string{host, "ADMIN.example.test", host + ":8443"} {
		if !strings.Contains(get(name, "/"), "<!doctype html>") {
			t.Errorf("%s doesn't show the website", name)
		}
	}
	for _, name := range []string{"api.example.test", "example.test", host + ".evil.test", ""} {
		if get(name, "/") != "the API" {
			t.Errorf("%q shows the website", name)
		}
	}
	if body := get(host, "/v1/health"); strings.Contains(body, "the API") {
		t.Error("the website's name also has the API")
	}
}

// Nothing from other addresses, no inline code, no HTML made from text.
func TestSiteFiles(t *testing.T) {
	entries, err := fs.ReadDir(files, "site")
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		text, _ := files.ReadFile("site/" + e.Name())
		if found := regexp.MustCompile(`https?://|innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|localStorage|sessionStorage`).Find(text); found != nil {
			t.Errorf("%s has %s", e.Name(), found)
		}
	}
	page, _ := files.ReadFile("site/index.html")
	if found := regexp.MustCompile(`<script[^>]*>`).FindAll(page, -1); len(found) != 1 || !bytes.Contains(found[0], []byte(" src=")) {
		t.Errorf("scripts: %s", found)
	}
	if found := regexp.MustCompile(`<style|\sstyle=|\son\w+=`).Find(page); found != nil {
		t.Errorf("inline: %s", found)
	}
	if !bytes.Contains(page, []byte(`name="robots" content="noindex`)) {
		t.Error("search engines may list it")
	}
}

func TestThePageHasTheGatewaysTasks(t *testing.T) {
	text, _ := files.ReadFile("site/format.js")
	block := regexp.MustCompile(`(?s)TASKS = \{(.*?)\};`).FindSubmatch(text)
	var tasks []string
	for _, m := range regexp.MustCompile(`(?m)^\s*"?([\w-]+)"?:`).FindAllSubmatch(block[1], -1) {
		tasks = append(tasks, string(m[1]))
	}
	slices.Sort(tasks)
	if want := slices.Sorted(maps.Keys(ai.TaskGroups)); !slices.Equal(tasks, want) {
		t.Errorf("the page has %v, the gateway %v", tasks, want)
	}
}

// --- Who gets in ---

// appCode is what an authenticator app shows, written again here from RFC 6238.
func appCode(t *testing.T, secret string, steps int64) string {
	key, err := base32.StdEncoding.DecodeString(secret)
	if err != nil {
		t.Fatal(err)
	}
	mac := hmac.New(sha1.New, key)
	binary.Write(mac, binary.BigEndian, uint64(time.Now().Unix()/30+steps))
	sum := mac.Sum(nil)
	return fmt.Sprintf("%06d", (binary.BigEndian.Uint32(sum[sum[19]&15:])&0x7fffffff)%1e6)
}

func TestSignInFromTheFirstTime(t *testing.T) {
	w := newWebsite(t, nil)
	body := object{"email": email, "password": password, "code": ""}
	status, answer := w.post("/api/sign-in", body)
	setup, _ := answer["setup"].(object)
	if status != 200 || setup == nil {
		t.Fatal(status, answer)
	}
	picture, _ := strings.CutPrefix(setup["qr"].(string), "data:image/png;base64,")
	if raw, err := base64.StdEncoding.DecodeString(picture); err != nil || !bytes.HasPrefix(raw, []byte("\x89PNG")) {
		t.Errorf("the QR code: %.40s", setup["qr"])
	}
	secret := setup["secret"].(string)
	status, answer = w.act(object{"action": "state"})
	w.want("before the code", status, answer, 401, object{"error": "unauthorized"})
	status, answer = w.post("/api/code", object{"code": "12"})
	w.want("a wrong code", status, answer, 403, object{"error": "wrong_code"})
	before := w.cookie
	if status, answer = w.post("/api/code", object{"code": appCode(t, secret, 0)}); status != 200 {
		t.Fatal(status, answer)
	}
	if w.cookie == before {
		t.Error("the token from before the code goes on")
	}
	w.works(object{"action": "state"})

	if status, _ = w.post("/api/touch", object{}); status != 200 {
		t.Errorf("touch: %d", status)
	}
	signedIn := w.cookie
	if status, _ = w.post("/api/sign-out", object{}); status != 200 || w.cookie != cookieName+"=" {
		t.Errorf("sign out: %d, cookie %s", status, w.cookie)
	}
	w.cookie = signedIn
	status, answer = w.act(object{"action": "state"})
	w.want("after signing out", status, answer, 401, object{"error": "unauthorized"})

	w.cookie = ""
	status, answer = w.post("/api/sign-in", body)
	w.want("without a code", status, answer, 403, object{"error": "code_missing"})
	body["code"] = appCode(t, secret, 0)
	status, answer = w.post("/api/sign-in", body)
	w.want("the same code again", status, answer, 403, object{"error": "wrong_code"})
	if w.cookie != "" {
		t.Error("a refused sign-in gave a cookie")
	}
	body["code"] = appCode(t, secret, 1)
	status, answer = w.post("/api/sign-in", body)
	w.want("the next code", status, answer, 200, object{"setup": nil})
	w.works(object{"action": "state"})
	for _, hidden := range []string{secret, password, email, strings.TrimPrefix(w.cookie, cookieName+"=")} {
		if strings.Contains(w.log.String(), hidden) {
			t.Errorf("the log has %s", hidden)
		}
	}
}

func TestSignInRefused(t *testing.T) {
	w := newWebsite(t, nil)
	for _, c := range []struct{ email, password, code string }{
		{email, "wrong", "wrong_credentials"},
		{"nobody@example.test", password, "wrong_credentials"},
		{"ana@example.test", password, "not_admin"},
	} {
		status, answer := w.post("/api/sign-in", object{"email": c.email, "password": c.password, "code": ""})
		w.want(c.email, status, answer, 403, object{"error": c.code})
	}
	w.exec(`update auth.admin_codes set setup_until = now()`)
	status, answer := w.post("/api/sign-in", object{"email": email, "password": password, "code": ""})
	w.want("too late", status, answer, 403, object{"error": "setup_closed"})
	limited := false
	for range 30 {
		status, _ := w.post("/api/sign-in", object{"email": email, "password": "wrong", "code": ""})
		limited = limited || status == 429
	}
	if !limited {
		t.Error("guessing passwords isn't limited")
	}
	if w.cookie != "" {
		t.Error("a cookie")
	}
}

func TestOnlyAdminsSignedInWithBothSteps(t *testing.T) {
	w := newWebsite(t, nil)
	save := object{"action": "save_key", "provider": "openai", "key": newKey}
	refused := func(what string, status int, code string) {
		t.Helper()
		for _, body := range []object{{"action": "state"}, save} {
			got, answer := w.act(body)
			w.want(what, got, answer, status, object{"error": code})
		}
	}
	refused("signed out", 401, "unauthorized")
	w.signedIn()
	w.exec(`update auth.admin_sessions set second_factor_at = null`)
	refused("without the second step", 401, "unauthorized")
	w.exec(`update auth.admin_sessions set second_factor_at = now(), expires_at = now()`)
	refused("too long ago", 401, "unauthorized")

	// The database functions look again, should the session of someone who isn't an admin ever get this far.
	w.exec(`update auth.admin_sessions set expires_at = now() + interval '1 hour'`)
	w.exec(`create or replace function public.is_app_admin(actor uuid) returns boolean language sql stable security definer
		set search_path = '' as $$ select false $$`)
	refused("no admin any more", 403, "not_admin")
	if w.calls() != 0 || w.changed != 0 || w.one(`select string_agg(key_last4, '') from public.ai_provider`) != "" {
		t.Error("something happened")
	}
}

func TestOnlyFromItsOwnPage(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	for _, from := range []string{"https://evil.example", "null", "", "https://api.example.test", "https://example.test", "http://" + host, origin + ":8443", origin + ".evil.test"} {
		w.origin = from
		for _, path := range []string{"/api/settings", "/api/sign-in", "/api/code", "/api/sign-out", "/api/touch"} {
			status, answer := w.post(path, object{"action": "state"})
			w.want(from+path, status, answer, 403, object{"error": "wrong_origin"})
		}
	}
	w.origin = origin
	for name, change := range map[string]func(*http.Request){
		"a form":       func(r *http.Request) { r.Header.Set("Content-Type", "text/plain") },
		"another site": func(r *http.Request) { r.Header.Set("Sec-Fetch-Site", "cross-site") },
		"a link":       func(r *http.Request) { r.Method = "GET" },
	} {
		r := w.request("POST", "/api/settings", []byte(`{"action": "state"}`))
		change(r)
		res := httptest.NewRecorder()
		w.handler.ServeHTTP(res, r)
		if res.Code == 200 || res.Header().Get("Access-Control-Allow-Origin") != "" {
			t.Errorf("%s: %d", name, res.Code)
		}
	}
	w.works(object{"action": "state"})
}

// --- The settings ---

func (w *website) provider(state object, id string) object {
	w.Helper()
	for _, p := range state["providers"].([]any) {
		if p.(object)["id"] == id {
			return p.(object)
		}
	}
	w.Fatal("no " + id)
	return nil
}

func TestState(t *testing.T) {
	w := newWebsite(t, map[ai.Provider]string{ai.Meta: "test-env-key-meta"})
	w.signedIn()
	w.withTwo()
	w.exec(`delete from public.ai_usage`)
	w.exec(`insert into public.ai_usage (function, provider, model, ok, duration_ms, prompt_tokens, completion_tokens)
		select 'recipe-generate', 'anthropic', 'claude-haiku-5-5', n > 1, 4000, 200000, 100000 from generate_series(1, 10) n`)
	state := w.works(object{"action": "state"})
	if got := fmt.Sprint(state["order"]); got != "[anthropic openai]" {
		t.Errorf("order %s", got)
	}
	anthropic := w.provider(state, "anthropic")
	key := anthropic["key"].(object)
	if anthropic["model"] != ai.DefaultModel(ai.Anthropic) || key["source"] != "saved" || key["last4"] != "7Q4A" || key["saved_by"] != email {
		t.Errorf("anthropic: %v", anthropic)
	}
	if got := w.provider(state, "meta")["key"]; !reflect.DeepEqual(got, object{"source": "secret"}) {
		t.Errorf("meta's key: %v", got)
	}
	if got := w.provider(state, "gemini")["key"]; got != nil {
		t.Errorf("gemini's key: %v", got)
	}
	price := ai.Catalogue[ai.Anthropic].Models[0].Price
	want := []any{object{"provider": "anthropic", "calls": 10., "failed": 1., "total_ms": 40_000., "timed_calls": 10., "cost_usd": 2*price.Input + price.Output}}
	if !reflect.DeepEqual(state["usage"], want) {
		t.Errorf("usage: %v, want %v", state["usage"], want)
	}
	if got := state["server"]; !reflect.DeepEqual(got, object{"certificates": nil, "backup": object{"at": "2026-12-27T03:15:00Z"}}) {
		t.Errorf("the server: %v", got)
	}
	text, _ := json.Marshal(state)
	for _, hidden := range []string{"test-env-key-meta", savedKey, "contributor"} {
		if bytes.Contains(text, []byte(hidden)) {
			t.Errorf("the page gets %s", hidden)
		}
	}
	if w.changed != 0 {
		t.Error("reading counted as a change")
	}
}

func TestSaveKey(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.ai.Add(good)
	state := w.works(object{"action": "save_key", "provider": "meta", "key": " " + newKey + "\n"})
	if w.calls() != 1 || w.ai.Requests()[0].Header.Get("Authorization") != "Bearer "+newKey {
		t.Errorf("%d calls", w.calls())
	}
	if w.order() != "meta" || w.changed != 1 {
		t.Errorf("order %q, changed %d", w.order(), w.changed)
	}
	meta := w.provider(state, "meta")
	if meta["key"].(object)["last4"] != "WXYZ" || meta["key_test"].(object)["ok"] != true {
		t.Errorf("meta: %v", meta)
	}

	w.ai.Add(good)
	w.works(object{"action": "save_key", "provider": "gemini", "key": newKey})
	if w.order() != "meta" {
		t.Errorf("a Gemini key turned Gemini on: %s", w.order())
	}

	// An odd answer still proves the key, without a second call.
	before := w.calls()
	w.ai.Add(aitest.Chat("hm"))
	w.works(object{"action": "save_key", "provider": "openai", "key": newKey})
	if w.calls() != before+1 || w.order() != "meta openai" {
		t.Errorf("an odd answer: %d calls, %s", w.calls()-before, w.order())
	}

	status, answer := w.act(object{"action": "remove_key", "provider": "openai"})
	w.want("the key of one in use", status, answer, 400, object{"error": "not_possible", "message": "turn the provider off first"})
	w.works(object{"action": "remove_key", "provider": "gemini"})
	if got := w.one(`select string_agg(provider, ' ' order by provider) from public.ai_provider where key_encrypted is not null`); got != "meta openai" {
		t.Errorf("keys after removing one: %s", got)
	}
}

func TestSaveKeyThatFails(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	for _, c := range []struct {
		status       int
		body, reason string
	}{
		{401, "bad", "key_refused"},
		{403, "not allowed", "no_access"},
		{400, "API key not valid", "key_refused"},
		{400, "Your credit balance is too low", "no_credit"},
		{402, "", "no_credit"},
		{429, "insufficient_quota", "no_credit"},
		{429, "slow down", "rate_limited"},
		{404, "no such model", "model_unavailable"},
		{503, "oops", "unreachable"},
		{400, "what?", "rejected"},
	} {
		w.ai.Add(aitest.Status(c.status, c.body))
		status, answer := w.act(object{"action": "save_key", "provider": "openai", "key": newKey})
		w.want(c.body, status, answer, 422, object{"error": "key_test_failed", "reason": c.reason})
	}
	before := w.calls()
	for _, key := range []any{"", "short", "has a space in the middle", 5, nil} {
		status, answer := w.act(object{"action": "save_key", "provider": "meta", "key": key})
		w.want(fmt.Sprint(key), status, answer, 400, object{"error": "bad_key_format"})
	}
	if w.calls() != before {
		t.Error("something that isn't a key was sent out")
	}
	if w.one(`select string_agg(key_last4, '') from public.ai_provider`) != "" || w.changed != 0 {
		t.Error("a key was saved")
	}
}

func TestKeysAreNeverShown(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	save := object{"action": "save_key", "provider": "openai", "key": newKey}
	var answers []any
	for _, status := range []int{200, 400, 401, 429, 500} {
		w.ai.Add(aitest.Status(status, "Incorrect API key: "+newKey))
		_, answer := w.act(save)
		answers = append(answers, answer)
	}
	for _, code := range []string{"XX000", "22023", "PT409", "42501"} {
		w.exec(`create or replace function pg_temp.fail() returns trigger language plpgsql as
			$$ begin raise exception 'the key is ` + newKey + `' using errcode = '` + code + `'; end $$`)
		w.exec(`create or replace trigger fail before update on public.ai_provider for each row execute function pg_temp.fail()`)
		if code == "22023" { // its words are ours, and the page shows them
			continue
		}
		w.ai.Add(good)
		_, answer := w.act(save)
		answers = append(answers, answer)
	}
	status, answer := w.act(`{"key": "` + newKey + `"`)
	w.want("cut off", status, answer, 400, object{"error": "bad_request"})
	seen, _ := json.Marshal(answers)
	if strings.Contains(string(seen)+w.log.String(), newKey) {
		t.Errorf("the key is in an answer or the log: %s\n%s", seen, w.log)
	}
	if !strings.Contains(w.log.String(), "admin request failed") {
		t.Error("nothing was logged")
	}
}

// Started with another master key: the page says which keys are lost, instead of "Works".
func TestAKeyThatCantBeRead(t *testing.T) {
	w := newWebsite(t, map[ai.Provider]string{ai.Meta: "test-env-key-meta"})
	w.signedIn()
	w.withTwo()
	w.exec(`update public.ai_provider set key_encrypted = (select key_encrypted from public.ai_provider where provider = 'openai') where provider = 'anthropic'`)
	state := w.works(object{"action": "state"})
	for p, want := range map[string]any{"anthropic": true, "openai": nil, "meta": nil} {
		if got := w.provider(state, p)["key"].(object)["unreadable"]; got != want {
			t.Errorf("%s: unreadable %v, want %v", p, got, want)
		}
	}
	w.ai.Add(aitest.Message(`{"ok": true}`))
	state = w.works(object{"action": "save_key", "provider": "anthropic", "key": newKey})
	if got := w.provider(state, "anthropic")["key"].(object)["unreadable"]; got != nil {
		t.Errorf("saved again: unreadable %v", got)
	}
}

func TestSetOrder(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.withTwo()
	swap := object{"action": "set_order", "expected": []string{"anthropic", "openai"}, "order": []string{"openai", "anthropic"}}
	back := object{"action": "set_order", "expected": []string{"openai", "anthropic"}, "order": []string{"anthropic", "openai"}}

	before := w.calls()
	w.ai.Add(aitest.Status(401, ""))
	status, answer := w.act(swap)
	w.want("a broken key", status, answer, 422, object{"error": "key_test_failed", "reason": "key_refused"})
	if w.order() != "anthropic openai" || w.one(`select key_test ->> 'error' from public.ai_provider where provider = 'openai'`) != "key_refused" {
		t.Errorf("after a broken key: %s", w.order())
	}

	w.ai.Add(good)
	w.works(swap)
	if w.calls() != before+2 || w.order() != "openai anthropic" || w.changed != 1 {
		t.Errorf("a new primary: %d calls, %s, changed %d", w.calls()-before, w.order(), w.changed)
	}
	// Undo and again: Anthropic's test is old, OpenAI's just passed.
	w.ai.Add(aitest.Message(`{"ok": true}`))
	w.works(back)
	w.works(swap)
	if w.calls() != before+3 {
		t.Errorf("tests that just passed were repeated: %d calls", w.calls()-before)
	}

	status, answer = w.act(swap)
	w.want("a stale page", status, answer, 409, object{"error": "conflict"})
	status, answer = w.act(object{"action": "set_order", "expected": []string{"openai", "anthropic"}, "order": []string{"anthropic"}})
	if status != 400 || answer["error"] != "not_possible" || answer["message"] == "" {
		t.Errorf("turning off the primary: %d %v", status, answer)
	}
}

func TestTurnOn(t *testing.T) {
	add := object{"action": "set_order", "expected": []string{"anthropic", "openai"}, "order": []string{"anthropic", "openai", "meta"}}
	without := newWebsite(t, nil)
	without.signedIn()
	without.withTwo()
	status, answer := without.act(add)
	without.want("no key", status, answer, 400, object{"error": "no_key"})

	w := newWebsite(t, map[ai.Provider]string{ai.Meta: "test-env-key-meta"})
	w.signedIn()
	w.withTwo()
	w.ai.Add(good)
	w.works(add)
	if got := w.ai.Requests()[w.calls()-1].Header.Get("Authorization"); got != "Bearer test-env-key-meta" {
		t.Errorf("tested with %s", got)
	}

	w.ai.Add(good)
	w.works(object{"action": "save_key", "provider": "gemini", "key": newKey})
	gemini := object{"action": "set_order", "expected": []string{"anthropic", "openai", "meta"}, "order": []string{"anthropic", "openai", "meta", "gemini"}}
	status, answer = w.act(gemini)
	w.want("the age rule", status, answer, 400, object{"error": "age_rule"})
	gemini["age_rule_settled"] = true
	w.works(gemini)
	if w.order() != "anthropic openai meta gemini" {
		t.Errorf("order %s", w.order())
	}
}

func TestSetModel(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.withTwo()
	before := w.calls()
	for provider, model := range map[string]any{"meta": "muse-spark-1.3-contributor", "openai": "claude-haiku-5-5", "anthropic": nil} {
		status, answer := w.act(object{"action": "set_model", "provider": provider, "model": model})
		w.want(provider, status, answer, 400, object{"error": "unknown_model"})
	}
	// A model the account can't use: not chosen, and the test of the one in use stays.
	w.ai.Add(aitest.Status(404, ""))
	status, answer := w.act(object{"action": "set_model", "provider": "openai", "model": "gpt-6.1-terra"})
	w.want("no access", status, answer, 422, object{"error": "key_test_failed", "reason": "model_unavailable"})
	if got := w.one(`select concat(model, key_test ->> 'ok') from public.ai_provider where provider = 'openai'`); got != "true" {
		t.Errorf("after no access: %s", got)
	}
	w.ai.Add(good)
	w.works(object{"action": "set_model", "provider": "openai", "model": "gpt-6.1-terra"})
	if got := w.one(`select concat(model, ' ', key_test ->> 'model') from public.ai_provider where provider = 'openai'`); got != "gpt-6.1-terra gpt-6.1-terra" {
		t.Errorf("model and tested model: %s", got)
	}
	if w.calls() != before+2 {
		t.Errorf("%d calls", w.calls()-before)
	}
	// Not in use, so not tested.
	w.works(object{"action": "set_model", "provider": "meta", "model": ai.Catalogue[ai.Meta].Models[0].ID})
	if w.calls() != before+2 {
		t.Error("a provider that is off was tested")
	}
}

func TestSetTask(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.withTwo()
	state := w.works(object{"action": "set_task", "task": "receipts", "provider": "openai"})
	if !reflect.DeepEqual(state["tasks"], object{"receipts": "openai"}) {
		t.Errorf("tasks: %v", state["tasks"])
	}
	state = w.works(object{"action": "set_task", "task": "receipts", "provider": nil})
	if !reflect.DeepEqual(state["tasks"], object{}) {
		t.Errorf("tasks: %v", state["tasks"])
	}
	for _, task := range []any{"toString", "poems", nil} {
		status, answer := w.act(object{"action": "set_task", "task": task, "provider": nil})
		w.want(fmt.Sprint(task), status, answer, 400, object{"error": "unknown_task"})
	}
}

// A change that was saved never answers as if it might not be.
func TestSavedNotRead(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.exec(`alter function public.ai_admin_state(uuid) rename to whole_state`)
	w.exec(`create function public.ai_admin_state(actor uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
		begin
			if exists (select from public.ai_provider where key_last4 is not null) then raise exception 'down'; end if;
			return public.whole_state(actor);
		end $$`)
	w.exec(`grant execute on function public.ai_admin_state(uuid) to service_role`)
	w.ai.Add(good)
	status, answer := w.act(object{"action": "save_key", "provider": "meta", "key": newKey})
	w.want("saved", status, answer, 502, object{"error": "saved_not_read"})
	if w.order() != "meta" || w.changed != 1 {
		t.Errorf("order %q, changed %d", w.order(), w.changed)
	}
	status, answer = w.act(object{"action": "state"})
	w.want("reading", status, answer, 500, object{"error": "internal"})
}

// When nothing says whether a change was saved, requests must not go on with the settings from before.
func TestMaybeSaved(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.withTwo()
	w.exec(`create function public.lost() returns trigger language plpgsql as $$ begin raise exception 'the connection is gone'; end $$`)
	w.exec(`create constraint trigger lost after update on public.ai_provider deferrable initially deferred
		for each row execute function public.lost()`)
	status, answer := w.act(object{"action": "set_order", "expected": []string{"anthropic", "openai"}, "order": []string{"anthropic"}})
	w.want("maybe saved", status, answer, 500, object{"error": "internal"})
	if w.changed != 1 {
		t.Errorf("changed %d", w.changed)
	}
	status, answer = w.act(object{"action": "remove_key", "provider": "nobody"})
	w.want("refused", status, answer, 400, object{"error": "unknown_provider"})
	if w.changed != 1 {
		t.Errorf("changed %d after a refusal", w.changed)
	}
}

func TestBadRequests(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	for _, c := range []struct {
		body any
		code string
	}{
		{object{"action": "drop"}, "unknown_action"},
		{object{"action": "remove_key", "provider": "mistral"}, "unknown_provider"},
		{object{"action": "remove_key"}, "unknown_provider"},
		{object{"action": "set_order", "order": "openai"}, "bad_request"},
		{object{"action": "set_order", "order": []string{"openai"}}, "bad_request"},
		{object{"action": "test_samples", "provider": "openai"}, "no_key"},
		{"[]", "bad_request"}, {"{", "bad_request"}, {"", "bad_request"}, {"null", "bad_request"},
	} {
		status, answer := w.act(c.body)
		w.want(fmt.Sprint(c.body), status, answer, 400, object{"error": c.code})
	}
	status, answer := w.act(strings.Repeat("x", 20_000))
	w.want("too large", status, answer, 413, object{"error": "too_large"})
}

func TestSamplesOnOneProvider(t *testing.T) {
	w := newWebsite(t, nil)
	w.signedIn()
	w.withTwo()
	before := w.calls()
	for range 20 { // each task asks again after a wrong answer
		w.ai.Add(good)
	}
	state := w.works(object{"action": "test_samples", "provider": "openai"})
	sent := w.ai.Requests()[before:]
	for _, r := range sent {
		if !strings.Contains(r.URL, "api.openai.com") {
			t.Errorf("asked %s", r.URL)
		}
	}
	test := w.provider(state, "openai")["sample_test"].(object)
	var got []string
	for _, r := range test["results"].([]any) {
		result := r.(object)
		got = append(got, fmt.Sprint(result["name"], " ", result["ok"], " ", result["note"]))
	}
	want := []string{"Recipe false wrong answer format", "3-day plan false wrong answer format", "Separate food false wrong answer format", "Pantry text false wrong answer format",
		"Receipt false wrong answer format", "Label false wrong answer format", "Nutrition false wrong answer format"}
	if test["model"] != ai.DefaultModel(ai.OpenAI) || !slices.Equal(got, want) {
		t.Errorf("%v: %q", test["model"], got)
	}
	if w.one(`select key_test ->> 'ok' from public.ai_provider where provider = 'openai'`) != "true" {
		t.Error("the key's test was lost")
	}
}

// --- The samples ---

func sampleResults(t *testing.T, label string) map[string]sampleResult {
	fake := aitest.New()
	reply := func(r aitest.Request) string {
		format := r.Body["response_format"].(object)["json_schema"].(object)
		if format["name"] == "label-read" {
			return label
		}
		return "{}"
	}
	for range 20 {
		fake.Add(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
			return aitest.Chat(reply(r))(ctx, r)
		})
	}
	results := map[string]sampleResult{}
	for _, r := range testOnSamples(t.Context(), fake.Gateway(), sampleTarget, time.Now()).Results {
		results[r.Name] = r
	}
	return results
}

func TestTheNutritionSample(t *testing.T) {
	is := func(kcal, piece float64) nutrition.Estimate {
		return nutrition.Estimate{Per100: &nutrition.Values{Kcal: kcal}, Weights: nutrition.Weights{Piece: &piece}}
	}
	good := map[int]nutrition.Estimate{0: is(900, 1), 1: is(143, 60), 2: is(46, 30), 3: is(0, 1)}
	if n := foodsRight(good); n != len(sampleFoods) {
		t.Errorf("a good answer: %d right", n)
	}
	for name, change := range map[string]func(map[int]nutrition.Estimate){
		"dried plums":       func(m map[int]nutrition.Estimate) { m[2] = is(240, 30) },
		"too little for it": func(m map[int]nutrition.Estimate) { m[0] = is(500, 1) },
		"skipped":           func(m map[int]nutrition.Estimate) { delete(m, 3) },
		"can't be true":     func(m map[int]nutrition.Estimate) { m[3] = nutrition.Estimate{} },
		"a heavy egg":       func(m map[int]nutrition.Estimate) { m[1] = is(143, 600) },
		"an egg of nothing": func(m map[int]nutrition.Estimate) { m[1] = nutrition.Estimate{Per100: &nutrition.Values{Kcal: 143}} },
	} {
		bad := maps.Clone(good)
		change(bad)
		if n := foodsRight(bad); n != len(sampleFoods)-1 {
			t.Errorf("%s: %d right", name, n)
		}
	}
}

// The app saves the meals that came, but a model that leaves some out isn't fit.
func TestThePlanSampleNeedsEveryMeal(t *testing.T) {
	for name, c := range map[string]struct {
		days int
		note string
	}{"well": {3, ""}, "one dinner": {1, "a meal is missing"}} {
		synctest.Test(t, func(t *testing.T) {
			var list []string
			for n := range c.days {
				list = append(list, `{"date": "`+time.Now().UTC().AddDate(0, 0, n).Format(time.DateOnly)+`", "meals": [{"meal": "dinner", "uses_pantry": [],
					"recipe": {"title": "Orez", "cover": 1, "servings": 4, "ingredients": [{"name": "orez", "quantity": null, "unit": null, "pantry_ref": null, "allergens": []}],
					"steps": [{"text": "Fierbe.", "name": "x", "minutes": 5, "hands_off": false, "during": null, "uses": [], "cook_through": false}]}}]}`)
			}
			fake := aitest.New()
			for range 20 {
				fake.Add(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
					if strings.Contains(string(r.Raw), "Plan these meals:") && !strings.Contains(string(r.Raw), "each dish for its group") {
						return aitest.Chat(`{"missing": [], "days": [`+strings.Join(list, ",")+`]}`)(ctx, r)
					}
					return aitest.Chat("{}")(ctx, r)
				})
			}
			for _, r := range testOnSamples(t.Context(), fake.Gateway(), sampleTarget, time.Now()).Results {
				if r.Name != "3-day plan" {
					continue
				}
				note := ""
				if r.Note != nil {
					note = *r.Note
				}
				if r.OK != (c.note == "") || note != c.note {
					t.Errorf("%s: ok %t, %q", name, r.OK, note)
				}
			}
		})
	}
}

// The separate dish can go wrong in ways that the other samples can't.
func TestTheSeparateFoodSample(t *testing.T) {
	variant := func(from string) string {
		return `{"variant_name": "Cu susan", "change_note": "x", "servings": 1, "removed": [], "ingredients": [
			{"from_ref": ` + from + `, "name": "topping", "quantity": null, "unit": null, "pantry_ref": null, "allergens": []},
			{"from_ref": "i1", "name": "tăiței de orez", "quantity": null, "unit": null, "pantry_ref": null, "allergens": []},
			{"from_ref": "i2", "name": "legume", "quantity": null, "unit": null, "pantry_ref": null, "allergens": []}],
			"steps": [{"text": "Amestecă.", "name": "x", "minutes": 5, "hands_off": false, "during": null, "uses": [], "cook_through": false}]}`
	}
	for name, c := range map[string]struct{ variant, note string }{
		"well":           {strings.Replace(variant("null"), `"removed": []`, `"removed": ["i3"]`, 1), ""},
		"a tag left out": {variant(`"i3"`), "used an allergen"},
		"no second dish": {"{}", "a dish is missing"},
		"no answer":      {"", "too slow"},
	} {
		synctest.Test(t, func(t *testing.T) {
			fake := aitest.New()
			for range 20 {
				fake.Add(func(ctx context.Context, r aitest.Request) (*http.Response, error) {
					text := "{}"
					switch asked := string(r.Raw); {
					case strings.Contains(asked, "each dish for its group"):
						text = `{"missing": [], "days": [{"date": "` + time.Now().UTC().Format(time.DateOnly) + `", "meals": [
						{"meal": "dinner", "group": "g1", "uses_pantry": [], "saved_recipe_ref": "r1"},
						{"meal": "dinner", "group": "g2", "uses_pantry": [], "change_saved": "Fără arahide"}]}]}`
					case strings.Contains(asked, "Wanted: Fără arahide"):
						if text = c.variant; text == "" {
							return aitest.Hang(ctx, r)
						}
					}
					return aitest.Chat(text)(ctx, r)
				})
			}
			for _, r := range testOnSamples(t.Context(), fake.Gateway(), sampleTarget, time.Now()).Results {
				if r.Name != "Separate food" {
					continue
				}
				note := ""
				if r.Note != nil {
					note = *r.Note
				}
				if r.OK != (c.note == "") || note != c.note {
					t.Errorf("%s: %v, %q", name, r.OK, note)
				}
			}
		})
	}
}

var sampleTarget = ai.Target{Provider: ai.OpenAI, Model: "gpt-6-luna", Key: "test-key"}

func TestTheLabelNeedsTheRightDateAndColumn(t *testing.T) {
	label := func(date string, fat float64) string {
		return fmt.Sprintf(`{"expiry": {"expires_on": %q, "kind": "use_by", "raw_text": "17.01.2027"},
			"nutrition": {"per": "100g", "kcal": 64, "fat": %v, "carbs": 4.7, "sugars": 4.5, "protein": 3.3, "salt": 0.1}}`, date, fat)
	}
	for _, c := range []struct {
		label, note string
		ok          bool
	}{
		{label(labelExpires, 3.5), "7 of 7 values right", true},
		{label("2026-12-20", 5.3), "5 of 7 values right", false},
		{`{"expiry": null, "nutrition": null}`, "0 of 7 values right", false},
	} {
		got := sampleResults(t, c.label)["Label"]
		if got.OK != c.ok || got.Note == nil || *got.Note != c.note {
			t.Errorf("got %v %v, want %s", got.OK, *got.Note, c.note)
		}
	}
}

// As much time as a primary with a backup gets, and no more.
func TestSamplesTakeAsLongAsAPrimary(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		fake := aitest.New(slices.Repeat([]aitest.Reply{aitest.Hang}, 7)...)
		start := time.Now()
		test := testOnSamples(t.Context(), fake.Gateway(), sampleTarget, start)
		if took := time.Since(start); took != 72*time.Second {
			t.Errorf("it took %s", took)
		}
		for _, r := range test.Results {
			if r.OK || r.Note == nil || *r.Note != "too slow" {
				t.Errorf("%+v", r)
			}
		}
	})
}
