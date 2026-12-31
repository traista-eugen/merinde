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
	"sync"
	"syscall"

	"github.com/jackc/pgx/v5/pgtype"
)

// MinFree is how much of the disk stays free for everything else: the database, its copies during an update, and
// backups. server/deploy/merinde knows the same number.
const MinFree = 3 << 30

// atOnce is how many uploads may be in memory together, 4 MB each, and eachAtOnce how many of them one person's.
const (
	atOnce     = 8
	eachAtOnce = 2
)

// ErrNoSpace: the disk has less than MinFree left.
var ErrNoSpace = errors.New("photos: too little space on the disk")

type Store struct {
	dir      string
	mu       sync.Mutex
	arriving map[pgtype.UUID]int // uploads that are in memory, by person
	turn     chan struct{}
	// Free is how many bytes the disk has left. Tests have their own, and their own put.
	Free func() (uint64, error)
	put  func(path string, data []byte) error
}

// New keeps the pictures in dir, which exists.
func New(dir string) *Store {
	return &Store{dir: dir, arriving: map[pgtype.UUID]int{}, turn: make(chan struct{}, 1), put: put, Free: func() (uint64, error) {
		var disk syscall.Statfs_t
		if err := syscall.Statfs(dir, &disk); err != nil {
			return 0, err
		}
		return disk.Bavail * uint64(disk.Bsize), nil
	}}
}

// Arrive takes a place for an upload. False: too many are arriving already, of this person or of all.
func (s *Store) Arrive(person pgtype.UUID) (leave func(), ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	all := 0
	for _, n := range s.arriving {
		all += n
	}
	if all >= atOnce || s.arriving[person] >= eachAtOnce {
		return nil, false
	}
	s.arriving[person]++
	return func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.arriving[person]--; s.arriving[person] == 0 {
			delete(s.arriving, person)
		}
	}, true
}

// Turn waits until no other upload is at work: decoding takes the most memory. It lasts from asking whether a photo is
// there until its row is written, or two pictures sent under one id could get mixed.
func (s *Store) Turn(ctx context.Context) (done func(), err error) {
	select {
	case s.turn <- struct{}{}:
		return func() { <-s.turn }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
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
// that makes them count comes after. Only for whoever has the Turn.
func (s *Store) Save(household, id pgtype.UUID, raw []byte) (Size, error) {
	if free, err := s.Free(); err != nil {
		return Size{}, err
	} else if free < MinFree {
		return Size{}, ErrNoSpace
	}
	p, err := newPicture(raw)
	if err != nil {
		return Size{}, err
	}
	// The small one first: where the full one is, there are both.
	err = s.put(s.path(household, id, true), p.small)
	if err == nil {
		err = s.put(s.path(household, id, false), p.full)
	}
	if errors.Is(err, syscall.ENOSPC) {
		err = ErrNoSpace
	}
	return Size{len(p.full), p.width, p.height}, err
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

// Has says whether the picture's files are there and whole: the full one with the bytes its row names, as
// server/deploy/merinde looks at it too, and the small one not empty.
func (s *Store) Has(household, id pgtype.UUID, bytes int64) bool {
	full, err := os.Stat(s.path(household, id, false))
	if err != nil || full.Size() != bytes {
		return false
	}
	small, err := os.Stat(s.path(household, id, true))
	return err == nil && small.Size() > 0
}

// Open gives the picture or its small copy; fs.ErrNotExist when the file is missing.
func (s *Store) Open(household, id pgtype.UUID, small bool) (*os.File, error) {
	return os.Open(s.path(household, id, small))
}
