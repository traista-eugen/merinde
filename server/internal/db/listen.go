package db

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
)

// quietTime is how long Listen waits before it asks whether the connection is still there. A connection that
// broke without a word, as after a network change, would otherwise look like a quiet evening.
var quietTime = 30 * time.Second

// Listen opens a connection of its own, outside the pools, and calls got with every message sent to the
// channel. It calls ready once nothing can be missed any more, and returns when the connection is lost: what
// happened from then until the next ready is unknown.
func (d *DB) Listen(ctx context.Context, channel string, ready func(), got func(message string)) error {
	conn, err := pgx.ConnectConfig(ctx, d.backend.Config().ConnConfig)
	if err != nil {
		return err
	}
	defer func() {
		last, cancel := context.WithTimeout(context.WithoutCancel(ctx), time.Second)
		defer cancel()
		conn.Close(last)
	}()
	if _, err := conn.Exec(ctx, "listen "+pgx.Identifier{channel}.Sanitize()); err != nil {
		return err
	}
	ready()
	for {
		wait, cancel := context.WithTimeout(ctx, quietTime)
		n, err := conn.WaitForNotification(wait)
		quiet := wait.Err() != nil
		cancel()
		switch {
		case err == nil:
			got(n.Payload)
		case ctx.Err() != nil:
			return ctx.Err()
		case !quiet || conn.IsClosed():
			return err
		default:
			ask, cancel := context.WithTimeout(ctx, 5*time.Second)
			err := conn.Ping(ask)
			cancel()
			if err != nil {
				return err
			}
		}
	}
}
