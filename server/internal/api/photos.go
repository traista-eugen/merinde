package api

import (
	"bytes"
	"context"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/photos"
)

const (
	// photoTime is how long a picture may take on its way, in either direction: phones are often on a slow network.
	photoTime = 2 * time.Minute
	// uploadRest is for what comes after: it can wait for others to be decoded.
	uploadRest = 30 * time.Second
)

var (
	photoTooLarge = &Problem{Status: http.StatusRequestEntityTooLarge, Code: "too_large", Message: "A photo has at most 4 MB and 2048 pixels on a side."}
	noSpace       = &Problem{Status: http.StatusInsufficientStorage, Code: "no_space", Message: "The server's disk is nearly full, so it takes no new photos. Everything else works."}
)

type photo struct {
	ID     pgtype.UUID `json:"id"`
	Kind   string      `json:"kind"`
	Width  int         `json:"width"`
	Height int         `json:"height"`
	Bytes  int64       `json:"-"`
}

// addPhoto stores a picture under the id the phone made. The files are there before the row, and only the row makes
// them count.
func (s *api) addPhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := parseID(r.URL.Query().Get("id"))
	if err != nil {
		return err
	}
	kind := r.URL.Query().Get("kind")
	if kind != "recipe" {
		return invalid("kind must be recipe.")
	}
	if s.photos == nil {
		return unavailable
	}
	leave, ok := s.photos.Arrive(session.User.ID)
	if !ok {
		return unavailable
	}
	defer leave()
	raw, err := s.readPhoto(w, r)
	if err != nil {
		return err
	}

	ctx := r.Context()
	done, err := s.photos.Turn(ctx)
	if err != nil {
		return err
	}
	defer done()
	var m member
	var stored *photo
	err = s.db.AsUser(ctx, session.User.ID, func(tx db.Tx) (err error) {
		if m, err = findMember(ctx, tx, session.User.ID); err != nil {
			return err
		}
		stored, err = row[photo](ctx, tx, `select id, kind, width, height, bytes from public.photo where id = $1 and household_id = $2`, id, m.household)
		if err == gone {
			err = nil
		}
		return err
	})
	if err != nil {
		return err
	}
	// Sent again after a lost answer. If only the files are missing or damaged, such as after a restore without them, they are welcome.
	if stored != nil && s.photos.Has(m.household, id, stored.Bytes) {
		writeJSON(w, http.StatusOK, stored)
		return nil
	}

	size, err := s.photos.Save(m.household, id, raw)
	if refused, ok := errors.AsType[photos.Refused](err); ok {
		if refused == photos.ErrTooLarge {
			return photoTooLarge
		}
		return invalid("%s", string(refused))
	}
	if errors.Is(err, photos.ErrNoSpace) {
		return noSpace
	}
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, now member) (any, error) {
		if now.household != m.household { // moved to another one meanwhile, and the photo isn't theirs
			return nil, gone
		}
		return row[photo](ctx, tx, `
			insert into public.photo (id, household_id, kind, bytes, width, height) values ($1, $2, $3, $4, $5, $6)
			on conflict (household_id, id) do update set bytes = excluded.bytes, width = excluded.width, height = excluded.height
			returning id, kind, width, height, bytes`, id, m.household, kind, size.Bytes, size.Width, size.Height)
	})
}

// readPhoto waits for the whole picture, longer than the server waits for other requests.
func (s *api) readPhoto(w http.ResponseWriter, r *http.Request) ([]byte, error) {
	control := http.NewResponseController(w)
	if err := errors.Join(control.SetReadDeadline(time.Now().Add(s.photoTime)), control.SetWriteDeadline(time.Now().Add(s.photoTime+uploadRest+10*time.Second))); err != nil {
		return nil, err
	}
	arriving := &watched{ReadCloser: r.Body}
	var raw bytes.Buffer
	_, err := raw.ReadFrom(http.MaxBytesReader(w, arriving, photos.MaxBytes))
	if _, ok := errors.AsType[*http.MaxBytesError](err); ok {
		return nil, photoTooLarge
	}
	if err != nil {
		// Cut off or too slow. The network's error stays out of the log: it has the phone's address.
		return nil, unavailable
	}
	return raw.Bytes(), nil
}

// photo sends a picture. An unknown id and another household's look the same.
func (s *api) photo(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	size := r.URL.Query().Get("size")
	if size != "" && size != "small" {
		return invalid("size must be small, or left out.")
	}
	if s.photos == nil {
		return unavailable
	}
	ctx := r.Context()
	var m member
	err = s.db.AsUser(ctx, session.User.ID, func(tx db.Tx) (err error) {
		if m, err = findMember(ctx, tx, session.User.ID); err != nil {
			return err
		}
		return mustExist(ctx, tx, `select from public.photo where id = $1 and household_id = $2`, id, m.household)
	})
	if err != nil {
		return err
	}
	f, err := s.photos.Open(m.household, id, size == "small")
	if errors.Is(err, fs.ErrNotExist) {
		s.log.WarnContext(ctx, "a photo's file is missing", "id", requestID(ctx))
		return gone
	}
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if err := http.NewResponseController(w).SetWriteDeadline(time.Now().Add(s.photoTime)); err != nil {
		return err
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))
	w.WriteHeader(http.StatusOK)
	io.Copy(w, f) // the phone may have left
	return nil
}

// deletePhoto removes the row, and from then on nobody can open the picture. Its files go after a later backup.
func (s *api) deletePhoto(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	return s.deleteOne(w, r, session, `delete from public.photo where id = $1 and household_id = $2`)
}

// cleanPhotos deletes the rows of photos nothing shows. What that means is private.photo_is_used() in the database.
func (s *api) cleanPhotos(ctx context.Context) error {
	return s.db.AsService(ctx, func(tx db.Tx) error {
		_, err := tx.Exec(ctx, `select public.delete_unused_photos()`)
		return err
	})
}
