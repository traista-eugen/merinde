package store

import (
	"context"

	"github.com/jackc/pgx/v5"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

// Opens counts the saved keys and those that v opens. conn is the owner's, because the database may be a restored
// one that the program never started with.
func Opens(ctx context.Context, conn *pgx.Conn, v *vault.Vault) (opened, stored int, err error) {
	rows, err := conn.Query(ctx, `select provider, key_encrypted from public.ai_provider where key_encrypted is not null`)
	if err != nil {
		return 0, 0, err
	}
	var provider string
	var sealed []byte
	_, err = pgx.ForEachRow(rows, []any{&provider, &sealed}, func() error {
		stored++
		if _, err := v.Open(keyName(ai.Provider(provider)), sealed); err == nil {
			opened++
		}
		return nil
	})
	return opened, stored, err
}
