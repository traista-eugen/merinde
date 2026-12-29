package main

import (
	"bytes"
	"encoding/base64"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/testdb"
	"github.com/traista-eugen/merinde/server/internal/vault"
)

func TestMasterKeyCountsWhatItOpens(t *testing.T) {
	const right, wrong = "0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210"
	count := func(url, key string) string {
		t.Helper()
		t.Setenv("MERINDE_DATABASE_URL", url)
		t.Setenv("MERINDE_MASTER_KEY", base64.StdEncoding.EncodeToString([]byte(key)))
		var out bytes.Buffer
		if err := run(t.Context(), []string{"master-key"}, nil, &out); err != nil {
			t.Fatal(err)
		}
		return out.String()
	}
	if got := count(testdb.Empty(t), right); got != "0 0\n" {
		t.Errorf("without any tables: %q", got)
	}
	d := testdb.New(t)
	if got := count(d.URL, right); got != "0 0\n" {
		t.Errorf("nothing stored: %q", got)
	}
	v, err := vault.New([]byte(right))
	if err != nil {
		t.Fatal(err)
	}
	const ana = "aaaaaaaa-0000-0000-0000-000000000001"
	for _, s := range []struct {
		sql  string
		args []any
	}{
		{`insert into auth.users (id, email) values ($1, 'ana@example.test')`, []any{ana}},
		{`insert into public.app_admin (user_id) values ($1)`, []any{ana}},
		{`insert into auth.admin_codes (user_id, secret_encrypted) values ($1, $2)`,
			[]any{ana, v.Seal("authenticator "+ana, "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP")}},
		{`insert into public.ai_provider (provider, key_encrypted, key_last4) values ('openai', $1, 'wxyz')
			on conflict (provider) do update set key_encrypted = excluded.key_encrypted, key_last4 = 'wxyz'`,
			[]any{v.Seal("ai key openai", "sk-made-up-0123456789-wxyz")}},
	} {
		if _, err := d.Owner.Exec(t.Context(), s.sql, s.args...); err != nil {
			t.Fatal(err)
		}
	}
	for key, want := range map[string]string{right: "2 2\n", wrong: "0 2\n"} {
		if got := count(d.URL, key); got != want {
			t.Errorf("%q: %q, want %q", key, got, want)
		}
	}
	t.Setenv("MERINDE_DATABASE_URL", "postgres://merinde:x@127.0.0.1:1/merinde")
	if err := run(t.Context(), []string{"master-key"}, nil, &bytes.Buffer{}); err == nil {
		t.Error("no error without a database")
	}
}
