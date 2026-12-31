package main

import (
	"bytes"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/https"
	"github.com/traista-eugen/merinde/server/internal/photos"
)

func TestHealthSaysWhatIsWrong(t *testing.T) {
	log := slog.New(slog.DiscardHandler)
	names := https.New([]string{"api.example.test"}, t.TempDir(), "https://127.0.0.1:1/", log)
	for status, want := range map[int]string{
		200: "program: running\nhttps://api.example.test: PROBLEM: waiting for its first certificate\n",
		503: "its database doesn't answer",
	} {
		api := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(status) })
		s := httptest.NewServer(healthFor(api, names))
		defer s.Close()
		var out bytes.Buffer
		err := health(t.Context(), config.Config{Listen: strings.TrimPrefix(s.URL, "http://")}, &out)
		if status == 200 && (err != nil || out.String() != want) || status != 200 && (err == nil || !strings.Contains(err.Error(), want)) {
			t.Errorf("%d: %q, %v", status, out.String(), err)
		}
	}
}

func TestNewestBackup(t *testing.T) {
	log := slog.New(slog.DiscardHandler)
	dir := t.TempDir()
	if got := newestBackup(dir, log); got != nil {
		t.Errorf("no backup: %v", got)
	}
	if got := newestBackup(filepath.Join(dir, "missing"), log); got != nil {
		t.Errorf("no folder: %v", got)
	}
	at := time.Date(2026, 12, 27, 3, 15, 0, 0, time.UTC)
	for name, c := range map[string]struct {
		text string
		at   time.Time
	}{
		"merinde-1.tar.age":      {"x", at.Add(-time.Hour)},
		"merinde-2.tar.age":      {"x", at},
		"merinde-3.tar.age":      {"", at.Add(time.Hour)},
		"merinde-4.tar.age.part": {"x", at.Add(time.Hour)},
		"notes.txt":              {"x", at.Add(time.Hour)},
	} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(c.text), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(path, c.at, c.at); err != nil {
			t.Fatal(err)
		}
	}
	if got := newestBackup(dir, log); got == nil || !got.Equal(at) {
		t.Errorf("got %v, want %v", got, at)
	}
}

func TestInUse(t *testing.T) {
	if err := inUse(""); err != nil {
		t.Errorf("in development: %v", err)
	}
	dir := t.TempDir()
	mark := filepath.Join(dir, "unused")
	if err := os.WriteFile(mark, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := inUse(dir); err != nil {
			t.Error(err)
		}
		if _, err := os.Stat(mark); !os.IsNotExist(err) {
			t.Errorf("the mark is still there: %v", err)
		}
	}
	// Something that can't be removed: it must not go on as if it were.
	if err := os.MkdirAll(filepath.Join(mark, "x"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := inUse(dir); err == nil {
		t.Error("no error for a mark that stays")
	}
}

func TestTheDiskIsNearlyFull(t *testing.T) {
	pictures := photos.New(t.TempDir())
	state := serverState(nil, "", pictures, slog.New(slog.DiscardHandler))
	for free, noPhotos := range map[uint64]bool{photos.MinFree: false, photos.MinFree - 1: true} {
		pictures.Free = func() (uint64, error) { return free, nil }
		if got := state().Disk; got == nil || got.Free != free || got.NoPhotos != noPhotos {
			t.Errorf("%d free: %+v", free, got)
		}
	}
	pictures.Free = func() (uint64, error) { return 0, os.ErrPermission }
	if got := state().Disk; got != nil {
		t.Errorf("not known: %+v", got)
	}
}

func TestPutAside(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"aside-1.tar.age", "aside-2.tar.age", "aside-2.unconfirmed", "merinde-3.tar.age"} {
		if err := os.WriteFile(filepath.Join(dir, name), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if got := putAside(dir); len(got) != 1 || got[0] != "aside-2.tar.age" {
		t.Errorf("got %v", got)
	}
}
