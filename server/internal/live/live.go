// Package live tells the open phones of a household that something changed. Only that: the phone reads the rows
// again. So it does no harm to say it twice, or once for many changes, but it does to say nothing: after every
// time that changes could have been missed, each phone is told to read everything again.
package live

import (
	"context"
	"errors"
	"log/slog"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/db"
)

// Tables are the ones phones hear of. Triggers send their names (migrations 20261228160000 and 20261231180000). "recipe" stands for
// its variants and versions too, and "household" only for the usual meal times (migration 20261229140000).
var Tables = []string{"shopping_list_item", "pantry_item", "meal_plan_entry", "member", "recipe", "household", "receipt"}

const channel = "merinde_live"

// mostPerUser is plenty for one person's phones, with some connections that died and nobody noticed yet.
const mostPerUser = 10

// ErrNotReady: changes can't be heard right now, so a phone would wait for nothing.
var ErrNotReady = errors.New("live: not listening")

// Source is where the messages come from: db.DB.
type Source interface {
	Listen(ctx context.Context, channel string, ready func(), got func(message string)) error
}

// Hub knows the open phones. It holds no connection per phone, only the one that listens.
type Hub struct {
	log   *slog.Logger
	retry time.Duration

	mu     sync.Mutex
	phones []*Phone // the longest open first
	up     bool     // listening
	closed bool
}

func New(log *slog.Logger) *Hub { return &Hub{log: log, retry: time.Second} }

// Run listens until ctx ends, and again whenever the connection is lost.
func (h *Hub) Run(ctx context.Context, source Source) {
	said := false
	for ctx.Err() == nil {
		err := source.Listen(ctx, channel, func() {
			said = false
			h.log.InfoContext(ctx, "listening for changes")
			h.ready()
		}, h.got)
		h.mu.Lock()
		h.up = false
		h.mu.Unlock()
		if ctx.Err() != nil {
			return
		}
		if !said { // once, not every second of an outage
			said = true
			h.log.WarnContext(ctx, "not listening for changes, trying again", "error", db.SafeError(err))
		}
		select {
		case <-ctx.Done():
		case <-time.After(h.retry):
		}
	}
}

func (h *Hub) ready() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.up = true
	for _, p := range h.phones {
		// A sign-out may have been missed as well.
		p.tell(func(n *News) { n.Again, n.Check = true, true })
	}
}

// got passes on one message: a word and an id.
func (h *Hub) got(message string) {
	word, text, _ := strings.Cut(message, " ")
	var id pgtype.UUID
	if id.Scan(text) != nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, p := range h.phones {
		switch word {
		case "session":
			if p.Session == id {
				p.tell(func(n *News) { n.Check = true })
			}
		case "left":
			if p.User == id {
				p.tell(func(n *News) { n.Check = true })
			}
		default:
			for i, table := range Tables {
				if table == word && p.Household == id {
					p.tell(func(n *News) { n.changed |= 1 << i })
				}
			}
		}
	}
}

// Close ends every stream and takes no new ones, so the program can stop.
func (h *Hub) Close() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.closed = true
	for _, p := range h.phones {
		p.tell(func(n *News) { n.End = true })
	}
}

// News is what a phone's stream has to do next.
type News struct {
	// End: close the stream.
	End bool
	// Check whether the session and the household are still theirs, before anything else is sent.
	Check bool
	// Again: say "connected", so the phone reads everything.
	Again   bool
	changed uint8
}

// Changed are the tables to read again. Not after Again, which covers them all.
func (n News) Changed() (tables []string) {
	for i, table := range Tables {
		if n.changed&(1<<i) != 0 && !n.Again {
			tables = append(tables, table)
		}
	}
	return tables
}

// Phone is one open stream. What happens while it is still sending adds up in one News, so a slow phone takes
// no more memory than a fast one.
type Phone struct {
	Household, User, Session pgtype.UUID

	hub  *Hub
	news News
	wake chan struct{}
}

// Join adds a phone, which has News at once: check, and connected. When a user has too many, the longest open one
// ends. A phone that lost its signal comes back while its old connection still looks alive, and must get in.
func (h *Hub) Join(household, user, session pgtype.UUID) (*Phone, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.up || h.closed {
		return nil, ErrNotReady
	}
	var oldest *Phone
	open := 0
	for _, p := range h.phones {
		if p.User == user && !p.news.End {
			open++
			if oldest == nil {
				oldest = p
			}
		}
	}
	if open >= mostPerUser {
		oldest.tell(func(n *News) { n.End = true })
	}
	p := &Phone{Household: household, User: user, Session: session, hub: h, wake: make(chan struct{}, 1)}
	p.tell(func(n *News) { n.Again, n.Check = true, true })
	h.phones = append(h.phones, p)
	return p, nil
}

// Leave removes the phone. Always call it.
func (p *Phone) Leave() {
	p.hub.mu.Lock()
	defer p.hub.mu.Unlock()
	for i, other := range p.hub.phones {
		if other == p {
			p.hub.phones = append(p.hub.phones[:i:i], p.hub.phones[i+1:]...)
			return
		}
	}
}

// tell needs the hub's lock.
func (p *Phone) tell(change func(*News)) {
	change(&p.news)
	select {
	case p.wake <- struct{}{}:
	default: // it is awake already
	}
}

// Wake says that there is News.
func (p *Phone) Wake() <-chan struct{} { return p.wake }

// Take returns the news since the last time. End stays: a phone that ended doesn't come back.
func (p *Phone) Take() News {
	p.hub.mu.Lock()
	defer p.hub.mu.Unlock()
	news := p.news
	p.news = News{End: news.End}
	return news
}

// Open is how many streams there are.
func (h *Hub) Open() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.phones)
}
