# Backend

_Plan, 2026-12-28 ([0010](decisions/0010-own-go-backend.md), [#92](https://github.com/traista-eugen/merinde/issues/92)). Until it is built, [architecture.md](architecture.md) describes the Supabase version it replaces._

## Shape

```mermaid
flowchart LR
    iOS[iOS app] -->|HTTPS| Go
    Admin[Admin website] -->|HTTPS| Go
    subgraph Server[One small server]
        Go[merinde: one Go program] --> DB[(Postgres 17)]
        Go --> Photos[Photos on disk]
    end
    Go --> AI[AI providers]
```

| Part | Choice |
|------|--------|
| HTTP | Go standard library (`net/http`), JSON under `/v1` |
| Database | `pgx`, SQL written by hand |
| HTTPS | Let's Encrypt from inside the program (`autocert`); no separate proxy |
| Admin website | The files in `admin/`, built into the program |
| Install | Docker Compose with two containers: `merinde` and `postgres` |

## Repo layout

```
server/
  cmd/merinde/     the program: serve, migrate, user, admin, backup
  internal/        auth, api, live, photos, ai
  migrations/      SQL, applied in order at start
  tests/database/  access rule tests (pgTAP)
```

`supabase/` is deleted when the last part has moved.

## Who sees what

- Database work runs in short transactions as a role that can't bypass Row Level Security, with the user's id set for that transaction only. Never wait for an AI provider or a phone inside one: read, close, call, then save in a new one.
- `auth.uid()` stays, as our own function that reads that id. The existing policies, functions and their tests move over nearly unchanged.
- Only a few named operations (sign-in, AI settings, usage counts) use a role with more rights.

## Accounts

| Topic | Design |
|-------|--------|
| Password | Argon2id; at least 8 characters; attempts limited per account and per address |
| Apple | The app sends Apple's identity token; the server checks signature, app id, expiry and nonce |
| Session | A random token. The database keeps only its hash, so a leaked backup signs nobody in. Signing out ends it at once |
| New accounts | Closed by default: `merinde user add <email>` on the server. Open sign-up needs confirmation emails first ([#52](https://github.com/traista-eugen/merinde/issues/52)). Sign in with Apple without an account is refused too. The app hides sign-up while accounts are closed |
| Admin | `merinde admin add <email>`, plus a code from an authenticator app on every admin sign-in |

## The rest

- **Live updates:** a trigger calls Postgres `NOTIFY`; the program passes it to the household's open phones over one long HTTP response (server-sent events). The message says only which list changed, and the app reads it again, as it does today.
- **Photos:** a folder per household on disk, read and written only through the API, which checks membership. Built with the receipts ([#16](https://github.com/traista-eugen/merinde/issues/16)), not in the parts below.
- **AI provider keys:** encrypted in the database with a key kept in the server's settings file. Never sent to an app or the admin website.
- **AI calls:** the same tasks, prompts, checks and provider order as in [ai-models.md](ai-models.md). A request carries an id, so sending it again after a lost answer returns the first result instead of paying twice.
- **Allergies:** one list of rules, in the backend. The app gets the result instead of keeping a second copy.
- **Backup:** every night a database dump and the photos, encrypted before a copy leaves the server, and a restore that was tried. The dump can be restored on any kind of server. The settings file holds the key for the AI provider keys, so it is kept separately, never in the same place as the dump.

## Order of work

One part at a time. Each ends with working code and tests.

| Part | Contains |
|------|----------|
| 1. Base ([#93](https://github.com/traista-eugen/merinde/issues/93)) | Program, Postgres, migrations and their tests, accounts and sessions |
| 2. Data ([#94](https://github.com/traista-eugen/merinde/issues/94)) | Household, pantry, recipes, plan, shopping list, live updates |
| 3. AI ([#95](https://github.com/traista-eugen/merinde/issues/95)) | Providers, all AI tasks, admin website and keys |
| 4. App ([#96](https://github.com/traista-eugen/merinde/issues/96)) | iOS talks to the new backend; the Supabase SDK is removed |
| 5. Server ([#97](https://github.com/traista-eugen/merinde/issues/97)) | Install, HTTPS, backup and restore; `supabase/` is deleted |
