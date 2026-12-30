// Package photos keeps pictures on disk, one folder per household: checked, written anew without metadata, and with a
// small copy for lists. Who may see one is the database's business (internal/api/photos.go).
//
// It never deletes a finished picture. Only server/deploy/merinde does, once a backup has it and no older database
// could still need it.
package photos

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"syscall"

	"github.com/jackc/pgx/v5/pgtype"
)

// MinFree is how much of the disk stays free for everything else: the database, its copies during an update, and
// backups. server/deploy/merinde knows the same number.
const MinFree = 3 << 30

// atOnce is how many uploads may be in memory together, 4 MB each.
const atOnce = 8

// ErrNoSpace: the disk has less than MinFree left.
var ErrNoSpace = errors.New("photos: too little space on the disk")

type Store struct {
	dir string
	// places are for uploads that arrive or wait, and turn is for the one that is decoded: that takes the most memory.
	places, turn chan struct{}
	// Free is how many bytes the disk has left. Tests have their own.
	Free func() (uint64, error)
}

// New keeps the pictures in dir, which exists.
func New(dir string) *Store {
	return &Store{dir: dir, places: make(chan struct{}, atOnce), turn: make(chan struct{}, 1), Free: func() (uint64, error) {
		var disk syscall.Statfs_t
		if err := syscall.Statfs(dir, &disk); err != nil {
			return 0, err
		}
		return disk.Bavail * uint64(disk.Bsize), nil
	}}
}

// Arrive takes a place for an upload. False: too many are arriving already.
func (s *Store) Arrive() (leave func(), ok bool) {
	select {
	case s.places <- struct{}{}:
		return func() { <-s.places }, true
	default:
		return nil, false
	}
}

// Size is what a stored picture measures.
type Size struct{ Bytes, Width, Height int }

// path is made of ids only, never of anything a request says in words.
func (s *Store) path(household, id pgtype.UUID, small bool) string {
	name := id.String()
	if small {
		name += ".small"
	}
	return filepath.Join(s.dir, household.String(), name+".jpg")
}

// Save checks a picture and stores it with its small copy. Both are safely on the disk when it returns, so the row
// that makes them count comes after.
func (s *Store) Save(ctx context.Context, household, id pgtype.UUID, raw []byte) (Size, error) {
	if free, err := s.Free(); err != nil {
		return Size{}, err
	} else if free < MinFree {
		return Size{}, ErrNoSpace
	}
	p, err := s.decode(ctx, raw)
	if err != nil {
		return Size{}, err
	}
	// The small one first: where the full one is, there are both.
	err = put(s.path(household, id, true), p.small)
	if err == nil {
		err = put(s.path(household, id, false), p.full)
	}
	if errors.Is(err, syscall.ENOSPC) {
		err = ErrNoSpace
	}
	return Size{len(p.full), p.width, p.height}, err
}

func (s *Store) decode(ctx context.Context, raw []byte) (*picture, error) {
	select {
	case s.turn <- struct{}{}:
		defer func() { <-s.turn }()
		return newPicture(raw)
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// put writes a file under another name first, so there is never half a picture. A power cut can leave the other one
// behind; server/deploy/merinde removes it.
func put(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".new-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name()) // when it didn't get its real name
	_, err = f.Write(data)
	if err = errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return err
	}
	// And the two names on the way to it.
	return errors.Join(syncDir(dir), syncDir(filepath.Dir(dir)))
}

func syncDir(dir string) error {
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}

// Has says whether the picture's files are there.
func (s *Store) Has(household, id pgtype.UUID) bool {
	_, full := os.Stat(s.path(household, id, false))
	_, small := os.Stat(s.path(household, id, true))
	return full == nil && small == nil
}

// Open gives the picture or its small copy; fs.ErrNotExist when the file is missing.
func (s *Store) Open(household, id pgtype.UUID, small bool) (*os.File, error) {
	return os.Open(s.path(household, id, small))
}
