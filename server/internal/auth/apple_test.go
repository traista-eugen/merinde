package auth

import (
	"context"
	"crypto"
	"crypto/hmac"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"maps"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const testNonce = "0123456789ABCDEFGHIJKLMNOPQRSTUV"

// fakeApple serves its own keys and signs tokens with them. Nothing here talks to Apple.
type fakeApple struct {
	*httptest.Server
	keys   map[string]*rsa.PrivateKey
	reads  atomic.Int32
	broken atomic.Bool
}

func newFakeApple(t *testing.T, ids ...string) *fakeApple {
	f := &fakeApple{keys: map[string]*rsa.PrivateKey{}}
	for _, id := range ids {
		f.add(t, id)
	}
	f.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.reads.Add(1)
		if f.broken.Load() {
			http.Error(w, "down", http.StatusBadGateway)
			return
		}
		var keys []map[string]string
		for id, k := range f.keys {
			keys = append(keys, map[string]string{"kty": "RSA", "use": "sig", "alg": "RS256", "kid": id,
				"n": b64(k.N.Bytes()), "e": b64(big.NewInt(int64(k.E)).Bytes())})
		}
		json.NewEncoder(w).Encode(map[string]any{"keys": keys})
	}))
	t.Cleanup(f.Close)
	return f
}

func (f *fakeApple) add(t *testing.T, id string) {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	f.keys[id] = k
}

func b64(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

func unsigned(header, claims map[string]any) string {
	h, _ := json.Marshal(header)
	c, _ := json.Marshal(claims)
	return b64(h) + "." + b64(c)
}

func (f *fakeApple) sign(id string, claims map[string]any) string {
	text := unsigned(map[string]any{"alg": "RS256", "kid": id}, claims)
	digest := sha256.Sum256([]byte(text))
	signature, err := rsa.SignPKCS1v15(nil, f.keys[id], crypto.SHA256, digest[:])
	if err != nil {
		panic(err)
	}
	return text + "." + b64(signature)
}

func appleClaims(now time.Time, change map[string]any) map[string]any {
	nonce := sha256.Sum256([]byte(testNonce))
	claims := map[string]any{
		"iss": "https://appleid.apple.com", "aud": "app.merinde.ios", "sub": "001.made-up",
		"iat": now.Unix(), "exp": now.Add(10 * time.Minute).Unix(), "nonce": hex.EncodeToString(nonce[:]),
		"nonce_supported": true, "email": "ana@example.test", "email_verified": true,
	}
	maps.Copy(claims, change)
	return claims
}

func (f *fakeApple) verifier(now *time.Time) *apple {
	a := newApple("app.merinde.ios", func() time.Time { return *now })
	a.keysURL = f.URL
	return a
}

func TestAppleToken(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	f := newFakeApple(t, "k1", "k2")
	a := f.verifier(&now)
	for _, key := range []string{"k1", "k2"} {
		got, err := a.check(context.Background(), f.sign(key, appleClaims(now, nil)), testNonce)
		if want := (appleIdentity{"001.made-up", "ana@example.test", true}); got != want || err != nil {
			t.Errorf("%s: %+v, %v", key, got, err)
		}
	}
	for value, want := range map[any]bool{"true": true, "false": false, false: false, nil: false, 1: false} {
		got, err := a.check(context.Background(), f.sign("k1", appleClaims(now, map[string]any{"email_verified": value})), testNonce)
		if got.emailVerified != want || err != nil {
			t.Errorf("email_verified %v: %v, %v", value, got.emailVerified, err)
		}
	}
	if f.reads.Load() != 1 {
		t.Errorf("read the keys %d times, want once", f.reads.Load())
	}
}

func TestAppleTokenRefused(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	f := newFakeApple(t, "k1")
	stranger := newFakeApple(t, "k1")
	a := f.verifier(&now)
	good := f.sign("k1", appleClaims(now, nil))
	parts := strings.Split(good, ".")
	with := func(change map[string]any) string { return f.sign("k1", appleClaims(now, change)) }

	// A classic: the public key used as the secret of an HMAC.
	confused := unsigned(map[string]any{"alg": "HS256", "kid": "k1"}, appleClaims(now, nil))
	mac := hmac.New(sha256.New, f.keys["k1"].N.Bytes())
	mac.Write([]byte(confused))

	critical := unsigned(map[string]any{"alg": "RS256", "kid": "k1", "crit": []string{"exp"}}, appleClaims(now, nil))
	digest := sha256.Sum256([]byte(critical))
	criticalSignature, _ := rsa.SignPKCS1v15(nil, f.keys["k1"], crypto.SHA256, digest[:])

	otherClaims := strings.Split(with(map[string]any{"sub": "002.someone-else"}), ".")[1]

	for name, c := range map[string]struct{ token, nonce string }{
		"signed by someone else": {stranger.sign("k1", appleClaims(now, nil)), testNonce},
		"unknown key":            {strings.Replace(good, parts[0], b64([]byte(`{"alg":"RS256","kid":"zz"}`)), 1), testNonce},
		"claims swapped":         {parts[0] + "." + otherClaims + "." + parts[2], testNonce},
		"no signature":           {parts[0] + "." + parts[1] + ".", testNonce},
		"alg none":               {unsigned(map[string]any{"alg": "none", "kid": "k1"}, appleClaims(now, nil)) + ".", testNonce},
		"alg HS256":              {confused + "." + b64(mac.Sum(nil)), testNonce},
		"critical header":        {critical + "." + b64(criticalSignature), testNonce},
		"another issuer":         {with(map[string]any{"iss": "https://example.test"}), testNonce},
		"another app":            {with(map[string]any{"aud": "test.example.other"}), testNonce},
		"several apps":           {with(map[string]any{"aud": []string{"app.merinde.ios", "x"}}), testNonce},
		"expired":                {with(map[string]any{"exp": now.Unix()}), testNonce},
		"no expiry":              {with(map[string]any{"exp": nil}), testNonce},
		"from the future":        {with(map[string]any{"iat": now.Add(time.Hour).Unix()}), testNonce},
		"another nonce":          {good, "another"},
		"the hash as nonce":      {good, appleClaims(now, nil)["nonce"].(string)},
		"no nonce in the token":  {with(map[string]any{"nonce": nil}), testNonce},
		"no nonce anywhere":      {with(map[string]any{"nonce": nil}), ""},
		"no user":                {with(map[string]any{"sub": ""}), testNonce},
		"not a JWT":              {"hello", testNonce},
		"three empty parts":      {"..", testNonce},
		"four parts":             {good + ".x", testNonce},
	} {
		if got, err := a.check(context.Background(), c.token, c.nonce); !errors.Is(err, ErrAppleToken) || got.userID != "" {
			t.Errorf("%s: got %+v, %v", name, got, err)
		}
	}
}

func TestAppleKeysAreCached(t *testing.T) {
	ctx := context.Background()
	now := time.Unix(1_800_000_000, 0)
	f := newFakeApple(t, "k1")
	a := f.verifier(&now)
	check := func(key string, want error, reads int32) {
		t.Helper()
		if _, err := a.check(ctx, f.sign(key, appleClaims(now, nil)), testNonce); !errors.Is(err, want) {
			t.Errorf("got %v, want %v", err, want)
		}
		if f.reads.Load() != reads {
			t.Errorf("%d reads of the keys, want %d", f.reads.Load(), reads)
		}
	}
	check("k1", nil, 1)
	f.add(t, "k2")
	check("k2", ErrAppleToken, 1) // at most one read a minute
	now = now.Add(2 * time.Minute)
	check("k2", nil, 2) // a new key is found
	now = now.Add(25 * time.Hour)
	check("k1", nil, 3) // read again after a day
	now = now.Add(25 * time.Hour)
	f.broken.Store(true)
	check("k1", nil, 4) // Apple is down: the keys we have still work
	f.add(t, "k3")
	now = now.Add(2 * time.Minute)
	check("k3", ErrAppleUnavailable, 5) // and an unknown one isn't called wrong
	check("k3", ErrAppleUnavailable, 5)
	f.broken.Store(false)
	now = now.Add(2 * time.Minute)
	check("k3", nil, 6)
}

func TestAppleDownAtFirst(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	f := newFakeApple(t, "k1")
	f.broken.Store(true)
	a := f.verifier(&now)
	for range 2 {
		if _, err := a.check(context.Background(), f.sign("k1", appleClaims(now, nil)), testNonce); !errors.Is(err, ErrAppleUnavailable) {
			t.Errorf("got %v", err)
		}
	}
	// A caller who left doesn't keep the others from getting the keys.
	f.broken.Store(false)
	now = now.Add(2 * time.Minute)
	gone, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := a.check(gone, f.sign("k1", appleClaims(now, nil)), testNonce); err != nil {
		t.Error(err)
	}
}

func TestWeakAppleKeysAreIgnored(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"keys":[{"kty":"RSA","kid":"k1","n":"` + b64(make([]byte, 128)) + `","e":"AQAB"},{"kty":"EC","kid":"k2"}]}`))
	}))
	defer s.Close()
	a := newApple("app.merinde.ios", func() time.Time { return now })
	a.keysURL = s.URL
	if _, err := a.key(context.Background(), "k1"); !errors.Is(err, ErrAppleUnavailable) {
		t.Errorf("got %v", err)
	}
}
