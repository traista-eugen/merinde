package config

import (
	"strings"
	"testing"
)

const goodURL = "postgres://merinde:s3cret@db:5432/merinde"

func load(env map[string]string) (Config, error) {
	return Load(func(name string) string { return env[name] })
}

func TestDefaults(t *testing.T) {
	c, err := load(map[string]string{"MERINDE_DATABASE_URL": goodURL})
	if err != nil {
		t.Fatal(err)
	}
	want := Config{DatabaseURL: goodURL, Listen: "127.0.0.1:8080", AppleAudience: "app.merinde.ios"}
	if c != want {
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
	} {
		_, err := load(c.env)
		if err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: got %v, want a message with %q", name, err, c.want)
		}
		if err != nil && strings.Contains(err.Error(), "s3cret") {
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
