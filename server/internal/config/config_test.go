package config

import (
	"reflect"
	"strings"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

const (
	goodURL = "postgres://merinde:s3cret@db:5432/merinde"
	goodKey = "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="
)

func load(env map[string]string) (Config, error) {
	return Load(func(name string) string { return env[name] })
}

func TestDefaults(t *testing.T) {
	c, err := load(map[string]string{"MERINDE_DATABASE_URL": goodURL})
	if err != nil {
		t.Fatal(err)
	}
	want := Config{DatabaseURL: goodURL, Listen: "127.0.0.1:8080", AppleAudience: "app.merinde.ios", CertificateDir: "/certificates", AIKeys: map[ai.Provider]string{}}
	if !reflect.DeepEqual(c, want) {
		t.Errorf("got %+v, want %+v", c, want)
	}
}

func TestProblemsNameTheSettingAndNeverTheSecret(t *testing.T) {
	for name, c := range map[string]struct {
		env  map[string]string
		want string
	}{
		"no database":         {map[string]string{}, "MERINDE_DATABASE_URL is missing"},
		"not a URL":           {map[string]string{"MERINDE_DATABASE_URL": "host=db password=s3cret"}, "isn't a postgres:// address"},
		"bad escape":          {map[string]string{"MERINDE_DATABASE_URL": "postgres://merinde:s3cret%zz@db/merinde"}, "isn't a postgres:// address"},
		"no password":         {map[string]string{"MERINDE_DATABASE_URL": "postgres://merinde@db/merinde"}, "has no password"},
		"listen without port": {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_LISTEN": "localhost"}, "MERINDE_LISTEN"},
		"open sign-up":        {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_SIGN_UP": "open"}, "needs confirmation emails"},
		"unknown sign-up":     {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_SIGN_UP": "yes"}, "MERINDE_SIGN_UP must be"},
		"short master key":    {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_MASTER_KEY": "czNjcmV0"}, "MERINDE_MASTER_KEY must be 32 random bytes"},
		"admin without a key": {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_ADMIN_HOST": "admin.example.test"}, "MERINDE_ADMIN_HOST needs MERINDE_MASTER_KEY"},
		"admin with a port":   {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_MASTER_KEY": goodKey, "MERINDE_ADMIN_HOST": "localhost:8080"}, "must be a host name only"},
		"host with a scheme":  {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_HOST": "https://api.example.test"}, "MERINDE_HOST must be"},
		"an address as host":  {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_HOST": "203.0.113.1"}, "MERINDE_HOST must be"},
		"one name for both":   {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_MASTER_KEY": goodKey, "MERINDE_HOST": "a.example.test", "MERINDE_ADMIN_HOST": "A.example.test"}, "another name"},
		"a local admin name":  {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_MASTER_KEY": goodKey, "MERINDE_HOST": "a.example.test", "MERINDE_ADMIN_HOST": "admin"}, "MERINDE_ADMIN_HOST must be"},
		"fake AI elsewhere":   {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_FAKE_AI_URL": "http://ai.example.test"}, "on this computer"},
		"fake AI by a name":   {map[string]string{"MERINDE_DATABASE_URL": goodURL, "MERINDE_FAKE_AI_URL": "http://localhost:8090"}, "on this computer"},
	} {
		_, err := load(c.env)
		if err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: got %v, want a message with %q", name, err, c.want)
		}
		if err != nil && (strings.Contains(err.Error(), "s3cret") || strings.Contains(err.Error(), "czNjcmV0")) {
			t.Errorf("%s: the message contains the password: %v", name, err)
		}
	}
}

func TestAllProblemsAtOnce(t *testing.T) {
	_, err := load(map[string]string{"MERINDE_LISTEN": "x", "MERINDE_SIGN_UP": "maybe"})
	if got := len(strings.Split(err.Error(), "\n")); got != 3 {
		t.Errorf("got %d problems, want 3: %v", got, err)
	}
}

func TestAISettings(t *testing.T) {
	c, err := load(map[string]string{
		"MERINDE_DATABASE_URL": goodURL, "MERINDE_MASTER_KEY": goodKey, "MERINDE_ADMIN_HOST": "Admin.localhost",
		"MERINDE_ANTHROPIC_API_KEY": "made-up", "MERINDE_FAKE_AI_URL": "http://127.0.0.1:8090/",
	})
	if err != nil {
		t.Fatal(err)
	}
	if string(c.MasterKey) != "0123456789abcdef0123456789abcdef" || c.AdminHost != "admin.localhost" ||
		c.FakeAI != "http://127.0.0.1:8090" || !reflect.DeepEqual(c.AIKeys, map[ai.Provider]string{ai.Anthropic: "made-up"}) {
		t.Errorf("got %+v", c)
	}
}
