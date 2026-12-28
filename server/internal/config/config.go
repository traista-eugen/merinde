// Package config reads the settings from environment variables and refuses to start with bad ones.
package config

import (
	"errors"
	"fmt"
	"net"
	"net/url"
	"strings"
)

type Config struct {
	// DatabaseURL logs in as the owner of the database. Used for migrations only: the program derives the
	// logins it works with from it (see internal/db/roles.go).
	DatabaseURL string
	Listen      string
	// AppleAudience is the app Apple's identity tokens must be made for: the iOS app's bundle ID.
	AppleAudience string
}

// Load reads and checks every setting, and reports all problems at once. Messages never contain a value that
// could be a secret.
func Load(getenv func(string) string) (Config, error) {
	setting := func(name, fallback string) string {
		if value := strings.TrimSpace(getenv(name)); value != "" {
			return value
		}
		return fallback
	}
	var problems []error
	problem := func(format string, args ...any) { problems = append(problems, fmt.Errorf(format, args...)) }

	c := Config{
		DatabaseURL:   setting("MERINDE_DATABASE_URL", ""),
		Listen:        setting("MERINDE_LISTEN", "127.0.0.1:8080"),
		AppleAudience: setting("MERINDE_APPLE_AUDIENCE", "app.merinde.ios"),
	}

	if c.DatabaseURL == "" {
		problem("MERINDE_DATABASE_URL is missing: the owner's address, postgres://merinde:PASSWORD@HOST:5432/merinde")
	} else if u, err := url.Parse(c.DatabaseURL); err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") || u.Host == "" {
		problem("MERINDE_DATABASE_URL isn't a postgres:// address (special characters in the password must be percent-encoded)")
	} else if password, _ := u.User.Password(); password == "" {
		problem("MERINDE_DATABASE_URL has no password in it")
	}

	if _, port, err := net.SplitHostPort(c.Listen); err != nil || port == "" {
		problem("MERINDE_LISTEN must be an address and a port, such as 127.0.0.1:8080 or :8080")
	}

	switch setting("MERINDE_SIGN_UP", "closed") {
	case "closed":
	case "open":
		// Without a confirmation email anyone could make an account for someone else's address, and share it
		// with them once they use Sign in with Apple.
		problem("MERINDE_SIGN_UP=open needs confirmation emails, and this version can't send any yet (#52); " +
			"leave it closed and add people with: merinde user add <email>")
	default:
		problem("MERINDE_SIGN_UP must be closed or open")
	}

	return c, errors.Join(problems...)
}
