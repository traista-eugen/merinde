package api

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/panics"
)

// jobs runs AI requests apart from the connection that asked, so a phone that hangs up doesn't lose an answer
// that is paid for. It also limits how many run at once: each one holds photos or a long answer in memory, and
// costs money.
type jobs struct {
	log *slog.Logger
	// perHousehold and total are how many may run at once.
	perHousehold, total int
	// time is how long one may take, database included.
	time time.Duration

	ctx    context.Context // ends the jobs that are left at shutdown
	cancel context.CancelFunc

	mu      sync.Mutex
	closing bool
	running map[jobKey]*job
	all     sync.WaitGroup
}

type jobKey struct{ user, id pgtype.UUID }

type job struct {
	household   pgtype.UUID
	fingerprint [32]byte
	stop        context.CancelCauseFunc
	done        chan struct{}
	// Set before done is closed.
	answer json.RawMessage
	err    error
}

const (
	// jobTime has room for the gateway's 120 seconds and the database before and after.
	jobTime = 150 * time.Second
	// jobLease is longer than any job can take, its last attempts to save included.
	jobLease = 5 * time.Minute
)

func newJobs(log *slog.Logger) *jobs {
	ctx, cancel := context.WithCancel(context.Background())
	return &jobs{log: log, perHousehold: 2, total: 6, time: jobTime, ctx: ctx, cancel: cancel, running: map[jobKey]*job{}}
}

var (
	aiBusy = &Problem{Status: http.StatusTooManyRequests, Code: "ai_busy",
		Message: "Your household has other AI requests running. Try again when they are done.", RetryAfter: 10 * time.Second}
	aiStopped = &Problem{Status: http.StatusConflict, Code: "stopped", Message: "This request was stopped."}
	idTaken   = invalid("This request_id was used for another request.")
)

// start runs do, or finds the job with this id that is running already.
func (j *jobs) start(ctx context.Context, key jobKey, household pgtype.UUID, fingerprint [32]byte, do func(context.Context) (json.RawMessage, error)) (*job, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if running, ok := j.running[key]; ok {
		if running.fingerprint != fingerprint {
			return nil, idTaken
		}
		return running, nil
	}
	if j.closing || len(j.running) >= j.total {
		return nil, unavailable
	}
	same := 0
	for _, other := range j.running {
		if other.household == household {
			same++
		}
	}
	if same >= j.perHousehold {
		return nil, aiBusy
	}
	id := requestID(ctx)
	ctx, stop := context.WithCancelCause(context.WithValue(j.ctx, requestIDKey{}, id))
	one := &job{household: household, fingerprint: fingerprint, stop: stop, done: make(chan struct{})}
	j.running[key] = one
	j.all.Go(func() {
		defer stop(nil)
		ctx, cancel := context.WithTimeout(ctx, j.time)
		defer cancel()
		defer func() {
			if p := recover(); p != nil {
				// Its value isn't logged: it could hold anything.
				j.log.ErrorContext(ctx, "panic", "id", id, "at", panics.Place())
				one.answer, one.err = nil, internal
			}
			j.mu.Lock()
			delete(j.running, key)
			j.mu.Unlock()
			close(one.done)
		}()
		one.answer, one.err = do(ctx)
		if one.err != nil && j.ctx.Err() != nil { // whatever it says, it is the server that stops
			one.err = unavailable
		}
	})
	return one, nil
}

// stop ends a job, if it runs. Whoever waits for it hears aiStopped.
func (j *jobs) stop(key jobKey) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if one, ok := j.running[key]; ok {
		one.stop(aiStopped)
	}
}

// wait returns the job's answer, or stops waiting when the phone does. The job goes on.
func (j *job) wait(ctx context.Context) (json.RawMessage, error) {
	select {
	case <-j.done:
		return j.answer, j.err
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// finish takes no new jobs and waits for the running ones. Those that aren't done when ctx ends are stopped; they
// get a moment to say so in the database, so the phone can try again at once.
func (j *jobs) finish(ctx context.Context) error {
	j.mu.Lock()
	j.closing = true
	j.mu.Unlock()
	done := make(chan struct{})
	go func() { j.all.Wait(); close(done) }()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
	}
	j.mu.Lock()
	left := len(j.running)
	j.mu.Unlock()
	j.cancel()
	select {
	case <-done:
	case <-time.After(releaseTime + time.Second):
	}
	return fmt.Errorf("%d AI requests were cut off", left)
}
