package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// typed is a file with what someone pipes into the command.
func typed(t *testing.T, text string) *os.File {
	t.Helper()
	path := filepath.Join(t.TempDir(), "in")
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	return f
}

// The commands as someone uses them on the server, on a real database and port.
func TestFromAnEmptyDatabase(t *testing.T) {
	url := testdb.Empty(t)
	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := free.Addr().String()
	free.Close()
	t.Setenv("MERINDE_DATABASE_URL", url)
	t.Setenv("MERINDE_LISTEN", address)
	command := func(in string, args ...string) (string, error) {
		var out bytes.Buffer
		err := run(t.Context(), args, typed(t, in), &out)
		return out.String(), err
	}

	if _, err := command("a good password\n", "user", "add", "ana@example.test"); err == nil || !strings.Contains(err.Error(), "merinde migrate") {
		t.Errorf("before the migrations: %v", err)
	}
	testdb.WithRolesLocked(t, func() {
		if _, err := command("", "migrate"); err != nil {
			t.Fatal(err)
		}
	})
	if out, err := command("a good password\r\n", "user", "add", "ana@example.test"); err != nil || strings.Contains(out, "password") {
		t.Errorf("add: %q, %v", out, err)
	}
	if _, err := command("a good password", "user", "add", "bogdan@example.test"); err != nil {
		t.Error(err)
	}
	if _, err := command("short\n", "user", "password", "ana@example.test"); err == nil {
		t.Error("a short password was taken")
	}

	ctx, stop := context.WithCancel(t.Context())
	served := make(chan error, 1)
	var log bytes.Buffer
	testdb.WithRolesLocked(t, func() {
		go func() { served <- run(ctx, []string{"serve"}, nil, &log) }()
		waitFor(t, "http://"+address+"/v1/health")
	})
	if out, err := command("", "health"); err != nil || out != "program: running\n" {
		t.Errorf("health: %q, %v", out, err)
	}
	signIn := func(password string) int {
		t.Helper()
		res, err := http.Post("http://"+address+"/v1/auth/sign-in", "application/json",
			strings.NewReader(fmt.Sprintf(`{"email": "ana@example.test", "password": %q}`, password)))
		if err != nil {
			t.Fatal(err)
		}
		io.Copy(io.Discard, res.Body)
		res.Body.Close()
		return res.StatusCode
	}
	if status := signIn("a good password"); status != 200 {
		t.Errorf("sign in: %d", status)
	}
	if _, err := command("another password", "user", "password", "ana@example.test"); err != nil {
		t.Error(err)
	}
	if old, new := signIn("a good password"), signIn("another password"); old != 401 || new != 200 {
		t.Errorf("after the change: old %d, new %d", old, new)
	}
	stream := follow(t, "http://"+address)
	defer stream.Close()
	if _, err := command("", "user", "remove", "ana@example.test"); err != nil {
		t.Error(err)
	}
	if status := signIn("another password"); status != 401 {
		t.Errorf("after removing the account: %d", status)
	}

	stop()
	select {
	case err := <-served:
		if err != nil {
			t.Errorf("shutdown: %v", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("it doesn't stop")
	}
	if _, err := command("", "health"); err == nil {
		t.Error("health says a stopped program runs")
	}
	if rest, err := io.ReadAll(stream); err != nil || len(rest) != 0 {
		t.Errorf("the open stream: %q, %v", rest, err)
	}
	if !strings.Contains(log.String(), `"stopped"`) {
		t.Errorf("log: %s", log.String())
	}
}

// follow opens the live updates of someone in a household, and returns the rest of the answer.
func follow(t *testing.T, server string) io.ReadCloser {
	t.Helper()
	call := func(path, token, body string) *http.Response {
		method := "POST"
		if body == "" {
			method = "GET"
		}
		r, _ := http.NewRequest(method, server+path, strings.NewReader(body))
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		res, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		if res.StatusCode != 200 {
			t.Fatalf("%s: %d", path, res.StatusCode)
		}
		return res
	}
	var session struct{ Token string }
	res := call("/v1/auth/sign-in", "", `{"email": "bogdan@example.test", "password": "a good password"}`)
	if err := json.NewDecoder(res.Body).Decode(&session); err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	call("/v1/household", session.Token, `{"name": "Acasa"}`).Body.Close()
	res = call("/v1/live", session.Token, "")
	first := make([]byte, len("event: connected\ndata: {}\n\n"))
	if _, err := io.ReadFull(res.Body, first); err != nil || !strings.HasPrefix(string(first), "event: connected") {
		t.Fatalf("stream: %q, %v", first, err)
	}
	return res.Body
}

func waitFor(t *testing.T, url string) {
	t.Helper()
	for range 200 {
		if res, err := http.Get(url); err == nil {
			res.Body.Close()
			if res.StatusCode == 200 {
				return
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("the server doesn't answer")
}

// The admin website next to the API: only an account that `merinde admin add` named gets as far as the QR code.
func TestTheAdminWebsite(t *testing.T) {
	free, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := free.Addr().String()
	free.Close()
	t.Setenv("MERINDE_DATABASE_URL", testdb.Empty(t))
	t.Setenv("MERINDE_LISTEN", address)
	command := func(in string, args ...string) (string, error) {
		var out bytes.Buffer
		err := run(t.Context(), args, typed(t, in), &out)
		return out.String(), err
	}
	if _, err := command("", "admin", "add", "ana@example.test"); err == nil || !strings.Contains(err.Error(), "merinde migrate") {
		t.Errorf("before the migrations: %v", err)
	}
	testdb.WithRolesLocked(t, func() {
		if _, err := command("", "migrate"); err != nil {
			t.Fatal(err)
		}
	})
	if _, err := command("", "admin", "add", "ana@example.test"); !errors.Is(err, auth.ErrNoSuchUser) {
		t.Errorf("without an account: %v", err)
	}
	if _, err := command("a good password", "user", "add", "ana@example.test"); err != nil {
		t.Fatal(err)
	}
	if out, err := command("", "admin", "add", "ana@example.test"); err != nil || !strings.Contains(out, "MERINDE_ADMIN_HOST") {
		t.Errorf("while the website is off: %q, %v", out, err)
	}

	t.Setenv("MERINDE_ADMIN_HOST", "admin.example.test")
	t.Setenv("MERINDE_MASTER_KEY", "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=")
	ctx, stop := context.WithCancel(t.Context())
	served := make(chan error, 1)
	testdb.WithRolesLocked(t, func() {
		go func() { served <- run(ctx, []string{"serve"}, nil, io.Discard) }()
		waitFor(t, "http://"+address+"/v1/health")
	})
	signIn := func(host string) (int, string) {
		t.Helper()
		r, _ := http.NewRequest("POST", "http://"+address+"/api/sign-in", strings.NewReader(`{"email": "ana@example.test", "password": "a good password", "code": ""}`))
		r.Host = host
		r.Header.Set("Origin", "https://"+host)
		r.Header.Set("Content-Type", "application/json")
		res, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		body, _ := io.ReadAll(res.Body)
		return res.StatusCode, string(body)
	}
	if status, body := signIn("admin.example.test"); status != 200 || !strings.Contains(body, "data:image/png") {
		t.Errorf("sign in: %d %.80s", status, body)
	}
	if status, _ := signIn("api.example.test"); status != 404 {
		t.Errorf("under the API's name: %d", status)
	}
	if out, err := command("", "admin", "reset-code", "ana@example.test"); err != nil || strings.Contains(out, "MERINDE_ADMIN_HOST") {
		t.Errorf("reset-code: %q, %v", out, err)
	}
	if _, err := command("", "admin", "remove", "ana@example.test"); err != nil {
		t.Error(err)
	}
	if status, body := signIn("admin.example.test"); status != 403 || !strings.Contains(body, "not_admin") {
		t.Errorf("after remove: %d %s", status, body)
	}
	stop()
	if err := <-served; err != nil {
		t.Error(err)
	}
}

func TestUsage(t *testing.T) {
	t.Setenv("MERINDE_DATABASE_URL", "postgres://merinde:x@127.0.0.1:1/merinde")
	for _, args := range [][]string{{}, {"help"}, {"serve", "now"}, {"user"}, {"user", "add"}, {"user", "list", "x"}, {"user", "add", "a", "b"},
		{"admin"}, {"admin", "add"}, {"admin", "list", "x"}} {
		if err := run(t.Context(), args, nil, io.Discard); !errors.Is(err, errUsage) {
			t.Errorf("%v: %v", args, err)
		}
	}
}

func TestSettingsAreCheckedFirst(t *testing.T) {
	t.Setenv("MERINDE_DATABASE_URL", "")
	t.Setenv("MERINDE_SIGN_UP", "open")
	err := run(t.Context(), []string{"serve"}, nil, io.Discard)
	if err == nil || !strings.Contains(err.Error(), "MERINDE_DATABASE_URL is missing") || !strings.Contains(err.Error(), "confirmation emails") {
		t.Errorf("got %v", err)
	}
}
