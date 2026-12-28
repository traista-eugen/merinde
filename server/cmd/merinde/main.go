// Command merinde is the whole backend: the API, its migrations and the accounts.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/traista-eugen/merinde/server/internal/api"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/live"
	"github.com/traista-eugen/merinde/server/migrations"
)

const usage = `usage:
  merinde serve                    apply migrations, then answer requests
  merinde migrate                  only apply migrations
  merinde user add <email>         make an account; asks for its password, or reads it from stdin
  merinde user password <email>    change a password and end the account's sessions
  merinde user remove <email>      delete an account

Settings come from environment variables: see server/README.md.
`

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	err := run(ctx, os.Args[1:], os.Stdin, os.Stdout)
	if errors.Is(err, errUsage) {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "merinde:", err)
		os.Exit(1)
	}
}

var errUsage = errors.New("usage")

func run(ctx context.Context, args []string, in *os.File, out io.Writer) error {
	command := ""
	if len(args) > 0 {
		command = args[0]
	}
	switch {
	case command == "serve" && len(args) == 1, command == "migrate" && len(args) == 1, command == "user" && len(args) == 3:
	default:
		return errUsage
	}
	c, err := config.Load(os.Getenv)
	if err != nil {
		return fmt.Errorf("these settings need fixing:\n%w", err)
	}
	log := slog.New(slog.NewJSONHandler(out, nil))
	switch command {
	case "serve":
		return serve(ctx, c, log)
	case "migrate":
		return migrate(ctx, c, log)
	default:
		return user(ctx, c, args[1], args[2], in, out)
	}
}

func migrate(ctx context.Context, c config.Config, log *slog.Logger) error {
	n, err := db.Migrate(ctx, c.DatabaseURL, migrations.Files, log)
	if err != nil {
		return fmt.Errorf("migrations: %w", err)
	}
	log.InfoContext(ctx, "the database is up to date", "applied", n)
	return nil
}

func serve(ctx context.Context, c config.Config, log *slog.Logger) error {
	if err := migrate(ctx, c, log); err != nil {
		return err
	}
	d, err := db.Open(ctx, c.DatabaseURL)
	if err != nil {
		return fmt.Errorf("database: %w", err)
	}
	defer d.Close()

	hub := live.New(log)
	server := &http.Server{
		Handler: api.New(d, auth.New(d.Backend(), auth.Options{AppleAudience: c.AppleAudience}), hub, log),
		// A client that sends or reads slowly can't hold a connection for long.
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      40 * time.Second,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    16 << 10,
		ErrorLog:          slog.NewLogLogger(log.Handler(), slog.LevelWarn),
	}
	listener, err := net.Listen("tcp", c.Listen)
	if err != nil {
		return err
	}
	log.InfoContext(ctx, "listening", "address", listener.Addr().String())
	// Otherwise the phones that follow would keep the program from stopping.
	server.RegisterOnShutdown(hub.Close)
	hearing, stopHearing := context.WithCancel(ctx)
	var listening sync.WaitGroup
	listening.Go(func() { hub.Run(hearing, d) })
	defer func() { stopHearing(); listening.Wait() }()

	failed := make(chan error, 1)
	go func() { failed <- server.Serve(listener) }()
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	// Requests that are being answered get time to finish; new ones aren't taken.
	log.Info("stopping")
	last, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	if err := server.Shutdown(last); err != nil {
		return fmt.Errorf("some requests were cut off: %w", err)
	}
	log.Info("stopped")
	return nil
}
