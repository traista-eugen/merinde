package db

import (
	"context"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
)

// The logins the program works with; the first migration makes them and says what they may do. Their passwords
// follow from the owner's, so there is one database password to keep, and a new one reaches them at the next
// start.
const (
	apiLogin     = "merinde_api"
	backendLogin = "merinde_backend"
)

var errBadURL = errors.New("db: the database address can't be read")

func loginPassword(ownerPassword, login string) (string, error) {
	if ownerPassword == "" {
		return "", errors.New("db: the database address has no password")
	}
	key, err := hkdf.Key(sha256.New, []byte(ownerPassword), nil, "merinde login "+login, 32)
	return hex.EncodeToString(key), err
}

// setUpLogins runs at every start: a dump of the database holds neither passwords nor the rights on the database
// itself, so after restoring one they have to be set again.
func setUpLogins(ctx context.Context, owner *pgx.Conn) error {
	// Only our logins may connect, and nobody may make temporary tables.
	name := pgx.Identifier{owner.Config().Database}.Sanitize()
	_, err := owner.PgConn().Exec(ctx, fmt.Sprintf(
		`revoke all on database %s from public; grant connect on database %s to %s, %s`,
		name, name, apiLogin, backendLogin)).ReadAll()
	if err != nil {
		return fmt.Errorf("set the rights on the database: %w", err)
	}
	for _, login := range []string{apiLogin, backendLogin} {
		password, err := loginPassword(owner.Config().Password, login)
		if err != nil {
			return err
		}
		verifier, err := scramVerifier(password)
		if err != nil {
			return err
		}
		// Nothing here needs quoting: the login is a constant, the verifier is base64, $ and :.
		if _, err := owner.Exec(ctx, fmt.Sprintf(`alter role %s password '%s'`, login, verifier)); err != nil {
			return fmt.Errorf("set the password of %s: %w", login, err)
		}
	}
	return nil
}

// scramVerifier is what Postgres stores for a password (RFC 5802). Sending this instead of the password keeps
// the password out of Postgres's log, whatever goes wrong.
func scramVerifier(password string) (string, error) {
	const iterations = 4096
	salt := make([]byte, 16)
	rand.Read(salt)
	salted, err := pbkdf2.Key(sha256.New, password, salt, iterations, sha256.Size)
	if err != nil {
		return "", err
	}
	mac := func(text string) []byte {
		h := hmac.New(sha256.New, salted)
		h.Write([]byte(text))
		return h.Sum(nil)
	}
	stored := sha256.Sum256(mac("Client Key"))
	b64 := base64.StdEncoding.EncodeToString
	return fmt.Sprintf("SCRAM-SHA-256$%d:%s$%s:%s", iterations, b64(salt), b64(stored[:]), b64(mac("Server Key"))), nil
}
