package auth

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"strings"
	"sync"
	"time"
)

var (
	// ErrAppleToken: this isn't a valid identity token for our app and this sign-in.
	ErrAppleToken = errors.New("auth: Apple identity token refused")
	// ErrAppleUnavailable: Apple's keys couldn't be read, so nothing can be said about the token.
	ErrAppleUnavailable = error(fault("auth: Apple's keys can't be read"))
)

const (
	appleIssuer  = "https://appleid.apple.com"
	appleKeysURL = "https://appleid.apple.com/auth/keys"
)

// appleIdentity is what a valid token says.
type appleIdentity struct {
	userID        string
	email         string // may be empty
	emailVerified bool
}

// apple checks identity tokens from Sign in with Apple. They are JWTs signed with RS256; no other algorithm is
// accepted, whatever the token says about itself.
type apple struct {
	audience string
	keysURL  string
	client   *http.Client
	now      func() time.Time

	mu      sync.Mutex
	keys    map[string]*rsa.PublicKey
	fetched time.Time // the last time that worked
	tried   time.Time
}

func newApple(audience string, now func() time.Time) *apple {
	return &apple{audience: audience, keysURL: appleKeysURL, client: &http.Client{Timeout: 5 * time.Second}, now: now}
}

func (a *apple) check(ctx context.Context, token, rawNonce string) (appleIdentity, error) {
	refuse := func(why string) (appleIdentity, error) {
		return appleIdentity{}, fmt.Errorf("%w: %s", ErrAppleToken, why)
	}
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return refuse("not a JWT")
	}
	var header struct {
		Alg  string          `json:"alg"`
		Kid  string          `json:"kid"`
		Crit json.RawMessage `json:"crit"`
	}
	if !decodePart(parts[0], &header) || header.Alg != "RS256" || header.Crit != nil {
		return refuse("header")
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return refuse("signature encoding")
	}
	key, err := a.key(ctx, header.Kid)
	if err != nil {
		return appleIdentity{}, err
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if rsa.VerifyPKCS1v15(key, crypto.SHA256, digest[:], signature) != nil {
		return refuse("signature")
	}

	var claims struct {
		Iss           string   `json:"iss"`
		Aud           string   `json:"aud"`
		Sub           string   `json:"sub"`
		Exp           int64    `json:"exp"`
		Iat           int64    `json:"iat"`
		Nonce         string   `json:"nonce"`
		Email         string   `json:"email"`
		EmailVerified flexBool `json:"email_verified"`
	}
	if !decodePart(parts[1], &claims) {
		return refuse("claims")
	}
	now := a.now()
	nonce := sha256.Sum256([]byte(rawNonce))
	switch {
	case claims.Iss != appleIssuer:
		return refuse("issuer")
	case claims.Aud != a.audience:
		return refuse("made for another app")
	case !now.Before(time.Unix(claims.Exp, 0)):
		return refuse("expired")
	case time.Unix(claims.Iat, 0).After(now.Add(5 * time.Minute)):
		return refuse("made in the future")
	case rawNonce == "" || claims.Nonce != hex.EncodeToString(nonce[:]):
		return refuse("nonce")
	case claims.Sub == "":
		return refuse("no user")
	}
	return appleIdentity{userID: claims.Sub, email: claims.Email, emailVerified: bool(claims.EmailVerified)}, nil
}

func decodePart(part string, into any) bool {
	raw, err := base64.RawURLEncoding.DecodeString(part)
	return err == nil && json.Unmarshal(raw, into) == nil
}

// flexBool: Apple sends email_verified as a boolean or as the text "true".
type flexBool bool

func (b *flexBool) UnmarshalJSON(raw []byte) error {
	*b = string(raw) == "true" || string(raw) == `"true"`
	return nil
}

// key returns Apple's key with this id. The keys are read once a day, and again when a token names one we don't
// know, but at most once a minute: anyone can send a token with a made-up id.
func (a *apple) key(ctx context.Context, id string) (*rsa.PublicKey, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	now := a.now()
	key := a.keys[id]
	if (key == nil || now.Sub(a.fetched) > 24*time.Hour) && now.Sub(a.tried) > time.Minute {
		a.tried = now
		// The keys are for everyone, so a caller who leaves doesn't stop this.
		if keys, err := a.fetch(context.WithoutCancel(ctx)); err == nil {
			a.keys, a.fetched = keys, now
			key = keys[id]
		} else if key == nil {
			return nil, fmt.Errorf("%w: %w", ErrAppleUnavailable, err)
		}
	}
	if key == nil {
		if a.fetched.Before(a.tried) || a.keys == nil {
			return nil, ErrAppleUnavailable // the last try failed
		}
		return nil, fmt.Errorf("%w: unknown key", ErrAppleToken)
	}
	return key, nil
}

func (a *apple) fetch(ctx context.Context) (map[string]*rsa.PublicKey, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, a.keysURL, nil)
	if err != nil {
		return nil, err
	}
	res, err := a.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, fault(fmt.Sprintf("status %d", res.StatusCode))
	}
	var set struct {
		Keys []struct {
			Kty string `json:"kty"`
			Kid string `json:"kid"`
			N   string `json:"n"`
			E   string `json:"e"`
		} `json:"keys"`
	}
	if err := json.NewDecoder(io.LimitReader(res.Body, 64<<10)).Decode(&set); err != nil {
		return nil, err
	}
	keys := map[string]*rsa.PublicKey{}
	for _, k := range set.Keys {
		n, errN := base64.RawURLEncoding.DecodeString(k.N)
		e, errE := base64.RawURLEncoding.DecodeString(k.E)
		exponent := new(big.Int).SetBytes(e)
		if k.Kty != "RSA" || k.Kid == "" || errN != nil || errE != nil || len(n) < 256 || !exponent.IsInt64() ||
			exponent.Int64() < 3 || exponent.Int64() > 1<<31-1 {
			continue
		}
		keys[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(exponent.Int64())}
	}
	if len(keys) == 0 {
		return nil, fault("no usable keys")
	}
	return keys, nil
}
