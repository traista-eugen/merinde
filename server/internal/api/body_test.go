package api

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// A body that doesn't get here whole says nothing about the request. As "invalid" the phone would give up on it.
func TestABodyThatDoesntArriveIsTemporary(t *testing.T) {
	t.Parallel()
	s := newServer(t)
	hasty := httptest.NewUnstartedServer(s.Config.Handler)
	hasty.Config.ReadTimeout = 300 * time.Millisecond
	hasty.Start()
	t.Cleanup(hasty.Close)

	const body = `{"email": "ana@example.test", "password": "x"}`
	for name, test := range map[string]struct {
		send string
		hang bool // instead of ending the connection
		want int
		code string
	}{
		"too slow":              {body[:20], true, 503, "unavailable"},
		"nothing at all":        {"", true, 503, "unavailable"},
		"cut off":               {body[:20], false, 503, "unavailable"},
		"all here, but no JSON": {strings.Repeat("{", len(body)), true, 400, "invalid_request"},
	} {
		conn, err := net.Dial("tcp", hasty.Listener.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		fmt.Fprintf(conn, "POST /v1/auth/sign-in HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s", len(body), test.send)
		if !test.hang {
			conn.(*net.TCPConn).CloseWrite()
		}
		conn.SetReadDeadline(time.Now().Add(10 * time.Second))
		res, err := http.ReadResponse(bufio.NewReader(conn), nil)
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		var answer struct{ Error struct{ Code string } }
		if err := json.NewDecoder(res.Body).Decode(&answer); err != nil || res.StatusCode != test.want || answer.Error.Code != test.code {
			t.Errorf("%s: %d %+v %v, want %d %s", name, res.StatusCode, answer, err, test.want, test.code)
		}
	}
	if log := s.log.String(); strings.Contains(log, "127.0.0.1") || strings.Contains(log, "ana@") {
		t.Errorf("the log has the network's error: %s", log)
	}
}
