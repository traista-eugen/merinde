// Package vault encrypts the few secrets the database holds: the AI providers' keys and the admins'
// authenticator secrets. The master key is only in the server's settings, so neither the database nor a backup of
// it gives them away.
package vault

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"strings"
)

// KeySize is the master key's: AES-256.
const KeySize = 32

// ErrUnreadable: another master key, another name, or changed bytes. It can't be told which.
var ErrUnreadable error = fault("vault: this can't be decrypted with the current MERINDE_MASTER_KEY")

type fault string

func (f fault) Error() string   { return string(f) }
func (f fault) LogText() string { return string(f) }

// ParseKey reads the master key as `openssl rand -base64 32` prints it. The error never quotes it.
func ParseKey(text string) ([]byte, error) {
	key, err := base64.StdEncoding.Strict().DecodeString(strings.TrimSpace(text))
	if err != nil || len(key) != KeySize {
		return nil, errors.New("must be 32 random bytes in base64: make one with `openssl rand -base64 32`")
	}
	for _, b := range key[1:] {
		if b != key[0] {
			return key, nil
		}
	}
	return nil, errors.New("must be random, not one repeated byte")
}

// Vault encrypts and decrypts with one master key.
type Vault struct{ aead cipher.AEAD }

// New needs a key from ParseKey.
func New(key []byte) (*Vault, error) {
	if len(key) != KeySize {
		return nil, errors.New("vault: the master key must have 32 bytes")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	return &Vault{aead}, err
}

// Seal encrypts a secret under its name, with a new nonce each time: nonce, ciphertext and tag. It opens only
// under the same name, so a stored secret can't be put in another one's place.
func (v *Vault) Seal(name, secret string) []byte {
	nonce := make([]byte, v.aead.NonceSize())
	rand.Read(nonce) // never fails
	return v.aead.Seal(nonce, nonce, []byte(secret), []byte(name))
}

// Open is the reverse of Seal.
func (v *Vault) Open(name string, sealed []byte) (string, error) {
	n := v.aead.NonceSize()
	if len(sealed) < n {
		return "", ErrUnreadable
	}
	secret, err := v.aead.Open(nil, sealed[:n], sealed[n:], []byte(name))
	if err != nil {
		return "", ErrUnreadable
	}
	return string(secret), nil
}
