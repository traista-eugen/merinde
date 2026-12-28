package vault

import (
	"bytes"
	"encoding/base64"
	"errors"
	"strings"
	"testing"
)

func newVault(t *testing.T, first byte) *Vault {
	t.Helper()
	key := bytes.Repeat([]byte{7}, KeySize)
	key[0] = first
	v, err := New(key)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestSealAndOpen(t *testing.T) {
	v := newVault(t, 1)
	const secret = "sk-made-up-0123456789"
	a, b := v.Seal("ai key anthropic", secret), v.Seal("ai key anthropic", secret)
	if bytes.Equal(a[:12], b[:12]) || bytes.Equal(a, b) {
		t.Error("the same nonce twice")
	}
	if bytes.Contains(a, []byte(secret)) || len(a) != len(secret)+28 {
		t.Errorf("sealed: %q", a)
	}
	if got, err := v.Open("ai key anthropic", a); err != nil || got != secret {
		t.Errorf("open: %q, %v", got, err)
	}

	changed := bytes.Clone(a)
	changed[len(changed)-1] ^= 1
	for what, open := range map[string]func() (string, error){
		"another name":  func() (string, error) { return v.Open("ai key openai", a) },
		"another key":   func() (string, error) { return newVault(t, 2).Open("ai key anthropic", a) },
		"a changed bit": func() (string, error) { return v.Open("ai key anthropic", changed) },
		"cut off":       func() (string, error) { return v.Open("ai key anthropic", a[:5]) },
		"nothing":       func() (string, error) { return v.Open("ai key anthropic", nil) },
	} {
		if got, err := open(); !errors.Is(err, ErrUnreadable) || got != "" {
			t.Errorf("%s: got %q, %v", what, got, err)
		}
	}
}

func TestParseKey(t *testing.T) {
	good := base64.StdEncoding.EncodeToString([]byte("0123456789abcdef0123456789abcdef"))
	if key, err := ParseKey(" " + good + "\n"); err != nil || len(key) != KeySize {
		t.Errorf("a good key: %v", err)
	}
	for what, text := range map[string]string{
		"short":    base64.StdEncoding.EncodeToString([]byte("0123456789abcdef")),
		"long":     base64.StdEncoding.EncodeToString([]byte("0123456789abcdef0123456789abcdef0")),
		"no code":  "correct horse battery staple!!",
		"repeated": base64.StdEncoding.EncodeToString(make([]byte, KeySize)),
		"nothing":  "",
	} {
		_, err := ParseKey(text)
		if err == nil {
			t.Errorf("%s: taken", what)
		} else if text != "" && strings.Contains(err.Error(), text) {
			t.Errorf("%s: the message has the key", what)
		}
	}
	if _, err := New([]byte("short")); err == nil {
		t.Error("New takes a short key")
	}
}
