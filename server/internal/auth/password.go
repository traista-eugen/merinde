package auth

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"runtime/debug"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/argon2"
	"golang.org/x/text/unicode/norm"
)

// ErrBusy: too many passwords are being checked right now.
var ErrBusy error = fault("auth: busy")

// argon says how much work one password costs.
type argon struct {
	memoryKiB uint32
	passes    uint32
	keyLen    uint32
}

// For a server with 1 to 2 GB: above OWASP's minimum (19 MiB, 2 passes). Two at once use 64 MiB. Go keeps
// what earlier ones used until it collects garbage, which GOMEMLIMIT (set in the image) makes it do in time.
var defaultArgon = argon{memoryKiB: 32 * 1024, passes: 3, keyLen: 32}

const (
	hashesAtOnce  = 2
	hashesWaiting = 20 // about a second's work
)

// passwords hashes and checks, a few at a time: each one takes real memory and CPU, and strangers can ask for it.
type passwords struct {
	argon argon
	slots chan struct{}
	queue chan struct{} // whoever has a slot or waits for one
	wait  time.Duration
	// decoy is checked when there is no account or no password, so that takes as long as a wrong password. Its
	// key is random, so no password fits.
	decoy string
}

func newPasswords(a argon) *passwords {
	key := make([]byte, a.keyLen)
	rand.Read(key)
	return &passwords{
		argon: a,
		slots: make(chan struct{}, hashesAtOnce),
		queue: make(chan struct{}, hashesAtOnce+hashesWaiting),
		wait:  5 * time.Second,
		decoy: a.format(newSalt(), key),
	}
}

func (p *passwords) slot(ctx context.Context) (release func(), err error) {
	select {
	case p.queue <- struct{}{}:
	default:
		return nil, ErrBusy
	}
	defer func() {
		if err != nil {
			<-p.queue
		}
	}()
	timer := time.NewTimer(p.wait)
	defer timer.Stop()
	select {
	case p.slots <- struct{}{}:
		return func() {
			<-p.slots
			<-p.queue
			if len(p.slots) == 0 {
				// Go would keep the memory of the last passwords for minutes, more than all the rest takes.
				debug.FreeOSMemory()
			}
		}, nil
	case <-timer.C:
		return nil, ErrBusy
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func (p *passwords) hash(ctx context.Context, password string) (string, error) {
	release, err := p.slot(ctx)
	if err != nil {
		return "", err
	}
	defer release()
	return p.argon.hash(password), nil
}

// matches does the same work whether or not there is a hash to compare with.
func (p *passwords) matches(ctx context.Context, password string, hash *string) (bool, error) {
	release, err := p.slot(ctx)
	if err != nil {
		return false, err
	}
	defer release()
	if hash == nil {
		_, err := verify(password, p.decoy)
		return false, err
	}
	return verify(password, *hash)
}

// normal makes "ă" typed as one character and as "a" with an accent the same password.
func normal(password string) []byte { return norm.NFC.Bytes([]byte(password)) }

func (a argon) hash(password string) string {
	salt := newSalt()
	return a.format(salt, argon2.IDKey(normal(password), salt, a.passes, a.memoryKiB, 1, a.keyLen))
}

func newSalt() []byte {
	salt := make([]byte, 16)
	rand.Read(salt)
	return salt
}

func (a argon) format(salt, key []byte) string {
	b64 := base64.RawStdEncoding.EncodeToString
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=1$%s$%s", argon2.Version, a.memoryKiB, a.passes, b64(salt), b64(key))
}

// verify works with the parameters in the hash, so they can be raised for new passwords.
func verify(password, hash string) (bool, error) {
	bad := errors.New("auth: a stored password hash can't be read")
	parts := strings.Split(hash, "$")
	if len(parts) != 6 || parts[1] != "argon2id" || parts[2] != fmt.Sprintf("v=%d", argon2.Version) {
		return false, bad
	}
	var a argon
	if n, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=1", &a.memoryKiB, &a.passes); n != 2 || err != nil || a.passes < 1 {
		return false, bad
	}
	salt, err := base64.RawStdEncoding.DecodeString(parts[4])
	if err != nil {
		return false, bad
	}
	want, err := base64.RawStdEncoding.DecodeString(parts[5])
	if err != nil || len(want) < 16 {
		return false, bad
	}
	got := argon2.IDKey(normal(password), salt, a.passes, a.memoryKiB, 1, uint32(len(want)))
	return subtle.ConstantTimeCompare(got, want) == 1, nil
}

const (
	minPasswordLength = 8 // characters; the app's SignInForm.minimumPasswordLength
	maxPasswordBytes  = 1024
)

var ErrBadPassword = fmt.Errorf("a password has at least %d characters, and at most %d bytes", minPasswordLength, maxPasswordBytes)

func checkNewPassword(password string) error {
	if !utf8.ValidString(password) || utf8.RuneCountInString(password) < minPasswordLength || len(password) > maxPasswordBytes {
		return ErrBadPassword
	}
	return nil
}
