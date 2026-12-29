package auth

import (
	"context"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/vault"
)

// Opens counts the admins' authenticators and those that v opens. conn is the owner's, as for store.Opens.
func Opens(ctx context.Context, conn *pgx.Conn, v *vault.Vault) (opened, stored int, err error) {
	rows, err := conn.Query(ctx, `select user_id, secret_encrypted from auth.admin_codes where secret_encrypted is not null`)
	if err != nil {
		return 0, 0, err
	}
	var user pgtype.UUID
	var sealed []byte
	_, err = pgx.ForEachRow(rows, []any{&user, &sealed}, func() error {
		stored++
		if _, err := v.Open(secretName(user), sealed); err == nil {
			opened++
		}
		return nil
	})
	return opened, stored, err
}
