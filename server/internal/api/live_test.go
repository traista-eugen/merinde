package api

import (
	"bufio"
	"context"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/testdb"
)

// patience is for things that take milliseconds, unless the computer is busy.
const patience = 10 * time.Second

// mostTime is how long a request may take here: less than the real 15 and 40 seconds, but enough on a busy computer.
const mostTime = 1500 * time.Millisecond

// newLiveHomes listens for changes, with a server as impatient as the real one, only faster.
func newLiveHomes(t *testing.T, change func(*api, *http.Server)) *homes {
	t.Helper()
	h := furnish(newServerWith(t, func(a *api, s *http.Server) {
		s.ReadTimeout, s.WriteTimeout = mostTime, mostTime
		if change != nil {
			change(a, s)
		}
	}))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { h.hub.Run(ctx, h.d.DB); close(done) }()
	t.Cleanup(func() { cancel(); <-done })
	h.until("it listens", func() bool {
		p, err := h.hub.Join(testdb.UUID(t, nowhere), testdb.UUID(t, nowhere), testdb.UUID(t, nowhere))
		if err == nil {
			p.Leave()
		}
		return err == nil
	})
	return h
}

func (s *server) until(what string, is func() bool) {
	s.t.Helper()
	for end := time.Now().Add(patience); !is(); time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			s.t.Fatalf("waited too long until %s", what)
		}
	}
}

// stream is a phone that follows. Its lines arrive in the channel, which closes with the stream.
type stream struct {
	t        *testing.T
	lines    chan string
	close    func()
	protocol string
}

func (h *homes) follow(token string) *stream { h.t.Helper(); return h.followOn(h.Server, token) }

func (h *homes) followOn(server *httptest.Server, token string) *stream {
	h.t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	h.t.Cleanup(cancel)
	r, _ := http.NewRequestWithContext(ctx, "GET", server.URL+"/v1/live", nil)
	r.Header.Set("Authorization", "Bearer "+token)
	answer, err := server.Client().Do(r)
	if err != nil {
		h.t.Fatal(err)
	}
	if answer.StatusCode != 200 || answer.Header.Get("Content-Type") != "text/event-stream" || answer.Header.Get("Cache-Control") != "no-store" {
		h.t.Fatalf("stream: %d %v", answer.StatusCode, answer.Header)
	}
	s := &stream{h.t, make(chan string, 1000), cancel, answer.Proto}
	go func() {
		defer close(s.lines)
		defer answer.Body.Close()
		for lines := bufio.NewScanner(answer.Body); lines.Scan(); {
			s.lines <- lines.Text()
		}
	}()
	s.next("connected {}")
	return s
}

// event waits for the next one: its name and data, or "end".
func (s *stream) event() string {
	s.t.Helper()
	name := ""
	limit := time.After(patience)
	for {
		select {
		case line, open := <-s.lines:
			if !open {
				return "end"
			}
			if text, ok := strings.CutPrefix(line, "event: "); ok {
				name = text
			} else if text, ok := strings.CutPrefix(line, "data: "); ok {
				return name + " " + text
			}
		case <-limit:
			s.t.Fatal("no event")
		}
	}
}

func (s *stream) next(want string) {
	s.t.Helper()
	if got := s.event(); got != want {
		s.t.Fatalf("got %q, want %q", got, want)
	}
}

// quiet fails when something comes that isn't a ping.
func (s *stream) quiet() {
	s.t.Helper()
	limit := time.After(150 * time.Millisecond)
	for {
		select {
		case line, open := <-s.lines:
			if !open || line != "" && !strings.HasPrefix(line, ":") {
				s.t.Fatalf("got %q (open: %t), want nothing", line, open)
			}
		case <-limit:
			return
		}
	}
}

func changedEvent(table string) string { return `changed {"table":"` + table + `"}` }

func TestLiveTellsTheHouseholdWhatChanged(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	ana, ioana, bogdan := h.follow(h.ana), h.follow(h.ioana), h.follow(h.bogdan)

	h.want("POST", "/v1/list", h.ana, `{"items": [{"name": "a"}, {"name": "b"}, {"name": "c"}]}`, 200)
	ana.next(changedEvent("shopping_list_item"))
	ioana.next(changedEvent("shopping_list_item"))
	ana.quiet() // three rows, one event
	h.want("DELETE", "/v1/pantry/"+anasMilk, h.ana, "", 204)
	ioana.next(changedEvent("pantry_item"))
	h.want("PATCH", "/v1/plan/"+anasLunch, h.ana, `{"cooked": true}`, 200)
	ioana.next(changedEvent("meal_plan_entry"))
	h.want("PATCH", "/v1/variants/"+original, h.ana, `{"is_favourite": true}`, 200)
	ioana.next(changedEvent("recipe"))
	h.want("POST", "/v1/variants/"+original+"/versions", h.ana, `{"restore": "`+version1+`", "current": "`+version2+`"}`, 200)
	ioana.next(changedEvent("recipe"))
	h.want("DELETE", "/v1/recipes/"+anasSoup, h.ana, "", 204) // with its variants and versions, and out of the plan
	if got := []string{ioana.event(), ioana.event()}; !slices.Contains(got, changedEvent("recipe")) || !slices.Contains(got, changedEvent("meal_plan_entry")) {
		t.Errorf("a recipe is deleted: %q", got)
	}
	h.want("PATCH", "/v1/household/me", h.ana, `{"allergies": ["milk"]}`, 200)
	ioana.next(changedEvent("member"))
	h.want("POST", "/v1/household/join", h.dan, `{"code": "ANAS2345"}`, 200)
	ioana.next(changedEvent("member"))
	if _, err := h.d.Owner.Exec(t.Context(), `delete from public.member where user_id = $1`, h.danID); err != nil {
		t.Fatal(err)
	}
	ioana.next(changedEvent("member"))
	h.refused("POST", "/v1/list", h.ana, `{"items": [{"name": "d"}, {}]}`, 400, "invalid_request")
	h.want("PATCH", "/v1/household", h.ana, `{"name": "x"}`, 200) // only the usual meal times are followed
	ioana.quiet()
	h.want("PATCH", "/v1/plan/"+anasLunch, h.ana, `{"ready_at": "19:00"}`, 200)
	ioana.next(changedEvent("meal_plan_entry"))
	h.want("PATCH", "/v1/household", h.ana, `{"meal_times": {"dinner": "19:00"}}`, 200)
	ioana.next(changedEvent("household"))
	h.want("PATCH", "/v1/household", h.ana, `{"meal_times": {"dinner": "19:00"}}`, 200) // as it was
	ioana.quiet()
	bogdan.quiet()

	// All of that took longer than the server allows a normal request, and no stream holds a connection.
	time.Sleep(mostTime + 100*time.Millisecond)
	h.want("POST", "/v1/list", h.bogdan, `{"items": [{"name": "a"}]}`, 200)
	bogdan.next(changedEvent("shopping_list_item"))

	ana.close()
	ioana.close()
	h.until("the hub forgets who left", func() bool { return h.hub.Open() == 1 })
}

// Step times go into a version that is there already, and the other phones hear of that too.
func TestLiveTellsOfStepTimes(t *testing.T) {
	t.Parallel()
	c := &cooks{fake: aitest.New(onlyTimes("Tăiere"))}
	c.homes = newLiveHomes(t, func(a *api, _ *http.Server) { a.gateway = c.fake.Gateway(aitest.Spark) })
	ioana, bogdan := c.follow(c.ioana), c.follow(c.bogdan)
	c.addSoup()
	ioana.next(changedEvent("recipe"))
	ioana.quiet()
	c.ask("step-times", soupNow, 200)
	ioana.next(changedEvent("recipe"))
	ioana.quiet()
	c.ask("step-times", soupNow, 200) // they are there: nothing changes
	ioana.quiet()
	bogdan.quiet()
}

// With HTTP/2, which phones use as soon as there is HTTPS, a deadline ends a stream even while nothing is sent.
func TestLiveOverHTTP2(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, func(a *api, _ *http.Server) { a.times.write = 200 * time.Millisecond })
	secure := httptest.NewUnstartedServer(h.Config.Handler)
	secure.EnableHTTP2 = true
	secure.Config.ReadTimeout, secure.Config.WriteTimeout = mostTime, mostTime
	secure.StartTLS()
	t.Cleanup(secure.Close)
	ana := h.followOn(secure, h.ana)
	if ana.protocol != "HTTP/2.0" {
		t.Fatalf("this tests %s", ana.protocol)
	}
	for _, quantity := range []string{"2", "3"} {
		time.Sleep(mostTime + 300*time.Millisecond)
		h.want("PATCH", "/v1/list/"+anasButter, h.ana, `{"quantity": `+quantity+`, "unit": "pc"}`, 200)
		ana.next(changedEvent("shopping_list_item"))
	}
	ana.close()
	h.until("the hub forgets who left", func() bool { return h.hub.Open() == 0 })
}

// listeners counts, or cuts off, the connections that listen. Only their own role may.
func (h *homes) listeners(do string) (n int) {
	h.t.Helper()
	err := h.d.Backend().QueryRow(h.t.Context(), `
		select count(`+do+`) from pg_stat_activity where datname = current_database() and query ilike 'listen %'`).Scan(&n)
	if err != nil {
		h.t.Fatal(err)
	}
	return n
}

func TestLiveStreamsHoldNoConnection(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	for range 10 {
		h.follow(h.ana)
		h.follow(h.ioana)
		h.follow(h.bogdan)
	}
	if n := h.d.Backend().Stat().AcquiredConns(); n != 0 {
		t.Errorf("%d connections in use", n)
	}
	h.want("GET", "/v1/list", h.ana, "", 200) // 30 streams are more than the other pool has
	if n := h.listeners("*"); n != 1 {
		t.Errorf("%d connections listen, want 1", n)
	}
}

func TestLivePings(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, func(a *api, _ *http.Server) { a.times.ping = 20 * time.Millisecond })
	ana := h.follow(h.ana)
	for pings, begun := 0, time.Now(); pings < 30 || time.Since(begun) < 2*mostTime; {
		select {
		case line, open := <-ana.lines:
			if !open {
				t.Fatal("ended")
			}
			if line == ": ping" {
				pings++
			}
		case <-time.After(patience):
			t.Fatal("no ping")
		}
	}
}

func TestLiveEndsWithTheSession(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	ana, ioana, bogdan := h.follow(h.ana), h.follow(h.ioana), h.follow(h.bogdan)
	h.want("POST", "/v1/auth/sign-out", h.ana, "", 204)
	ana.next("end")
	h.refused("GET", "/v1/live", h.ana, "", 401, "not_signed_in")
	if _, err := h.d.Owner.Exec(t.Context(), `delete from public.member where user_id = $1`, h.ioanaID); err != nil {
		t.Fatal(err)
	}
	ioana.next("end")
	h.refused("GET", "/v1/live", h.ioana, "", 403, "no_household")
	bogdan.quiet()
	h.until("two are gone", func() bool { return h.hub.Open() == 1 })
}

// Leaving one household and joining another before anyone looks must not keep the old one's stream.
func TestLiveEndsWhenTheHouseholdIsAnother(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	ioana := h.follow(h.ioana)
	_, err := h.d.Owner.Exec(t.Context(), `update public.member set household_id = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' where user_id = $1`, h.ioanaID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.d.Owner.Exec(t.Context(), `select pg_notify('merinde_live', 'left ' || $1)`, h.ioanaID); err != nil {
		t.Fatal(err)
	}
	ioana.next("end")
}

// A session also ends by its age, and nothing says so then.
func TestLiveLooksAgainByItself(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, func(a *api, _ *http.Server) { a.times.check = 30 * time.Millisecond })
	ana := h.follow(h.ana)
	ana.quiet()
	if _, err := h.d.Owner.Exec(t.Context(), `update auth.sessions set expires_at = now() where user_id = $1`, h.anaID); err != nil {
		t.Fatal(err)
	}
	ana.next("end")
}

func TestLiveAfterALostDatabase(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	ana := h.follow(h.ana)
	for range 2 {
		h.until("the connection is cut", func() bool { return h.listeners("pg_terminate_backend(pid)") == 1 })
		ana.next("connected {}") // so the phone reads what it missed
	}
	h.want("POST", "/v1/list", h.ioana, `{"items": [{"name": "a"}]}`, 200)
	ana.next(changedEvent("shopping_list_item"))
}

func TestLiveIsntReadyWithoutTheDatabase(t *testing.T) {
	t.Parallel()
	h := newHomes(t) // nothing listens
	h.refused("GET", "/v1/live", h.ana, "", 503, "unavailable")
}

func TestLiveLimitsTheStreamsOfOneUser(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	first := h.follow(h.ana)
	ioana := h.follow(h.ioana)
	for range 10 {
		h.follow(h.ana)
	}
	first.next("end")
	ioana.quiet()
	h.until("ten and one are open", func() bool { return h.hub.Open() == 11 })
}

// oneConn is a listener with a single connection.
type oneConn chan net.Conn

func (c oneConn) Accept() (net.Conn, error) {
	if conn, open := <-c; open {
		return conn, nil
	}
	return nil, net.ErrClosed
}
func (c oneConn) Close() error   { return nil }
func (c oneConn) Addr() net.Addr { return &net.TCPAddr{} }

// A phone that stops reading, as when it loses its signal, must not stay for ever.
func TestLiveEndsForAPhoneThatDoesntRead(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, func(a *api, _ *http.Server) { a.times.write = 200 * time.Millisecond })
	// A pipe has no buffers, so the server waits for the phone from the first byte on.
	phone, here := net.Pipe()
	defer phone.Close()
	listener := make(oneConn, 1)
	listener <- here
	defer close(listener)
	go (&http.Server{Handler: h.Config.Handler}).Serve(listener)
	fmt.Fprintf(phone, "GET /v1/live HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\n\r\n", h.ana)
	h.until("it is open", func() bool { return h.hub.Open() == 1 })
	h.until("it is closed", func() bool { return h.hub.Open() == 0 })
}

func TestLiveEndsAtShutdown(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, func(a *api, s *http.Server) { s.RegisterOnShutdown(a.live.Close) })
	ana, bogdan := h.follow(h.ana), h.follow(h.bogdan)
	ctx, cancel := context.WithTimeout(t.Context(), patience)
	defer cancel()
	if err := h.Config.Shutdown(ctx); err != nil {
		t.Errorf("shutdown: %v", err)
	}
	ana.next("end")
	bogdan.next("end")
}
