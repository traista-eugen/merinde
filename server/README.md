# Server

The backend: one Go program and Postgres 17. Design: [docs/backend.md](../docs/backend.md). On a real server: [docs/server.md](../docs/server.md).

## Run it locally

Needs Docker. From this folder:

```bash
docker compose up --build --detach --wait
```

```bash
docker compose exec merinde /merinde user add ana@example.test
```

```bash
curl http://127.0.0.1:8080/v1/auth/sign-in --data '{"email": "ana@example.test", "password": "THE PASSWORD"}'
```

```bash
curl http://127.0.0.1:8080/v1/me --header 'Authorization: Bearer THE_TOKEN'
```

| To | Do |
|----|----|
| Look in the database | `docker compose exec -u postgres postgres psql merinde` |
| Read the log | `docker compose logs merinde` |
| Stop, keep the data | `docker compose down` |
| Start over | `docker compose down --volumes` |
| Use other ports | `MERINDE_PORT` (8080) and `MERINDE_DB_PORT` (5433); both only on 127.0.0.1 |

### With AI and the admin website, all made up

`cmd/fakeai` answers in place of the AI providers, so nothing is sent out or paid. Needs Go.

```bash
cp .env.example .env && docker compose up postgres --detach --wait
```

```bash
go run ./cmd/fakeai
```

In a second terminal:

```bash
set -a && . ./.env && set +a && go run ./cmd/merinde serve
```

In a third one, make an account and an admin of it:

```bash
set -a && . ./.env && set +a && go run ./cmd/merinde user add admin@example.test && go run ./cmd/merinde admin add admin@example.test
```

Then open <http://admin.localhost:8080>, sign in with the code left empty, and scan the QR code. A key with `refused`, `noaccess` or `nocredit` in it fails that way.

## Commands

| Command | Does |
|---------|------|
| `merinde serve` | Applies migrations, then answers requests |
| `merinde migrate` | Only applies migrations |
| `merinde health` | Asks the program that runs on this computer how it and its certificates are |
| `merinde master-key` | Prints how many of the stored secrets `MERINDE_MASTER_KEY` opens, and how many there are |
| `merinde user add <email>` | Makes an account with a confirmed email. Asks for the password without showing it, or reads one line from stdin |
| `merinde user password <email>` | Changes it and ends all the account's sessions |
| `merinde user remove <email>` | Deletes the account. Its household's data stays |
| `merinde admin add <email>` | Lets an account into the admin website. It has an hour to set up its authenticator; run it again for another hour |
| `merinde admin reset-code <email>` | For a lost phone: forgets the authenticator, ends the admin sessions, and gives an hour for a new one |
| `merinde admin remove <email>` | Takes the rights, the authenticator and the admin sessions. The account stays |

## Settings

Environment variables, checked at start.

| Variable | Default | |
|----------|---------|-|
| `MERINDE_DATABASE_URL` | none | The owner's address: `postgres://merinde:PASSWORD@HOST:5432/merinde`. Use a long random password: the program's own two logins follow from it |
| `MERINDE_LISTEN` | `127.0.0.1:8080` (`:8080` in the image) | |
| `MERINDE_SIGN_UP` | `closed` | `open` is refused until confirmation emails exist ([#52](https://github.com/traista-eugen/merinde/issues/52)) |
| `MERINDE_MASTER_KEY` | none | Encrypts the AI keys and the admins' authenticators in the database: `openssl rand -base64 32`. Without it the program doesn't start once keys are stored. **Keep a copy away from the database's backup;** if it's lost, save the AI keys again and run `reset-code` |
| `MERINDE_ADMIN_HOST` | none: website off | The admin website's host name, such as `admin.example.org`. Needs the master key |
| `MERINDE_HOST` | none: plain HTTP | The app's public name, such as `api.example.org`. Turns on HTTPS on port 443 for it and the admin website's, and port 80 for the certificates; `MERINDE_LISTEN` then does nothing |
| `MERINDE_CERTIFICATES` | `/certificates` | Folder for the certificates and their keys |
| `MERINDE_ACME_URL` | Let's Encrypt | Another certificate authority |
| `MERINDE_BACKUPS` | none | Folder of the backups, so the admin website can show the age of the last one |
| `MERINDE_PHOTOS` | none: no photos | Folder for the photos; it is made if it isn't there. New ones are refused while its disk has less than 3 GB free |
| `MERINDE_STATE` | none | Folder where `server/deploy/merinde` marks a database nobody can have used yet; the program removes the mark before it answers |
| `MERINDE_ANTHROPIC_API_KEY`, `_OPENAI_`, `_GEMINI_`, `_META_` | none | Used for a provider without a key on the admin website |
| `MERINDE_FAKE_AI_URL` | none | Development only: sends every AI request to this address on the same computer |
| `GOMEMLIMIT` | none (`96MiB` in the image) | From here on Go frees memory eagerly. Not a hard limit |
| `MERINDE_APPLE_AUDIENCE` | `app.merinde.ios` | The iOS app's bundle ID |

## Check it

```bash
scripts/check-server.sh
```

From the top folder; needs Go (`brew install go`), Node (`brew install node`) and Docker. What it runs: [workflow.md](../docs/workflow.md).

- `go test ./...` alone skips the tests that need a database. To run those by hand, start `tests/compose.yaml` and set `MERINDE_TEST_DATABASE_URL` as the script does.
- A migration that was applied somewhere is never edited: the program refuses to start. Add a new file.
- Known security holes in Go or a dependency: `go run golang.org/x/vuln/cmd/govulncheck@latest ./...`. A new Go version goes into both `go.mod` and `Dockerfile`.
