package api

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// dataBody is plenty for the largest request, 200 ticks.
const dataBody = 256 << 10

// member is who asks, in which household.
type member struct {
	user, household pgtype.UUID
	owner           bool
}

// asMember runs work in one transaction as the signed-in user, and answers with what it returns: 204 without a
// body for nil. Read the body before: a slow phone must not hold a connection to the database.
//
// Row Level Security keeps everyone to their own household. The queries name the household as well, which says
// what is meant and finds the rows faster.
func (s *api) asMember(w http.ResponseWriter, r *http.Request, session auth.Session, work func(context.Context, db.Tx, member) (any, error)) error {
	return s.asUser(w, r, session, func(ctx context.Context, tx db.Tx) (any, error) {
		m, err := findMember(ctx, tx, session.User.ID)
		if err != nil {
			return nil, err
		}
		return work(ctx, tx, m)
	})
}

// asUser is asMember for someone who may not have a household yet.
func (s *api) asUser(w http.ResponseWriter, r *http.Request, session auth.Session, work func(context.Context, db.Tx) (any, error)) error {
	var answer any
	err := s.db.AsUser(r.Context(), session.User.ID, func(tx db.Tx) (err error) {
		answer, err = work(r.Context(), tx)
		return err
	})
	if err != nil {
		return err
	}
	if answer == nil {
		w.WriteHeader(http.StatusNoContent)
		return nil
	}
	writeJSON(w, http.StatusOK, answer)
	return nil
}

func findMember(ctx context.Context, tx db.Tx, user pgtype.UUID) (member, error) {
	m := member{user: user}
	err := tx.QueryRow(ctx, `select household_id, role = 'owner' from public.member where user_id = $1`, user).
		Scan(&m.household, &m.owner)
	if errors.Is(err, pgx.ErrNoRows) {
		return m, noHousehold
	}
	return m, err
}

// rows reads a query into structs, by the columns' names (the db tags), as a list that is never null.
func rows[T any](ctx context.Context, tx db.Tx, sql db.SQL, args ...any) ([]T, error) {
	found, err := tx.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	list, err := pgx.CollectRows(found, pgx.RowToStructByName[T])
	if list == nil {
		list = []T{}
	}
	return list, err
}

// row is rows for a query that finds one, or none when it is gone.
func row[T any](ctx context.Context, tx db.Tx, sql db.SQL, args ...any) (*T, error) {
	found, err := tx.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	one, err := pgx.CollectExactlyOneRow(found, pgx.RowToAddrOfStructByName[T])
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, gone
	}
	return one, err
}

func pathID(r *http.Request) (pgtype.UUID, error) { return parseID(r.PathValue("id")) }

func parseID(text string) (id pgtype.UUID, err error) {
	if len(text) != 36 || id.Scan(text) != nil {
		return id, invalid("The address needs an id (a UUID).")
	}
	return id, nil
}

type idList struct {
	IDs []pgtype.UUID `json:"ids"`
}

func readIDs(w http.ResponseWriter, r *http.Request) ([]pgtype.UUID, error) {
	var body idList
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return nil, err
	}
	if body.IDs == nil || len(body.IDs) > 1000 {
		return nil, invalid("ids must be a list of at most 1000.")
	}
	return body.IDs, nil
}

// text checks something a person typed: without spaces around it, 1 to most characters.
func text(name, value string, most int) (string, error) {
	value = strings.TrimSpace(value)
	if n := utf8.RuneCountInString(value); n < 1 || n > most {
		return "", invalid("%s must have 1 to %d characters.", name, most)
	}
	return value, nil
}

// opt tells a key that is null from one that is missing.
type opt[T any] struct {
	Sent  bool
	Value *T
}

func (o *opt[T]) UnmarshalJSON(raw []byte) error {
	o.Sent = true
	return json.Unmarshal(raw, &o.Value)
}
func (o opt[T]) MarshalJSON() ([]byte, error) { return json.Marshal(o.Value) }
func (o opt[T]) IsZero() bool                 { return !o.Sent }

// day is a date by the phone's calendar, such as "2026-10-30". Only that: Postgres would also take "today", by
// its own.
type day struct{ pgtype.Date }

func parseDay(text string) (day, error) {
	t, err := time.Parse(time.DateOnly, text)
	if err != nil || t.Year() < 1 {
		return day{}, errors.New("not a day")
	}
	return day{pgtype.Date{Time: t, Valid: true}}, nil
}

func (d *day) UnmarshalJSON(raw []byte) (err error) {
	var text string
	if err = json.Unmarshal(raw, &text); err == nil {
		*d, err = parseDay(text)
	}
	return err
}

// clock is a time of day at home, such as "19:00". Only that, for the same reason.
type clock string

func (c *clock) UnmarshalJSON(raw []byte) error {
	var text string
	if err := json.Unmarshal(raw, &text); err != nil {
		return err
	}
	if _, err := time.Parse("15:04", text); err != nil || len(text) != 5 {
		return errors.New("not a time of day")
	}
	*c = clock(text)
	return nil
}

// stamp is a moment, always written the same way: UTC with milliseconds. The app's parser wants to know
// beforehand whether there is a fraction.
type stamp time.Time

func (s stamp) MarshalJSON() ([]byte, error) {
	return []byte(time.Time(s).UTC().Format(`"2006-01-02T15:04:05.000Z"`)), nil
}

func (s *stamp) ScanTimestamptz(v pgtype.Timestamptz) error {
	if !v.Valid || v.InfinityModifier != pgtype.Finite {
		return errors.New("not a moment")
	}
	*s = stamp(v.Time)
	return nil
}
