package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgconn"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/auth"
)

// Problem is every answer that isn't a success:
//
//	{"error": {"code": "sign_up_closed", "message": "New accounts are closed."}}
//
// The app decides and translates by the code, so a code never changes its meaning. The message is English, for
// people reading logs and trying things with curl. The list is in docs/backend.md; keep it up to date.
type Problem struct {
	Status  int
	Code    string
	Message string
	// About is the id of what is in the way, if there is one to show.
	About string
	// RetryAfter goes into the header of that name.
	RetryAfter time.Duration
}

func (p *Problem) Error() string { return p.Code + ": " + p.Message }

// LogText leaves out the message, which can say what was wrong with a request.
func (p *Problem) LogText() string { return p.Code }

// invalid is for a request the app should never have sent. The message says what is wrong with it.
func invalid(format string, args ...any) *Problem {
	return &Problem{Status: http.StatusBadRequest, Code: "invalid_request", Message: fmt.Sprintf(format, args...)}
}

var (
	notFound         = &Problem{Status: http.StatusNotFound, Code: "not_found", Message: "There is nothing here."}
	methodNotAllowed = &Problem{Status: http.StatusMethodNotAllowed, Code: "method_not_allowed", Message: "This address doesn't take this method."}
	tooLarge         = &Problem{Status: http.StatusRequestEntityTooLarge, Code: "too_large", Message: "The request is too large."}
	tooManyTicks     = &Problem{Status: http.StatusRequestEntityTooLarge, Code: "too_large", Message: "At most 200 ticks at a time. Send the rest in another request."}
	internal         = &Problem{Status: http.StatusInternalServerError, Code: "internal", Message: "Something went wrong on the server."}
	unavailable      = &Problem{Status: http.StatusServiceUnavailable, Code: "unavailable", Message: "The server can't answer right now. Try again in a moment.", RetryAfter: 5 * time.Second}

	noHousehold        = &Problem{Status: http.StatusForbidden, Code: "no_household", Message: "You aren't in a household. Create or join one first."}
	alreadyInHousehold = &Problem{Status: http.StatusConflict, Code: "already_in_household", Message: "You already belong to a household."}
	ownerOnly          = &Problem{Status: http.StatusConflict, Code: "owner_only", Message: "Only the household's owner can do this."}
	invalidInvite      = &Problem{Status: http.StatusNotFound, Code: "invalid_invite", Message: "This invite code is wrong, used up or has expired."}
	gone               = &Problem{Status: http.StatusNotFound, Code: "gone", Message: "This, or something it needs, isn't there any more."}
	changed            = &Problem{Status: http.StatusConflict, Code: "changed", Message: "Someone else changed this meanwhile. Read it again."}
	updateApp          = &Problem{Status: http.StatusConflict, Code: "update_app", Message: "Someone eats something else at a meal, which this app can't show. Update it."}
	goalTooLow         = &Problem{Status: http.StatusBadRequest, Code: "goal_too_low", Message: "Merinde has no goals under 1,200 kcal a day. Below that, follow a doctor's plan."}
	lastVariant        = &Problem{Status: http.StatusConflict, Code: "last_variant", Message: "A recipe keeps at least one variant. Delete the recipe instead."}

	authProblems = []struct {
		err     error
		problem *Problem
	}{
		{auth.ErrNotSignedIn, &Problem{Status: http.StatusUnauthorized, Code: "not_signed_in", Message: "Sign in first; this session doesn't exist or has ended."}},
		{auth.ErrCredentials, &Problem{Status: http.StatusUnauthorized, Code: "wrong_credentials", Message: "Wrong email or password."}},
		{auth.ErrAppleToken, &Problem{Status: http.StatusUnauthorized, Code: "apple_refused", Message: "Apple's identity token isn't valid for this app and this sign-in."}},
		{auth.ErrEmailNotConfirmed, &Problem{Status: http.StatusForbidden, Code: "email_not_confirmed", Message: "Confirm the email address first."}},
		{auth.ErrSignUpClosed, &Problem{Status: http.StatusForbidden, Code: "sign_up_closed", Message: "New accounts are closed."}},
		{auth.ErrAppleUnavailable, unavailable},
		{auth.ErrBusy, unavailable},
	}
)

// problemFor finds the answer for an error. Whatever isn't foreseen is "internal", and nothing about it leaves
// the server.
func problemFor(err error) *Problem {
	if p, ok := errors.AsType[*Problem](err); ok {
		return p
	}
	if failed, ok := errors.AsType[*ai.Error](err); ok {
		return aiProblem(failed)
	}
	if t, ok := errors.AsType[auth.TooManyAttempts](err); ok {
		return &Problem{Status: http.StatusTooManyRequests, Code: "too_many_attempts", Message: "Too many attempts. Try again later.", RetryAfter: t.Wait}
	}
	for _, known := range authProblems {
		if errors.Is(err, known.err) {
			return known.problem
		}
	}
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok {
		return problemForPostgres(pg)
	}
	_, noConnection := errors.AsType[*pgconn.ConnectError](err)
	_, network := errors.AsType[net.Error](err)
	if noConnection || network || errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, io.EOF) ||
		errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		return unavailable
	}
	return internal
}

// problemForPostgres sorts the database's errors into three kinds the app must be able to tell apart: a request
// that can never work, one that something else got in the way of, and one that may work in a moment.
//
// 42501 (not allowed) isn't among them on purpose. Handlers ask who someone is before they start, so it means a
// mistake of ours, and the app must not take that as a refusal and throw away what it wanted to save.
func problemForPostgres(pg *pgconn.PgError) *Problem {
	switch pg.Code {
	case "P0002", "23503": // no such row, or the row it points to
		return gone
	case "23505", "PT409":
		return changed
	case "40001", "40P01", "55P03", "57014": // got in each other's way, or took too long
		return unavailable
	case "22023":
		if pg.Routine == "exec_stmt_raise" { // our own words; Postgres's could quote the request
			return invalid("%s.", pg.Message)
		}
	}
	switch pg.Code[:min(2, len(pg.Code))] {
	case "22", "23": // a value that can't be, or that a check refuses
		return invalid("A value in the request can't be used.")
	case "08", "53", "57": // the connection, no room, shutting down
		return unavailable
	}
	return internal
}

func (p *Problem) write(w http.ResponseWriter) {
	if p.RetryAfter > 0 {
		w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(p.RetryAfter.Seconds()))))
	}
	if p.Status == http.StatusUnauthorized {
		w.Header().Set("WWW-Authenticate", "Bearer")
	}
	type body struct {
		Code    string `json:"code"`
		Message string `json:"message"`
		About   string `json:"id,omitempty"`
	}
	writeJSON(w, p.Status, map[string]body{"error": {p.Code, p.Message, p.About}})
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	body, err := json.Marshal(value)
	if err != nil {
		panic(err) // our own types always encode
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	w.Write(append(body, '\n'))
}

// watched remembers whether reading failed: too slow, or the connection was lost.
type watched struct {
	io.ReadCloser
	failed bool
}

func (w *watched) Read(b []byte) (int, error) {
	n, err := w.ReadCloser.Read(b)
	w.failed = w.failed || err != nil && err != io.EOF
	return n, err
}

// readJSON reads a body of at most limit bytes. Fields we don't know are ignored, so a newer app can talk to
// an older server.
func readJSON(w http.ResponseWriter, r *http.Request, limit int64, into any) error {
	arriving := &watched{ReadCloser: r.Body}
	d := json.NewDecoder(http.MaxBytesReader(w, arriving, limit))
	err := d.Decode(into)
	if err == nil {
		if d.More() {
			return invalid("The body has more than one JSON value.")
		}
		return nil
	}
	if _, ok := errors.AsType[*http.MaxBytesError](err); ok {
		return tooLarge
	}
	if arriving.failed {
		// Only a body that is all here can be wrong. "invalid" would make the phone throw away what it wanted to
		// save. The network's error stays out: it has the phone's address, and this one goes to the log.
		return unavailable
	}
	// Not the decoder's own message, which can quote the body.
	return invalid("The body isn't the JSON this address expects.")
}
