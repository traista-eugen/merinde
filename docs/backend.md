# Backend

_Plan, 2026-12-28 ([0010](decisions/0010-own-go-backend.md), [#92](https://github.com/traista-eugen/merinde/issues/92)). Part 1 is built; the app still uses the Supabase version in [architecture.md](architecture.md) until part 4. Run it: [server/README.md](../server/README.md)._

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
  cmd/merinde/     the program: serve, migrate, user (later: admin, backup)
  internal/        api, auth, config, db (later: live, photos, ai)
  migrations/      SQL, applied in order at start
  postgres/        makes the database and its owner in a new container
  tests/database/  access rule tests (pgTAP)
```

`supabase/` is deleted when the last part has moved.

## Who sees what

- Database work runs in short transactions as a database role that can't bypass Row Level Security, with the user's id set for that transaction only. Never wait for an AI provider or a phone inside one: read, close, call, then save in a new one.
- `auth.uid()` stays, as our own function that reads that id (the setting `merinde.user_id`). Without a user, not even the catalogue is visible.
- In Go: `db.AsUser(ctx, user, func(tx db.Tx) error)`. An error undoes the whole request. Never wait for something outside the database in it: after 15 s Postgres ends the transaction.
- Only a few named operations (sign-in, AI settings, usage counts) use a role with more rights.

| Login | Used for | Can become |
|-------|----------|------------|
| `merinde` | Migrations, at start only. Owns everything; not a superuser | |
| `merinde_api` | Requests. No rights of its own | `authenticated` |
| `merinde_backend` | Accounts and sessions; later AI settings and prices | `service_role`, which skips Row Level Security but can't read accounts |

- Requests log in separately, so no SQL inside one can reach the other roles.
- **The rules don't protect against SQL injection:** SQL that someone smuggles into a request can set another user's id. So the text of every SQL statement is constant, and values are always arguments (`$1`), never put into the text.
- There is one database password, the owner's. The other two follow from it and are set at every start.
- Roles aren't part of a `pg_dump`. Restoring on a new server needs them first (`pg_dumpall --roles-only`), then `merinde migrate`, which sets passwords and the rights on the database again.

## Errors

Every answer that isn't a success looks like this, whatever the address:

```json
{"error": {"code": "wrong_credentials", "message": "Wrong email or password."}}
```

The app decides and translates by `code`, which never changes its meaning. `message` is English, for people with a log or `curl`. `X-Request-Id` finds the line in the log.

| Status | Code | When |
|--------|------|------|
| 400 | `invalid_request` | Not the JSON the address expects; a bug in the app |
| 401 | `not_signed_in` | No session, or it has ended: show the sign-in screen |
| 401 | `wrong_credentials` | Wrong email or password; never which |
| 401 | `apple_refused` | Apple's token isn't valid for this app and this sign-in |
| 403 | `email_not_confirmed` | Right password, but the address isn't confirmed |
| 403 | `sign_up_closed` | New accounts are closed. Also Sign in with Apple without an account to link to |
| 404 | `not_found` | |
| 405 | `method_not_allowed` | |
| 413 | `too_large` | |
| 429 | `too_many_attempts` | `Retry-After` says how many seconds |
| 500 | `internal` | Our fault; the log says more |
| 503 | `unavailable` | The database or Apple doesn't answer, too many sign-ins at once, or the request didn't arrive whole. Try again |

A new code goes into `server/internal/api/problem.go` and this table.

## Accounts

| Topic | Design |
|-------|--------|
| Password | Argon2id (32 MiB, 3 passes, 2 at once; with 20 waiting the next gets `unavailable`); at least 8 characters. An unknown email gets the same answer and takes as long |
| Attempts | See below; kept in memory, so a restart forgives |
| Apple | The app sends Apple's identity token and the raw nonce; the server checks signature, app id, expiry and nonce. Apple's keys are read once a day |
| Linking | Apple's id finds the account. The first time, a confirmed account with the same email is linked, if Apple says the email is verified. "Hide My Email" gives another address, so it doesn't link |
| Session | A random token of 256 bits. The database keeps only its hash, so a leaked backup signs nobody in. It ends at sign-out, after 90 days without use, a year after signing in, and with every password change |
| New accounts | Closed by default: `merinde user add <email>` on the server. Open sign-up needs confirmation emails first ([#52](https://github.com/traista-eugen/merinde/issues/52)); until then the program refuses to start with it. The app hides sign-up while accounts are closed |
| Admin (part 3) | `merinde admin add <email>`, plus a code from an authenticator app on every admin sign-in (`auth.sessions.second_factor_at`) |

| Address | Sends | Gets |
|---------|-------|------|
| `POST /v1/auth/sign-in` | `email`, `password` | `token`, `user` |
| `POST /v1/auth/apple` | `identity_token`, `nonce` (the raw one) | `token`, `user` |
| `POST /v1/auth/sign-up` | | `sign_up_closed` |
| `POST /v1/auth/sign-out` | the token | 204, also when the session had ended |
| `GET /v1/me` | the token | `id`, `email` (null when Apple gave none) |
| `GET /v1/health` | | `{"status": "ok"}`, or `unavailable` without the database |

The token goes into `Authorization: Bearer <token>`.

| Limit on attempts | At once | Then |
|-------------------|---------|------|
| One address, everything together | 30 | one every 10 s |
| The same for an IPv6 /56, /48 | 60, 120 | one every 5 s, 2.5 s |
| One account from one address | 10 wrong | one every 6 min |
| The same for an IPv6 /56, /48 | 12, 15 wrong | one every 5.5 min, 5 min |
| One account from everywhere | 40 wrong | one every 30 s |

- One customer of a provider, up to a whole /48, can't use up an account's limit, so they can't lock the owner out. Nor can two. From three on they can for a while (five: about half an hour), and it takes ten to keep it locked, or twelve IPv4 addresses. It's over 30 s after they stop. Guessers in the owner's own /48 can keep them out at a new address there. In both cases the owner still gets in where they signed in since the last start, or where a phone of theirs is signed in (`auth.sessions.last_used_from`, written at sign-in and about once a day). Phones that are signed in notice nothing. Only the limit on everything together, which counts requests of any kind, can still be used up by neighbours in the same /48.
- An address is what the connection comes from; the first 64 bits for IPv6. **For part 5:** Docker must pass on the real one. Behind a proxy, or Docker's own forwarding, everyone would share one limit.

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
