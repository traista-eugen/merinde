package main

import (
	"context"
	"errors"
	"fmt"
	"io"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/ai/store"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/config"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

// masterKey prints how many of the stored secrets the master key opens, and how many there are: "2 3". For
// server/deploy/merinde, which asks before it takes a key someone typed. It changes nothing, so it also works on a
// restored database before its migrations. It's an error when that can't be found out.
func masterKey(ctx context.Context, c config.Config, out io.Writer) error {
	if c.MasterKey == nil {
		return errors.New("MERINDE_MASTER_KEY isn't set")
	}
	v, err := vault.New(c.MasterKey)
	if err != nil {
		return err
	}
	conn, err := pgx.Connect(ctx, c.DatabaseURL)
	if err != nil {
		return errors.New("the database doesn't answer") // the error itself can hold its address
	}
	defer conn.Close(ctx)
	opened, stored := 0, 0
	for _, part := range []struct {
		table string
		count func(context.Context, *pgx.Conn, *vault.Vault) (int, int, error)
	}{
		{"public.ai_provider", store.Opens},
		{"auth.admin_codes", auth.Opens},
	} {
		var there bool
		if err := conn.QueryRow(ctx, `select to_regclass($1) is not null`, part.table).Scan(&there); err != nil {
			return fmt.Errorf("the stored secrets: %w", err)
		}
		if !there { // a backup from before that part was built
			continue
		}
		o, s, err := part.count(ctx, conn, v)
		if err != nil {
			return fmt.Errorf("the stored secrets: %w", err)
		}
		opened, stored = opened+o, stored+s
	}
	fmt.Fprintln(out, opened, stored)
	return nil
}
