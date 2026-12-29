package live

import (
	"context"
	"errors"
	"log/slog"
	"reflect"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
)

func id(n byte) pgtype.UUID { return pgtype.UUID{Bytes: [16]byte{15: n}, Valid: true} }

const home = "00000000-0000-0000-0000-000000000001"

func ready() *Hub {
	h := New(slog.New(slog.DiscardHandler))
	h.ready()
	return h
}

func join(t *testing.T, h *Hub, household, user, session byte) *Phone {
	t.Helper()
	p, err := h.Join(id(household), id(user), id(session))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

// woken says whether there is news, without waiting.
func woken(p *Phone) bool {
	select {
	case <-p.Wake():
		return true
	default:
		return false
	}
}

func TestNewsAddsUp(t *testing.T) {
	h := ready()
	p, other := join(t, h, 1, 1, 1), join(t, h, 2, 2, 2)
	for _, phone := range []*Phone{p, other} {
		if news := phone.Take(); !woken(phone) || !news.Again || !news.Check || news.Changed() != nil {
			t.Errorf("first: %+v", news)
		}
	}
	for range 1000 {
		h.got("pantry_item " + home)
		h.got("shopping_list_item " + home)
	}
	if !woken(p) || woken(p) {
		t.Error("want to be woken once")
	}
	if got := p.Take().Changed(); !reflect.DeepEqual(got, []string{"shopping_list_item", "pantry_item"}) {
		t.Errorf("changed: %v", got)
	}
	if got := p.Take(); got != (News{}) {
		t.Errorf("twice: %+v", got)
	}
	for _, message := range []string{"", "pantry_item", "pantry_item x", "invite " + home, home, "session " + home + " x"} {
		h.got(message)
	}
	if woken(p) || woken(other) {
		t.Error("woken by nothing for them")
	}
}

func TestCheckOnlyWhoeverItConcerns(t *testing.T) {
	h := ready()
	p, sameUser, housemate := join(t, h, 1, 1, 1), join(t, h, 1, 1, 2), join(t, h, 1, 3, 3)
	all := []*Phone{p, sameUser, housemate}
	check := func(message string, want ...bool) {
		t.Helper()
		for _, phone := range all {
			phone.Take()
		}
		h.got(message)
		for i, phone := range all {
			if got := phone.Take().Check; got != want[i] {
				t.Errorf("%s, phone %d: %t", message, i, got)
			}
		}
	}
	check("session "+home, true, false, false)
	check("left "+home, true, true, false)
	check("member "+home, false, false, false)
}

func TestTooManyPhonesEndTheOldest(t *testing.T) {
	h := ready()
	other := join(t, h, 1, 2, 99)
	var phones []*Phone
	for i := range mostPerUser + 2 {
		phones = append(phones, join(t, h, 1, 1, byte(i)))
	}
	for i, p := range phones {
		if got := p.Take().End; got != (i < 2) {
			t.Errorf("phone %d: end %t", i, got)
		}
	}
	if other.Take().End {
		t.Error("someone else's ended")
	}
	for _, p := range append(phones, other) {
		p.Leave()
		p.Leave()
	}
	if h.Open() != 0 {
		t.Errorf("%d are left", h.Open())
	}
}

func TestClose(t *testing.T) {
	h := ready()
	p := join(t, h, 1, 1, 1)
	h.Close()
	if !p.Take().End || !p.Take().End {
		t.Error("not ended")
	}
	if _, err := h.Join(id(1), id(1), id(1)); !errors.Is(err, ErrNotReady) {
		t.Errorf("joined a closed hub: %v", err)
	}
}

// lossy loses its connection whenever the test says so.
type lossy struct{ step chan string }

func (l lossy) Listen(ctx context.Context, channel string, ready func(), got func(string)) error {
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case step := <-l.step:
			switch step {
			case "up":
				ready()
			case "down":
				return errors.New("lost")
			default:
				got(step)
			}
		}
	}
}

func TestAfterAGapEveryoneReadsAgain(t *testing.T) {
	h := New(slog.New(slog.DiscardHandler))
	h.retry = time.Millisecond
	source := lossy{make(chan string)}
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() { h.Run(ctx, source); close(done) }()

	if _, err := h.Join(id(1), id(1), id(1)); !errors.Is(err, ErrNotReady) {
		t.Errorf("before it listens: %v", err)
	}
	source.step <- "up"
	source.step <- "nothing" // taken only after "up" is done
	p := join(t, h, 1, 1, 1)
	<-p.Wake()
	p.Take()
	source.step <- "down"
	source.step <- "down" // it tries again until it works
	source.step <- "nothing"
	if _, err := h.Join(id(1), id(2), id(2)); !errors.Is(err, ErrNotReady) {
		t.Errorf("while it can't hear: %v", err)
	}
	if woken(p) {
		t.Error("woken by the loss itself")
	}
	source.step <- "up"
	<-p.Wake()
	if news := p.Take(); !news.Again || !news.Check {
		t.Errorf("after the gap: %+v", news)
	}
	cancel()
	<-done
}
