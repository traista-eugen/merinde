// Package https gets the server's certificates from Let's Encrypt and renews them. Without a certificate for a
// name, connections to it fail; nothing is ever served without encryption but redirects.
package https

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/acme"
	"golang.org/x/crypto/acme/autocert"
)

const (
	// Let's Encrypt allows five failed tries an hour for a name, and each try of ours can count as two.
	afterFailure = 30 * time.Minute
	// Whether a name leads here is only our own question, so it may be asked often.
	afterMisled = 30 * time.Second
	checkEvery  = time.Hour
	checkPath   = "/.well-known/merinde-is-here"
)

// Names are the host names this server answers to.
type Names struct {
	names   []string
	manager *autocert.Manager
	log     *slog.Logger
	// secret is how the program recognises itself when it asks one of its names.
	secret string
	// Replaced in tests.
	lookup func(ctx context.Context, name string) ([]netip.Addr, error)
	dial   func(ctx context.Context, to netip.Addr) (net.Conn, error)

	mu    sync.Mutex
	state map[string]*Certificate
}

// Certificate is how things are with one name.
type Certificate struct {
	Name string `json:"name"`
	// Until is null while there is none.
	Until *time.Time `json:"until"`
	// Problem is a sentence for the person who runs the server, or "".
	Problem string `json:"problem"`
}

// New keeps the certificates in dir. directory is the address of the authority, "" for Let's Encrypt.
func New(names []string, dir, directory string, log *slog.Logger) *Names {
	n := &Names{
		names: names, log: log, secret: rand.Text(), state: map[string]*Certificate{},
		manager: &autocert.Manager{
			Prompt:     autocert.AcceptTOS, // docs/server.md says so
			Cache:      autocert.DirCache(dir),
			HostPolicy: autocert.HostWhitelist(names...),
			Client:     &acme.Client{DirectoryURL: directory, HTTPClient: &http.Client{Timeout: time.Minute}},
		},
		lookup: func(ctx context.Context, name string) ([]netip.Addr, error) {
			return net.DefaultResolver.LookupNetIP(ctx, "ip", name)
		},
		dial: func(ctx context.Context, to netip.Addr) (net.Conn, error) {
			return new(net.Dialer).DialContext(ctx, "tcp", netip.AddrPortFrom(to, 80).String())
		},
	}
	for _, name := range names {
		n.state[name] = &Certificate{Name: name, Problem: "waiting for its first certificate"}
	}
	return n
}

// TLSConfig is for the server on port 443. It also answers the authority's questions.
func (n *Names) TLSConfig() *tls.Config {
	c := n.manager.TLSConfig()
	c.GetCertificate = n.certificate
	c.MinVersion = tls.VersionTLS12
	return c
}

var errNoCertificate = errors.New("https: no certificate for this name")

// certificate never asks the authority: anyone can open a connection, and each one would cost a try.
func (n *Names) certificate(hello *tls.ClientHelloInfo) (*tls.Certificate, error) {
	if len(hello.SupportedProtos) == 1 && hello.SupportedProtos[0] == acme.ALPNProto {
		return n.manager.GetCertificate(hello)
	}
	name := strings.ToLower(strings.TrimSuffix(hello.ServerName, "."))
	n.mu.Lock()
	ready := n.state[name] != nil && n.state[name].Until != nil
	n.mu.Unlock()
	if !ready {
		return nil, errNoCertificate
	}
	return n.manager.GetCertificate(modern(name))
}

// modern asks for the one kind of certificate we use. For an old client the manager would order another kind.
func modern(name string) *tls.ClientHelloInfo {
	return &tls.ClientHelloInfo{ServerName: name, CipherSuites: []uint16{tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256}}
}

// Port80 answers the authority and sends everyone else to HTTPS. health is only for this computer.
func (n *Names) Port80(health http.Handler) http.Handler {
	return n.manager.HTTPHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		from, _ := netip.ParseAddrPort(r.RemoteAddr)
		host := strings.ToLower(r.Host)
		if name, _, err := net.SplitHostPort(host); err == nil {
			host = name
		}
		switch {
		case r.URL.Path == checkPath:
			io.WriteString(w, n.secret)
		case r.URL.Path == "/v1/health" && from.Addr().Unmap().IsLoopback():
			health.ServeHTTP(w, r)
		case r.Method != http.MethodGet && r.Method != http.MethodHead, !slices.Contains(n.names, host):
			// What was sent has been readable on the way already; a redirect would hide that.
			http.Error(w, "Use HTTPS", http.StatusBadRequest)
		default:
			http.Redirect(w, r, "https://"+host+r.URL.RequestURI(), http.StatusMovedPermanently)
		}
	}))
}

// Run gets a certificate for every name and watches that they are renewed, until ctx ends.
func (n *Names) Run(ctx context.Context) {
	var all sync.WaitGroup
	for _, name := range n.names {
		all.Go(func() {
			for {
				select {
				case <-time.After(n.look(ctx, name)):
				case <-ctx.Done():
					return
				}
			}
		})
	}
	all.Wait()
}

// look brings one name up to date and says when to look again.
func (n *Names) look(ctx context.Context, name string) time.Duration {
	if _, err := n.manager.Cache.Get(ctx, name); errors.Is(err, autocert.ErrCacheMiss) {
		// Before anyone else is asked: a wrong address would use up the tries that are allowed.
		if err := n.leadsHere(ctx, name); err != nil {
			n.set(name, nil, err.Error())
			return afterMisled
		}
	} else if err != nil {
		n.set(name, nil, "the folder for certificates can't be read: "+err.Error())
		return afterMisled
	}
	cert, err := n.manager.GetCertificate(modern(name))
	if err != nil {
		if ctx.Err() == nil {
			n.set(name, nil, "Let's Encrypt gave no certificate; next try in half an hour: "+err.Error())
		}
		return afterFailure
	}
	until := cert.Leaf.NotAfter
	problem := ""
	// The manager renews by itself in the last third.
	if left := time.Until(until); left < until.Sub(cert.Leaf.NotBefore)/4 {
		problem = "the certificate can't be renewed. Does the name still lead to this server?"
	}
	n.set(name, &until, problem)
	return checkEvery
}

func (n *Names) set(name string, until *time.Time, problem string) {
	n.mu.Lock()
	before := *n.state[name]
	n.state[name] = &Certificate{name, until, problem}
	n.mu.Unlock()
	switch {
	case problem != "" && problem != before.Problem:
		n.log.Warn("https", "name", name, "problem", problem)
	case problem == "" && (before.Until == nil || !before.Until.Equal(*until)):
		n.log.Info("https: ready", "name", name, "until", until.UTC())
	}
}

// Certificates is how things are, in the order of the names.
func (n *Names) Certificates() []Certificate {
	n.mu.Lock()
	defer n.mu.Unlock()
	list := make([]Certificate, len(n.names))
	for i, name := range n.names {
		list[i] = *n.state[name]
	}
	return list
}

// leadsHere asks every address of the name whether it is this program. The error is for the person who made the
// name.
func (n *Names) leadsHere(ctx context.Context, name string) error {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	addresses, err := n.lookup(ctx, name)
	if err != nil || len(addresses) == 0 {
		return errors.New("this name leads nowhere yet. Add it at your domain's provider; a new one can take a while to work")
	}
	for _, address := range addresses {
		if address = address.Unmap(); address.IsLoopback() {
			continue // from this computer's own list of names; says nothing about the others
		}
		client := http.Client{
			Transport: &http.Transport{
				DisableKeepAlives: true,
				DialContext:       func(ctx context.Context, _, _ string) (net.Conn, error) { return n.dial(ctx, address) },
			},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
			Timeout:       5 * time.Second,
		}
		r, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+name+checkPath, nil)
		if err != nil {
			return errors.New("this isn't a host name")
		}
		answer, err := client.Do(r)
		if err != nil {
			return fmt.Errorf("it leads to %s, where port 80 doesn't answer. Is that this server, and does your provider's firewall let ports 80 and 443 through?", address)
		}
		said, _ := io.ReadAll(io.LimitReader(answer.Body, 100))
		answer.Body.Close()
		if string(said) != n.secret {
			return fmt.Errorf("it leads to %s, which is another server", address)
		}
	}
	return nil
}

// ErrorLog is for http.Server.ErrorLog. The server's own messages have the visitor's address in them, and one for
// every robot that tries the port without a name.
type ErrorLog struct{ Log *slog.Logger }

var visitor = regexp.MustCompile(`(\[[0-9a-fA-F:.%\w]+\]|\d+\.\d+\.\d+\.\d+)(:\d+)?`)

func (e ErrorLog) Write(line []byte) (int, error) {
	text := string(line)
	switch {
	case strings.Contains(text, "TLS handshake error"):
	case strings.Contains(text, "panic serving"):
		e.Log.Error("http server", "message", "panic") // its value could hold anything
	default:
		e.Log.Warn("http server", "message", visitor.ReplaceAllString(text, "(address)"))
	}
	return len(line), nil
}
