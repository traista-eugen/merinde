package api

import (
	"context"
	"io"
	"net/http"
	"time"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// liveTimes are shorter in tests.
type liveTimes struct {
	// ping keeps the networks between here and the phone from closing a quiet connection, and finds dead ones.
	ping time.Duration
	// write is how long a phone may take to read what is sent.
	write time.Duration
	// check is how often to look whether the session is still good, besides when something says so.
	check time.Duration
}

var defaultLiveTimes = liveTimes{ping: 25 * time.Second, write: 10 * time.Second, check: 10 * time.Minute}

// follow is one long answer (server-sent events): "connected", then "changed" with the table, for as long as
// the phone listens. It uses the database only for a moment, to look whether the caller may still hear this.
func (s *api) follow(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	token, _ := bearer(r)
	var home member
	// check is also what the first answer depends on, so its error can still be sent as a Problem.
	check := func() error {
		ctx, cancel := context.WithTimeout(r.Context(), requestTime)
		defer cancel()
		if _, err := s.auth.Session(ctx, token, address(r)); err != nil {
			return err
		}
		return s.db.AsUser(ctx, session.User.ID, func(tx db.Tx) error {
			now, err := findMember(ctx, tx, session.User.ID)
			if err == nil && home.household.Valid && now.household != home.household {
				return noHousehold // left, and joined another one
			}
			home = now
			return err
		})
	}
	if err := check(); err != nil {
		return err
	}
	phone, err := s.live.Join(home.household, session.User.ID, session.ID)
	if err != nil {
		return unavailable
	}
	defer phone.Leave()

	control := http.NewResponseController(w)
	started := false
	send := func(text string) error {
		if !started {
			started = true
			w.Header().Set("Content-Type", "text/event-stream")
			w.WriteHeader(http.StatusOK)
		}
		// Replaces the server's limit, which is for a whole answer: this one takes hours.
		if err := control.SetWriteDeadline(time.Now().Add(s.times.write)); err != nil {
			return err
		}
		if _, err := io.WriteString(w, text); err != nil {
			return err
		}
		if err := control.Flush(); err != nil {
			return err
		}
		// With HTTP/2 it would also end a stream on which nothing is sent.
		return control.SetWriteDeadline(time.Time{})
	}

	ping := time.NewTicker(s.times.ping)
	defer ping.Stop()
	recheck := time.NewTicker(s.times.check)
	defer recheck.Stop()
	for {
		text := ""
		mustCheck := false
		select {
		case <-r.Context().Done():
			return nil
		case <-ping.C:
			text = ": ping\n\n"
		case <-recheck.C:
			mustCheck = true
		case <-phone.Wake():
			news := phone.Take()
			if news.End {
				if !started {
					return unavailable
				}
				return nil
			}
			mustCheck = news.Check
			if news.Again {
				text = "event: connected\ndata: {}\n\n"
			}
			for _, table := range news.Changed() {
				text += "event: changed\ndata: {\"table\":\"" + table + "\"}\n\n"
			}
		}
		if mustCheck {
			// Also when it only can't be found out. The phone then connects again, and is asked again.
			if err := check(); err != nil {
				if !started {
					return err
				}
				return nil
			}
		}
		if text != "" {
			if err := send(text); err != nil {
				return nil // the phone is gone, or doesn't read
			}
		}
	}
}
