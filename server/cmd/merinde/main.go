// Command merinde is the whole backend: the API, its migrations and the accounts.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	stdlog "log"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/traista-eugen/merinde/server/internal/admin"
	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/store"
	"github.com/traista-eugen/merinde/server/internal/api"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/db"
	"github.com/traista-eugen/merinde/server/internal/https"
	"github.com/traista-eugen/merinde/server/internal/live"
	"github.com/traista-eugen/merinde/server/internal/photos"
	"github.com/traista-eugen/merinde/server/internal/vault"
	"github.com/traista-eugen/merinde/server/migrations"
)

const usage = `usage:
  merinde serve                    apply migrations, then answer requests
  merinde migrate                  only apply migrations
  merinde health                   ask the program that runs here how it is
  merinde master-key               count the stored secrets that MERINDE_MASTER_KEY opens, and all of them
  merinde user add <email>         make an account; asks for its password, or reads it from stdin
  merinde user password <email>    change a password and end the account's sessions
  merinde user remove <email>      delete an account
  merinde admin add <email>        let an account into the admin website; it sets up its authenticator within an hour
  merinde admin remove <email>     take that away again
  merinde admin reset-code <email> set up a new authenticator, for a lost phone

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
	case command == "serve" && len(args) == 1, command == "migrate" && len(args) == 1, command == "health" && len(args) == 1, command == "master-key" && len(args) == 1, (command == "user" || command == "admin") && len(args) == 3:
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
	case "health":
		return health(ctx, c, out)
	case "master-key":
		return masterKey(ctx, c, out)
	case "admin":
		return admins(ctx, c, args[1], args[2], out)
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

// aiSettings opens the AI settings, and stops the start when they can't be read for want of the master key.
func aiSettings(ctx context.Context, c config.Config, d *db.DB, keys *vault.Vault, log *slog.Logger) (*store.Store, error) {
	if c.FakeAI != "" {
		log.WarnContext(ctx, "MERINDE_FAKE_AI_URL is set: every AI request goes to a made-up provider. Never set it on a real server.")
	}
	settings := store.New(d, keys, log)
	return settings, settings.Check(ctx)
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

	var keys *vault.Vault
	if c.MasterKey != nil {
		if keys, err = vault.New(c.MasterKey); err != nil {
			return err
		}
	}
	settings, err := aiSettings(ctx, c, d, keys, log)
	if err != nil {
		return err
	}
	router := ai.NewRouter(settings.Settings, c.AIKeys, log)
	gateway := &ai.Gateway{Targets: router.Targets, Record: settings.Record, Log: log, FakeURL: c.FakeAI}

	var names *https.Names
	if c.Host != "" {
		all := []string{c.Host}
		if c.AdminHost != "" {
			all = append(all, c.AdminHost)
		}
		names = https.New(all, c.CertificateDir, c.ACMEDirectory, log)
	}

	hub := live.New(log)
	accounts := auth.New(d.Backend(), auth.Options{AppleAudience: c.AppleAudience})
	var pictures *photos.Store
	if c.PhotoDir != "" {
		if err := os.MkdirAll(c.PhotoDir, 0o700); err != nil {
			return err
		}
		pictures = photos.New(c.PhotoDir)
	} else {
		log.WarnContext(ctx, "MERINDE_PHOTOS isn't set, so there are no photos")
	}
	answers := api.New(d, accounts, hub, gateway, pictures, log)
	var handler http.Handler = answers
	if c.AdminHost != "" {
		handler = admin.Split(admin.Options{
			Host: c.AdminHost, Admins: auth.NewAdmins(accounts, keys, log),
			Store: settings, Gateway: gateway, Keys: c.AIKeys, Changed: router.Forget, Log: log,
			Server: serverState(names, c.BackupDir, pictures, log),
		}, answers)
	}
	errorLog := stdlog.New(https.ErrorLog{Log: log}, "", 0)
	server := &http.Server{
		Handler: handler,
		// A client that sends or reads slowly can't hold a connection for long.
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      40 * time.Second,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    16 << 10,
		ErrorLog:          errorLog,
	}
	address := c.Listen
	if names != nil {
		address = ":443"
		server.TLSConfig = names.TLSConfig()
	}
	listener, err := net.Listen("tcp", address)
	if err != nil {
		return err
	}
	log.InfoContext(ctx, "listening", "address", listener.Addr().String())
	// Otherwise the phones that follow would keep the program from stopping.
	server.RegisterOnShutdown(hub.Close)
	hearing, stopHearing := context.WithCancel(ctx)
	var listening sync.WaitGroup
	listening.Go(func() { hub.Run(hearing, d) })
	listening.Go(func() { answers.Clean(hearing) })
	defer func() { stopHearing(); listening.Wait() }()

	failed := make(chan error, 2)
	if names == nil {
		if err := inUse(c.StateDir); err != nil {
			listener.Close()
			return err
		}
		go func() { failed <- server.Serve(listener) }()
	} else {
		plain := &http.Server{
			Handler:     names.Port80(healthFor(answers, names)),
			ReadTimeout: 5 * time.Second, WriteTimeout: 10 * time.Second, MaxHeaderBytes: 16 << 10, ErrorLog: errorLog,
		}
		port80, err := net.Listen("tcp", ":80")
		if err != nil {
			listener.Close()
			return err
		}
		defer plain.Close()
		if err := inUse(c.StateDir); err != nil {
			port80.Close()
			listener.Close()
			return err
		}
		go func() { failed <- plain.Serve(port80) }()
		go func() { failed <- server.ServeTLS(listener, "", "") }()
		go names.Run(hearing) // not waited for: an answer from the authority can take minutes
	}
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	// Requests that are being answered get time to finish; new ones aren't taken.
	log.Info("stopping")
	last, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	// An AI answer is paid for, so those get the time too, whether a phone still waits for them or not.
	finished := make(chan error, 1)
	go func() { finished <- answers.Finish(last) }()
	err = server.Shutdown(last)
	if err := errors.Join(err, <-finished); err != nil {
		return fmt.Errorf("some requests were cut off: %w", err)
	}
	log.Info("stopped")
	return nil
}
