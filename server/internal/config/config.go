// Package config reads the settings from environment variables and refuses to start with bad ones.
package config

import (
	"errors"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"regexp"
	"strings"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

var publicName = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$`)

type Config struct {
	// DatabaseURL logs in as the owner of the database. Used for migrations only: the program derives the
	// logins it works with from it (see internal/db/roles.go).
	DatabaseURL string
	Listen      string
	// Host is the name the app reaches this server under. With it the program does HTTPS itself, on port 443,
	// and Listen isn't used. "" is for development.
	Host string
	// CertificateDir is where it keeps its certificates, and ACMEDirectory who gives them out ("": Let's Encrypt).
	CertificateDir, ACMEDirectory string
	// BackupDir is where the backups are, to show their age on the admin website. "" shows nothing.
	BackupDir string
	// StateDir has the mark that server/deploy/merinde leaves while nobody can have used this database yet.
	// The program removes it before it answers for the first time. "" is for development.
	StateDir string
	// PhotoDir is where the photos are. "" turns them off.
	PhotoDir string
	// AppleAudience is the app Apple's identity tokens must be made for: the iOS app's bundle ID.
	AppleAudience string

	// MasterKey encrypts what the admin website saves. Nil: none is set, and nothing may be saved.
	MasterKey []byte
	// AdminHost is the host name of the admin website, without a port. "" turns the website off.
	AdminHost string
	// AIKeys are used for a provider without a key from the admin website.
	AIKeys map[ai.Provider]string
	// FakeAI is a made-up provider on this computer that gets every AI request, for trying things out.
	FakeAI string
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

		Host:           strings.ToLower(setting("MERINDE_HOST", "")),
		CertificateDir: setting("MERINDE_CERTIFICATES", "/certificates"),
		ACMEDirectory:  setting("MERINDE_ACME_URL", ""),
		BackupDir:      setting("MERINDE_BACKUPS", ""),
		StateDir:       setting("MERINDE_STATE", ""),
		PhotoDir:       setting("MERINDE_PHOTOS", ""),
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

	var err error
	if key := setting("MERINDE_MASTER_KEY", ""); key != "" {
		if c.MasterKey, err = vault.ParseKey(key); err != nil {
			problem("MERINDE_MASTER_KEY %w", err)
		}
	}
	if c.AdminHost = strings.ToLower(setting("MERINDE_ADMIN_HOST", "")); c.AdminHost != "" {
		if strings.ContainsAny(c.AdminHost, ":/@ ") || strings.HasPrefix(c.AdminHost, ".") {
			problem("MERINDE_ADMIN_HOST must be a host name only, such as admin.example.org")
		}
		if setting("MERINDE_MASTER_KEY", "") == "" {
			problem("MERINDE_ADMIN_HOST needs MERINDE_MASTER_KEY: 32 random bytes in base64 that encrypt what the website saves")
		}
	}
	if c.Host != "" {
		// Nobody gives out a certificate for anything else.
		if !publicName.MatchString(c.Host) {
			problem("MERINDE_HOST must be a full host name only, such as api.example.org")
		}
		if c.AdminHost != "" && !publicName.MatchString(c.AdminHost) {
			problem("MERINDE_ADMIN_HOST must be a full host name only, such as admin.example.org")
		}
		if c.AdminHost == c.Host {
			problem("MERINDE_ADMIN_HOST must be another name than MERINDE_HOST")
		}
		if c.ACMEDirectory != "" && !strings.HasPrefix(c.ACMEDirectory, "https://") {
			problem("MERINDE_ACME_URL must be an https:// address")
		}
	}
	c.AIKeys = map[ai.Provider]string{}
	for provider, info := range ai.Catalogue {
		if key := setting(info.Setting, ""); key != "" {
			c.AIKeys[provider] = key
		}
	}
	if c.FakeAI = strings.TrimSuffix(setting("MERINDE_FAKE_AI_URL", ""), "/"); c.FakeAI != "" && !isHere(c.FakeAI) {
		problem("MERINDE_FAKE_AI_URL must be an http:// address on this computer, such as http://127.0.0.1:8090")
	}

	return c, errors.Join(problems...)
}

// isHere: only a loopback address, written as a number, so no name can lead the providers' keys elsewhere.
func isHere(address string) bool {
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "http" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return false
	}
	ip, err := netip.ParseAddr(u.Hostname())
	return err == nil && ip.IsLoopback()
}
