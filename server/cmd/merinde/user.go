package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"golang.org/x/term"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/db"
)

func user(ctx context.Context, c config.Config, action, email string, in *os.File, out io.Writer) error {
	if action != "add" && action != "password" && action != "remove" {
		return errUsage
	}
	d, err := db.Open(ctx, c.DatabaseURL)
	if err != nil {
		return fmt.Errorf("database: %w (a new one needs `merinde migrate` first)", err)
	}
	defer d.Close()
	accounts := auth.New(d.Backend(), auth.Options{AppleAudience: c.AppleAudience})
	return needsMigrate(change(ctx, accounts, action, email, in, out))
}

func needsMigrate(err error) error {
	if pg, ok := errors.AsType[*pgconn.PgError](err); ok && pg.Code == "42P01" { // no such table
		return errors.New("this database isn't up to date: run `merinde migrate` first")
	}
	return err
}

// admins changes who may use the admin website. It connects as the database's owner: the running program can't
// make anyone an admin.
func admins(ctx context.Context, c config.Config, action, email string, out io.Writer) error {
	do, done := auth.AddAdmin, ""
	const next = "Sign in on the admin website within an hour, with the code left empty, to set up the authenticator."
	switch action {
	case "add":
		done = "Added. " + next
	case "reset-code":
		do, done = auth.ResetCode, "The old authenticator doesn't work any more, and the admin sessions ended. "+next
	case "remove":
		do, done = auth.RemoveAdmin, "Removed. The account itself stays."
	default:
		return errUsage
	}
	err := db.AsOwner(ctx, c.DatabaseURL, func(tx pgx.Tx) error { return do(ctx, tx, email) })
	if err != nil {
		return needsMigrate(err)
	}
	fmt.Fprintln(out, done)
	if c.AdminHost == "" {
		fmt.Fprintln(out, "The admin website is off: set MERINDE_ADMIN_HOST and MERINDE_MASTER_KEY.")
	}
	return nil
}

func change(ctx context.Context, accounts *auth.Service, action, email string, in *os.File, out io.Writer) error {
	if action == "remove" {
		if err := accounts.RemoveUser(ctx, email); err != nil {
			return err
		}
		fmt.Fprintln(out, "Removed the account and its sessions. Its household's data stays.")
		return nil
	}

	password, err := readPassword(ctx, in)
	if err != nil {
		return err
	}
	if action == "add" {
		if err := accounts.AddUser(ctx, email, password); err != nil {
			return err
		}
		fmt.Fprintln(out, "Added. Its email counts as confirmed, so Sign in with Apple with the same address works too.")
		return nil
	}
	if err := accounts.SetPassword(ctx, email, password); err != nil {
		return err
	}
	fmt.Fprintln(out, "Changed. Every phone that was signed in has to sign in again.")
	return nil
}

// readPassword asks twice on a terminal, without showing what is typed. Otherwise it reads one line.
func readPassword(ctx context.Context, in *os.File) (string, error) {
	fd := int(in.Fd())
	if !term.IsTerminal(fd) {
		line, err := bufio.NewReader(io.LimitReader(in, 4096)).ReadString('\n')
		if err != nil && !errors.Is(err, io.EOF) {
			return "", err
		}
		return strings.TrimRight(line, "\r\n"), nil
	}
	shown, err := term.GetState(fd)
	if err != nil {
		return "", err
	}
	ask := func(prompt string) (string, error) {
		fmt.Fprint(os.Stderr, prompt)
		defer fmt.Fprintln(os.Stderr)
		type answer struct {
			typed []byte
			err   error
		}
		answers := make(chan answer, 1)
		go func() {
			typed, err := term.ReadPassword(fd)
			answers <- answer{typed, err}
		}()
		select {
		case a := <-answers:
			return string(a.typed), a.err
		case <-ctx.Done(): // Ctrl-C: leave the terminal showing what is typed again
			term.Restore(fd, shown)
			return "", errors.New("stopped; nothing was changed")
		}
	}
	first, err := ask("Password (at least 8 characters): ")
	if err != nil {
		return "", err
	}
	again, err := ask("Again: ")
	if err != nil {
		return "", err
	}
	if first != again {
		return "", errors.New("the two passwords aren't the same")
	}
	return first, nil
}
