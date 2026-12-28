package auth

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/subtle"
	"encoding/base32"
	"encoding/binary"
	"fmt"
	"net/url"
	"strings"
	"time"
)

// Codes of an authenticator app (RFC 6238): six digits from a shared secret and the time, new every 30 seconds.
// SHA-1 is what every such app knows, and as an HMAC it is sound.

const codeTime = 30 // seconds

func newSecret() string {
	raw := make([]byte, 20) // as long as the hash, which the RFC asks for
	rand.Read(raw)
	return base32.StdEncoding.EncodeToString(raw)
}

// codeAt is the code of one 30-second step.
func codeAt(secret string, step int64) (string, error) {
	key, err := base32.StdEncoding.DecodeString(secret)
	if err != nil {
		return "", fault("auth: a stored authenticator secret isn't base32")
	}
	mac := hmac.New(sha1.New, key)
	binary.Write(mac, binary.BigEndian, step)
	sum := mac.Sum(nil)
	at := sum[len(sum)-1] & 0xf
	number := binary.BigEndian.Uint32(sum[at:]) & 0x7fffffff
	return fmt.Sprintf("%06d", number%1_000_000), nil
}

// stepOf finds the step a code belongs to: the current one, or one before or after for a clock that is a bit off.
func stepOf(secret, code string, now time.Time) (step int64, ok bool, err error) {
	code = strings.Join(strings.Fields(code), "") // apps show "123 456"
	current := now.Unix() / codeTime
	for at := current - 1; at <= current+1; at++ {
		want, err := codeAt(secret, at)
		if err != nil {
			return 0, false, err
		}
		if subtle.ConstantTimeCompare([]byte(code), []byte(want)) == 1 {
			step, ok = at, true
		}
	}
	return step, ok, nil
}

// SetupAddress is what the QR code says.
func SetupAddress(email, secret string) string {
	return (&url.URL{
		Scheme: "otpauth", Host: "totp", Path: "/Merinde admin:" + email,
		RawQuery: "secret=" + secret + "&issuer=" + url.PathEscape("Merinde admin"),
	}).String()
}
