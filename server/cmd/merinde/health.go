package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/traista-eugen/merinde/server/internal/admin"
	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/https"
	"github.com/traista-eugen/merinde/server/internal/photos"
)

// report is what a running program says about itself, only to this computer.
type report struct {
	Running      bool                `json:"running"`
	Certificates []https.Certificate `json:"certificates"`
}

// healthFor answers `merinde health`. A missing certificate isn't the program's fault, so it still counts as
// running: an update must not be taken back for it.
func healthFor(api http.Handler, names *https.Names) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen := &onlyStatus{header: http.Header{}, code: http.StatusOK}
		api.ServeHTTP(seen, r)
		w.Header().Set("Content-Type", "application/json")
		if seen.code != http.StatusOK {
			w.WriteHeader(http.StatusServiceUnavailable)
		}
		json.NewEncoder(w).Encode(report{seen.code == http.StatusOK, names.Certificates()})
	})
}

type onlyStatus struct {
	header http.Header
	code   int
}

func (o *onlyStatus) Header() http.Header         { return o.header }
func (o *onlyStatus) Write(b []byte) (int, error) { return len(b), nil }
func (o *onlyStatus) WriteHeader(code int)        { o.code = code }

// health asks the program that runs on this computer and prints the answer for a person. Docker calls it too, and
// needs only the error.
func health(ctx context.Context, c config.Config, out io.Writer) error {
	address := "127.0.0.1:80"
	if c.Host == "" {
		_, port, _ := net.SplitHostPort(c.Listen)
		address = "127.0.0.1:" + port
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	r, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://"+address+"/v1/health", nil)
	if err != nil {
		return err
	}
	answer, err := http.DefaultClient.Do(r)
	if err != nil {
		return errors.New("the program doesn't answer")
	}
	defer answer.Body.Close()
	var said report
	if err := json.NewDecoder(answer.Body).Decode(&said); err != nil {
		return errors.New("something else answers in the program's place")
	}
	if answer.StatusCode != http.StatusOK {
		return errors.New("the program runs, but its database doesn't answer")
	}
	fmt.Fprintln(out, "program: running")
	for _, one := range said.Certificates {
		if one.Problem != "" {
			fmt.Fprintf(out, "https://%s: PROBLEM: %s\n", one.Name, one.Problem)
		} else {
			fmt.Fprintf(out, "https://%s: works, certificate until %s\n", one.Name, one.Until.Format(time.DateOnly))
		}
	}
	return nil
}

// serverState is what the admin website shows about the server itself.
func serverState(names *https.Names, backups string, pictures *photos.Store, log *slog.Logger) func() admin.Server {
	return func() (state admin.Server) {
		if names != nil {
			state.Certificates = names.Certificates()
		}
		if backups != "" {
			state.Backup = &admin.Backup{At: newestBackup(backups, log), Aside: putAside(backups)}
		}
		if pictures != nil {
			if free, err := pictures.Free(); err != nil {
				log.Warn("can't look how full the disk is", "error", err)
			} else {
				state.Disk = &admin.Disk{Free: free, NoPhotos: free < photos.MinFree}
			}
		}
		return state
	}
}

// inUse removes the mark that says nobody can have used this database yet. From then on server/deploy/merinde never
// goes back to an older one by itself. So without that the program may not answer anyone.
func inUse(dir string) error {
	if dir == "" {
		return nil
	}
	err := os.Remove(filepath.Join(dir, "unused"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("can't record that the database is in use: %w", err)
	}
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync() // or a power cut could bring it back
}

// putAside has the names of the backups with data that isn't in the app any more, because an update went back after
// people had used it, until someone confirms that they know.
func putAside(dir string) (names []string) {
	marks, _ := filepath.Glob(filepath.Join(dir, "aside-*.unconfirmed"))
	for _, m := range marks {
		names = append(names, strings.TrimSuffix(filepath.Base(m), ".unconfirmed")+".tar.age")
	}
	return names
}

// newestBackup is when the last finished backup was made (server/deploy/merinde writes them), or nil.
func newestBackup(dir string, log *slog.Logger) *time.Time {
	files, err := os.ReadDir(dir)
	if err != nil {
		log.Warn("can't look for backups", "error", err)
		return nil
	}
	var newest *time.Time
	for _, f := range files {
		if !strings.HasPrefix(f.Name(), "merinde-") || !strings.HasSuffix(f.Name(), ".tar.age") {
			continue
		}
		if info, err := f.Info(); err == nil && info.Size() > 0 && (newest == nil || info.ModTime().After(*newest)) {
			newest = new(info.ModTime().UTC())
		}
	}
	return newest
}
