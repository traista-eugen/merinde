package https

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io"
	"log"
	"log/slog"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/acme"
	"golang.org/x/crypto/acme/autocert"
)

const app, website = "api.example.test", "admin.example.test"

// newNames has an authority that counts how often it is asked, and refuses.
func newNames(t *testing.T) (*Names, *bytes.Buffer, *int) {
	t.Helper()
	asked := 0
	authority := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		asked++
		http.Error(w, `{"detail": "no"}`, http.StatusForbidden)
	}))
	t.Cleanup(authority.Close)
	out := &bytes.Buffer{}
	n := New([]string{app, website}, t.TempDir(), authority.URL, slog.New(slog.NewTextHandler(out, nil)))
	return n, out, &asked
}

// store puts a certificate where the manager looks for it.
func (n *Names) store(t *testing.T, dir, name string, from, until time.Time) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sheet := &x509.Certificate{SerialNumber: big.NewInt(1), DNSNames: []string{name}, NotBefore: from, NotAfter: until}
	der, err := x509.CreateCertificate(rand.Reader, sheet, sheet, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	text := append(pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: raw}), pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})...)
	if err := os.WriteFile(filepath.Join(dir, name), text, 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestPort80(t *testing.T) {
	n, _, _ := newNames(t)
	h := n.Port80(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, "healthy") }))
	for _, c := range []struct {
		method, host, path, from string
		status                   int
		want                     string // where to, or the answer
	}{
		{"GET", app, "/v1/me?a=b", "203.0.113.1:5", 301, "https://api.example.test/v1/me?a=b"},
		{"HEAD", "Admin.Example.test:80", "/", "203.0.113.1:5", 301, "https://admin.example.test/"},
		{"POST", app, "/v1/auth/sign-in", "203.0.113.1:5", 400, "Use HTTPS\n"},
		{"GET", "evil.example.test", "/", "203.0.113.1:5", 400, "Use HTTPS\n"},
		{"GET", "127.0.0.1", "/v1/health", "127.0.0.1:5", 200, "healthy"},
		{"GET", "127.0.0.1", "/v1/health", "[::ffff:127.0.0.1]:5", 200, "healthy"},
		{"GET", app, "/v1/health", "203.0.113.1:5", 301, "https://api.example.test/v1/health"},
		{"GET", app, "/.well-known/acme-challenge/unknown", "203.0.113.1:5", 404, ""},
		{"GET", app, checkPath, "203.0.113.1:5", 200, n.secret},
	} {
		r := httptest.NewRequest(c.method, "http://x"+c.path, nil)
		r.Host, r.RemoteAddr = c.host, c.from
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		got := w.Header().Get("Location")
		if got == "" {
			got = w.Body.String()
		}
		if w.Code != c.status || c.want != "" && got != c.want {
			t.Errorf("%s %s%s: %d %q, want %d %q", c.method, c.host, c.path, w.Code, got, c.status, c.want)
		}
	}
}

func TestLeadsHere(t *testing.T) {
	n, _, _ := newNames(t)
	here := httptest.NewServer(n.Port80(http.NotFoundHandler()))
	defer here.Close()
	elsewhere := httptest.NewServer(http.NotFoundHandler())
	defer elsewhere.Close()
	servers := map[string]string{"203.0.113.1": here.Listener.Addr().String(), "2001:db8::2": elsewhere.Listener.Addr().String()}
	n.dial = func(ctx context.Context, to netip.Addr) (net.Conn, error) {
		if server := servers[to.String()]; server != "" {
			return new(net.Dialer).DialContext(ctx, "tcp", server)
		}
		return nil, errors.New("connection refused")
	}
	for found, want := range map[string]string{
		"":                        "leads nowhere yet",
		"203.0.113.1":             "",
		"::ffff:203.0.113.1":      "",
		"203.0.113.1 2001:db8::2": "leads to 2001:db8::2, which is another server",
		"203.0.113.1 203.0.113.9": "leads to 203.0.113.9, where port 80 doesn't answer",
		"127.0.0.1":               "",
	} {
		n.lookup = func(context.Context, string) (list []netip.Addr, err error) {
			for _, a := range strings.Fields(found) {
				list = append(list, netip.MustParseAddr(a))
			}
			return list, nil
		}
		if err := n.leadsHere(t.Context(), app); want == "" && err != nil || want != "" && (err == nil || !strings.Contains(err.Error(), want)) {
			t.Errorf("%q: %v, want %q", found, err, want)
		}
	}
}

// Only the program's own look may cost a try with the authority, and only for a name that leads here.
func TestNobodyElseCostsATry(t *testing.T) {
	n, out, asked := newNames(t)
	n.lookup = func(context.Context, string) ([]netip.Addr, error) { return nil, errors.New("no such host") }
	for _, name := range []string{app, "evil.example.test", ""} {
		if _, err := n.certificate(&tls.ClientHelloInfo{ServerName: name}); err == nil {
			t.Errorf("%q got a certificate", name)
		}
	}
	if wait := n.look(t.Context(), app); wait != afterMisled || *asked != 0 {
		t.Errorf("a name that leads nowhere: again in %s, the authority was asked %d times", wait, *asked)
	}
	n.look(t.Context(), app)
	if got := strings.Count(out.String(), "leads nowhere"); got != 1 {
		t.Errorf("the same problem is in the log %d times: %s", got, out)
	}
	if c := n.Certificates(); len(c) != 2 || c[0].Name != app || c[0].Until != nil || !strings.Contains(c[0].Problem, "nowhere") {
		t.Errorf("state: %+v", c)
	}

	n.lookup = func(context.Context, string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("127.0.0.1")}, nil
	}
	if wait := n.look(t.Context(), app); wait != afterFailure || *asked == 0 {
		t.Errorf("a refusal: again in %s, asked %d times", wait, *asked)
	}
	before := *asked
	if _, err := n.certificate(&tls.ClientHelloInfo{ServerName: app}); err == nil || *asked != before {
		t.Errorf("a visitor after a refusal: %v, asked %d times more", err, *asked-before)
	}
}

func TestStoredCertificates(t *testing.T) {
	n, _, asked := newNames(t)
	dir := t.TempDir()
	n.manager.Cache = autocert.DirCache(dir)
	day := 24 * time.Hour
	n.store(t, dir, app, time.Now().Add(-10*day), time.Now().Add(80*day))
	if wait := n.look(t.Context(), app); wait != checkEvery {
		t.Errorf("again in %s: %+v", wait, n.Certificates()[0])
	}
	if c := n.Certificates()[0]; c.Until == nil || c.Problem != "" {
		t.Errorf("a good one: %+v", c)
	}
	got, err := n.certificate(&tls.ClientHelloInfo{ServerName: "API.example.test.", CipherSuites: []uint16{tls.TLS_RSA_WITH_AES_128_CBC_SHA}})
	if err != nil || got.Leaf.DNSNames[0] != app || *asked != 0 {
		t.Errorf("an old client: %v, the authority was asked %d times", err, *asked)
	}
	// While it is being renewed; the authority refuses.
	n.store(t, dir, website, time.Now().Add(-80*day), time.Now().Add(10*day))
	n.look(t.Context(), website)
	if c := n.Certificates()[1]; c.Until == nil || !strings.Contains(c.Problem, "can't be renewed") {
		t.Errorf("a late one: %+v", c)
	}
}

func TestTheAuthoritysQuestionGetsThrough(t *testing.T) {
	n, _, _ := newNames(t)
	if _, err := n.certificate(&tls.ClientHelloInfo{ServerName: app, SupportedProtos: []string{acme.ALPNProto}}); err == nil || errors.Is(err, errNoCertificate) {
		t.Errorf("got %v, want the manager's answer", err)
	}
}

func TestErrorLogHasNoAddresses(t *testing.T) {
	var out bytes.Buffer
	l := log.New(ErrorLog{slog.New(slog.NewTextHandler(&out, nil))}, "", 0)
	l.Print("http: TLS handshake error from 203.0.113.7:51111: EOF")
	if out.Len() != 0 {
		t.Errorf("a robot is in the log: %s", out.String())
	}
	l.Print("http: panic serving 203.0.113.7:51111: secret\ngoroutine 1")
	l.Print("http2: something from [2001:db8::7]:443 went wrong")
	if text := out.String(); strings.Contains(text, "203.0") || strings.Contains(text, "2001") || strings.Contains(text, "secret") || !strings.Contains(text, "went wrong") {
		t.Errorf("log: %s", text)
	}
}
