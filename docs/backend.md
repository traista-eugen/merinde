# Backend

_Plan, 2026-12-28 ([0010](decisions/0010-own-go-backend.md), [#92](https://github.com/traista-eugen/merinde/issues/92)). All five parts are built: the app runs on it. Run it: [server/README.md](../server/README.md). Put it on a server: [server.md](server.md)._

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
| Admin website | Plain files in `server/internal/admin/site`, built into the program, under their own host name |
| Install | Docker Compose with two containers, `merinde` and `postgres`, set up by one script ([0012](decisions/0012-one-server-installed-by-a-script.md)) |

## Repo layout

```
server/
  cmd/merinde/     the program: serve, migrate, health, user, admin
  cmd/fakeai/      made-up AI providers for development; not in the image
  deploy/          the script for a real server, its Compose file, and its tests
  internal/        admin, ai, allergy, api, auth, config, db, https, live, nutrition, photos, vault
  migrations/      SQL, applied in order at start
  postgres/        makes the database and its owner in a new container
  tests/database/  access rule tests (pgTAP)
```

## Who sees what

- Database work runs in short transactions as a database role that can't bypass Row Level Security, with the user's id set for that transaction only. Never wait for an AI provider or a phone inside one: read, close, call, then save in a new one.
- `auth.uid()` stays, as our own function that reads that id (the setting `merinde.user_id`). Without a user, not even the catalogue is visible.
- In Go: `db.AsUser(ctx, user, func(tx db.Tx) error)`. An error undoes the whole request. Never wait for something outside the database in it: after 15 s Postgres ends the transaction.
- Only a few named operations (sign-in, AI settings, usage counts) use a role with more rights.

| Login | Used for | Can become |
|-------|----------|------------|
| `merinde` | Migrations, at start only. Owns everything; not a superuser | |
| `merinde_api` | Requests. No rights of its own | `authenticated` |
| `merinde_backend` | Accounts, sessions and admin codes; as `service_role`, AI settings and records, later prices | `service_role`, which skips Row Level Security but can't read accounts |

- Requests log in separately, so no SQL inside one can reach the other roles.
- **The rules don't protect against SQL injection:** SQL that someone smuggles into a request can set another user's id. So the text of every SQL statement is constant, and values are always arguments (`$1`), never put into the text. In requests the compiler checks it: `db.Tx` takes a `db.SQL`, which a constant becomes by itself and a string made at run time doesn't.
- There is one database password, the owner's. The other two follow from it and are set at every start.
- Roles aren't part of a `pg_dump`, so a backup has them in a second file, without passwords. Starting the program sets the passwords and the rights on the database again.

## Errors

Every answer that isn't a success looks like this, whatever the address:

```json
{"error": {"code": "wrong_credentials", "message": "Wrong email or password."}}
```

The app decides and translates by `code`, which never changes its meaning. `message` is English, for people with a log or `curl`. `X-Request-Id` finds the line in the log.

| Status | Code | When |
|--------|------|------|
| 400 | `invalid_request` | Not the JSON the address expects; a bug in the app |
| 400 | `text_too_long`, `ai_refused` | A text for the AI is over its limit, or the AI won't answer it. The person must change it |
| 401 | `not_signed_in` | No session, or it has ended: show the sign-in screen |
| 401 | `wrong_credentials` | Wrong email or password; never which |
| 401 | `apple_refused` | Apple's token isn't valid for this app and this sign-in |
| 403 | `no_household` | Signed in, but in no household. No other 403 is possible once signed in |
| 403 | `email_not_confirmed` | Right password, but the address isn't confirmed |
| 403 | `sign_up_closed` | New accounts are closed. Also Sign in with Apple without an account to link to |
| 404 | `not_found` | No such address |
| 404 | `gone` | The thing isn't there (any more), or belongs to others; never which |
| 404 | `unknown_product` (with an `id`) | See [api.md](api.md) |
| 404 | `invalid_invite` | |
| 405 | `method_not_allowed` | |
| 409 | `changed`, `already_in_household`, `owner_only`, `last_variant`, `receipt_exists` (with an `id`) | See [api.md](api.md) |
| 409 | `update_app` | Someone has their own dish at a meal, which this older app can't show. See [api.md](api.md#meal-plan) |
| 409 | `stopped` | The phone stopped this AI request |
| 413 | `too_large` | Too much in one request, or a photo over its limits |
| 429 | `too_many_attempts` | `Retry-After` says how many seconds |
| 429 | `ai_busy` | Two AI requests of the household are running |
| 500 | `internal` | Our fault; the log says more |
| 502 | `invalid_output` | The AI answered nonsense, twice. Try again |
| 503 | `ai_unavailable` | No AI provider answers, or none is set up |
| 503 | `unavailable` | The database or Apple doesn't answer, too many sign-ins or AI requests at once, or the request didn't arrive whole. Try again |
| 504 | `timeout` | The AI took too long. Try again |
| 507 | `no_space` | Less than 3 GB of the disk is free: no new photos. Try again much later |

A new code goes into `server/internal/api/problem.go` and this table.

**The database's errors** become codes in one place, `problemForPostgres`:

| Kind | Code |
|------|------|
| Can never work: a bad value, a missing row | `invalid_request`, `gone` |
| Someone was faster | `changed` |
| May work in a moment: lost connection, deadlock, time limit | `unavailable` |
| "Not allowed" (42501) and everything else | `internal`: handlers ask who someone is first, so this is our mistake, and the app must not take it for a refusal and drop what it wanted to save |

## Household data

Addresses: [api.md](api.md).

- Handlers call `s.asMember(w, r, session, work)`: one transaction as the user, with their household looked up. Read the body before it, so a slow phone holds no connection.
- Row Level Security is the guard. Queries name the household as well, for clarity and speed.
- Rules that more than one request needs, or that need a lock, are SQL functions; plain reads and writes are in Go.
- **One lock per variant:** whoever adds a `recipe_version` first locks the `recipe_variant` row (`for update`), then takes the highest number plus one. Step times need no lock: they go into the version they were asked for, `where step_times is null`, so the first ones stay.
- **Photos follow by themselves:** triggers on `recipe_version` give a new version the photos of the one before ([rules](recipe-photos.md#when-the-recipe-changes)). Locks are taken in this order: recipe, variant, photo.
- `TestNobodyElseGetsIn` calls every address signed out, without a household and from another one, and fails for an address that isn't in its list.

## Live updates

| Step | Where |
|------|-------|
| Triggers call `NOTIFY merinde_live` on commit with the table and the household; many rows of one change are one message | migrations `20261228160000_live_updates.sql` and, for the usual meal times, `20261229140000_ready_by.sql`, for estimates `20261230120000_nutrition.sql`, for goals and parts `20261231120000_calorie_goal.sql`, and for photos on recipes `20261231230000_recipe_photos.sql` |
| One connection outside the pools listens, asks every 30 s of silence whether it is still there, and opens again after a second | `internal/db/listen.go` |
| The hub passes it on. News for a phone adds up while it is sending, so a slow one costs no memory | `internal/live` |
| The stream itself, which holds no database connection | `internal/api/live.go` |

- **After a gap** every phone gets `connected` again and reads everything.
- **A stream ends** when the session ends (sign-out, new password, account removed: a trigger says so), when the user leaves the household, when the phone doesn't take what is sent for 10 s (only while sending: with HTTP/2 a deadline would also end a quiet stream), at shutdown, and as the oldest of more than 10 of one user. Every 10 minutes it looks by itself, because nothing says when a session gets too old.
- A phone that vanishes without a word is noticed when the system gives up on a ping, which can take some minutes.
- **Measured** (2026-12-28, in Docker, 10 open streams, 2,000 list items): the program 21 MB, Postgres 68 MB; a change reached every phone within 0.15 s.
- Anything between the phone and the program must not collect the answer before passing it on, nor cut connections that are quiet for less than 25 s.

## Accounts

| Topic | Design |
|-------|--------|
| Password | Argon2id (32 MiB, 3 passes, 2 at once; with 20 waiting the next gets `unavailable`); at least 8 characters. An unknown email gets the same answer and takes as long |
| Attempts | See below; kept in memory, so a restart forgives |
| Apple | The app sends Apple's identity token and the raw nonce; the server checks signature, app id, expiry and nonce. Apple's keys are read once a day |
| Linking | Apple's id finds the account. The first time, a confirmed account with the same email is linked, if Apple says the email is verified. "Hide My Email" gives another address, so it doesn't link |
| Session | A random token of 256 bits. The database keeps only its hash, so a leaked backup signs nobody in. It ends at sign-out, after 90 days without use, a year after signing in, and with every password change |
| New accounts | Closed by default: `merinde user add <email>` on the server. Open sign-up needs confirmation emails first ([#52](https://github.com/traista-eugen/merinde/issues/52)); until then the program refuses to start with it. The app hides sign-up while accounts are closed |
| Admin | `merinde admin add <email>` on the server, plus a code from an authenticator app at every sign-in: [Admin website](#admin-website) |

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

- One customer of a provider, up to a whole /48, can't use up an account's limit, so they can't lock the owner out. Nor can two. From three on they can for a while (five: about half an hour), and it takes ten to keep it locked, or twelve IPv4 addresses. It's over 30 s after they stop. Guessers in the owner's own /48 can keep them out at a new address there. In both cases the owner still gets in where they signed in since the last start, or where a phone of theirs is signed in (`auth.sessions.last_used_from`, written at sign-in and about once a day). Phones that are signed in notice nothing. Only the limit on everything together, which counts every sign-in, Apple sign-in and sign-up, can still be used up by neighbours in the same /48.
- An address is what the connection comes from; the first 64 bits for IPv6. So on a real server nothing may stand in between: behind a proxy, or Docker's own forwarding, everyone could share one limit. That is why the containers use the server's own network.

## Admin website

Decision: [0011](decisions/0011-admin-sign-in-and-keys.md). What it does: [architecture.md](architecture.md#web-admin).

| Topic | Design |
|-------|--------|
| Address | `MERINDE_ADMIN_HOST`. Only that name shows the website, and it has no `/v1` |
| Sign-in | Password (the same limits as the app's), then six digits (TOTP, RFC 6238), every time |
| First time | After `merinde admin add`, for one hour: every right password gets a new QR code, and the one before stops working, until a first code is accepted. Only then is it set up, so do both at once. If a set-up suddenly stops working, someone else has the password: change it and run `merinde admin reset-code` |
| Codes | One step early or late is fine; each works once; 5 wrong, then one every 10 minutes per admin. The secret is encrypted with the master key |
| Session | Ends after 30 minutes without use, after 8 hours, with a new password, `reset-code` or `remove`. Only its hash is stored, apart from the app's (`auth.admin_sessions`) |
| Cookie | `__Host-`, HttpOnly, Secure, SameSite=Strict |
| Requests from other sites | Refused: the `Origin` must be exactly the website's own, and the body JSON |
| Who may | Each database function asks `app_admin` again. The running program can't add an admin; only the database's owner can |
| Page | Headers forbid anything from another address, inline code and frames |

- `POST /api/sign-in`, `code`, `touch`, `sign-out`, and `settings` with an `action` (`internal/admin/settings.go`). Not for the app.

## AI requests

Providers, order and prompts: [ai-models.md](ai-models.md#gateway). Addresses: [api.md](api.md#ai).

| Rule | How |
|------|-----|
| Paid for once | `ai_request` keeps the phone's id with the answer for a day, per user. The same id waits for the first one or gets its answer; what is saved and the answer are one transaction. A failed one can be tried again |
| A phone that hangs up | The work goes on and is saved |
| Stop | `ai_request` marks the id as stopped, then the call to the provider is cut off. What still comes back is counted in `ai_usage` and thrown away; a cut-off call is there without tokens |
| At once | 2 per household (`ai_busy`), 6 in total (`unavailable`), each up to 150 s |
| While waiting | No database connection is held. What was read is checked again before saving: the version, who is in the household, the meals |
| Stopping the program | Waits up to 25 s. What isn't done by then is cut off and may be asked, and paid, again |

- **Which provider** gets a request is the admin's choice alone. The AI keys in the server's settings count for a provider without a key of its own, and choose one only while no order was ever saved. No chosen provider can be used (such as with a wrong master key), or the choice can't be read since the start or the last change: `ai_unavailable`, with the reason in the log and lost keys marked on the website.
- **Keys** are encrypted with AES-256-GCM under `MERINDE_MASTER_KEY`, each with a fresh nonce and bound to its provider. The program refuses to start when keys are stored and that key is missing.
- **Measured** (2026-12-28, in Docker, made-up provider): the program 7 MB when idle, 10 MB with 6 requests waiting. A password check adds 32 MB for a moment.

## Photos

Addresses: [api.md](api.md#photos). Why, and how recipes plug in: [recipe-photos.md](recipe-photos.md#3-storage). Code: `internal/photos` (files), `internal/api/photos.go`, and `recipe_photos.go` for those on recipes.

| Topic | Design |
|-------|--------|
| Files | `<MERINDE_PHOTOS>/<household>/<id>.jpg` and `<id>.small.jpg`. Written under another name, synced, then renamed; they never change |
| What counts | The row in `photo`, which comes after the files. No row: nobody can open it |
| Who may | Row Level Security on `photo`, asked for every picture. The id is unique only within a household, so sending a taken id tells nothing |
| Checked before decoding | Size in pixels, kind of JPEG, number of passes, orientation. Only parts it knows are let through, and Go must read the same size. Then everything is written anew from the pixels |
| Memory | At most 8 uploads at once and 2 per person, one at work at a time, from the look whether it is there to its row |
| Little space | Under 3 GB free: `no_space`, on the admin website and in `merinde status` |
| Clean-up | Every hour `delete_unused_photos()` deletes rows nothing shows, a day after they were sent. `private.photo_is_used()` says which: for recipes the covers, and the steps of every version |
| Deleting files | Never by the program, only by `merinde backup` ([below](#on-a-real-server)) |

**Measured** (2026-12-30, in Docker on a Mac, with the program's limit of 256 MB):

| Largest picture allowed: 2048 × 2048, colours in full size, 3.9 MB | |
|-|-|
| One: answered in; most memory | 0.3 s; 70 MB |
| Eight at once: the last one answered in; most memory | 2.2 s; 154 MB, of which 56 MB is file cache |
| A made-up picture like a photo, 2048 × 2048: stored; its small copy | 0.8 MB; 33 KB |
| A backup with 300 new photos of 0.5 MB; the next one, with none | 4.3 s; 1.9 s |

## The rest

- **Photos of receipts:** 6 arrive at once and one per person, each within a minute, refused ones too; only members. We don't keep them ([0014](decisions/0014-what-receipts-share.md)).
- **Allergies:** one list of rules, in the backend (`internal/allergy`). The app gets the result with every recipe, instead of keeping a second copy.

## On a real server

For the person who runs it: [server.md](server.md). Why: [0012](decisions/0012-one-server-installed-by-a-script.md). Everything is in `server/deploy/`; `scripts/check-deploy.sh` tries it for real.

| Topic | Design |
|-------|--------|
| HTTPS | `internal/https`: `autocert` for both names, renewed 30 days before the end. Port 80 answers the authority and otherwise leads to HTTPS |
| Asking for a certificate | Only by the program itself, never because a visitor asks for a name, and only after the name led to this server on every address. After a refusal it waits 30 minutes |
| Network | Both containers on the server's own; Postgres on 127.0.0.1 with a password; `ufw` lets in SSH, 80 and 443 |
| Containers | Not root, read-only, no capabilities, a limit on memory and processes; logs of at most 3 × 10 MB each |
| Logs | No addresses, emails, tokens or texts. Go's own messages about broken connections have the visitor's address, so `https.ErrorLog` drops them |
| Firewall | Allows the ports SSH really listens on (its own or systemd's), and isn't turned on when none is found |
| Secrets | Made at install, in `/etc/merinde/settings` (root only). The backups' key is shown once and used only after it was pasted back; until then there are no backups, and `status` says so |
| Backup | Every night: `pg_dump`, read back once, with the roles and the version, encrypted with `age`. Kept 14 days after a newer one was made |
| Photos in it | Each is encrypted once, as a file in `/var/backups/merinde/photos`, and never copied again. `<backup>.photos` lists the ones a backup needs, read from the saved database itself. The order: database, photos, list, and the backup's own file last, so a cut-off one doesn't count |
| Little room for photos | A backup leaves 1 GB of the disk free. Below that it has all the data but not the newest photos, says so and counts as failed; no original is deleted, and an older database isn't dropped for it |
| Damaged pictures | The database knows each picture's size in bytes. One that differs isn't copied, `merinde status` counts it, and a restore takes the good copy instead. A phone that sends the photo again puts it right too. A damaged small copy is noticed only when it is empty |
| The photos' key | One per server, in the settings and inside every backup. So a new backup key, or a restore with another one, leaves the copies as they are |
| Deleting photos | Only `merinde backup`, after the new one is made. A copy goes when no list names it. The original goes a day after it was written, if its row is gone and there is no other database: never during an update or a restore, or while an older database isn't saved |
| A missing backup | The admin website and `merinde status` warn after a day and a half; `fetch-backup.sh` too |
| Restore | Into a new database while the app goes on with the old one. `merinde master-key` says whether the typed key opens what is stored there; a wrong one is refused. Without one: AI off until the keys are saved again, and `merinde admin reset-code`. Photos that aren't on the server come from the folder `photos` next to the file or from its own copies, before anything is swapped; what is there is replaced only when it is damaged. Missing ones are counted, and someone is asked; their rows stay, so a phone can send them again |
| Update | Backup, build, stop, copy the database, start the new one on the copy. Not healthy within 3 minutes: the old database, program, Postgres image and settings come back. Refused when there is no room for two more copies of the database, or when files in the checkout were edited by hand |
| Changing over | For both the same: the new database is made as `merinde_new`, and one transaction swaps the names. A folder with the settings and version from before is there from the first step to the last, so every command can tell after a power cut whether to finish or to go back. The table of states is in `server/deploy/merinde` |
| Was the new one used? | `$DATA/state/unused` is made before the swap, and `merinde serve` removes it before it answers anyone (`MERINDE_STATE`); it doesn't answer if it can't. Without the mark nothing goes back later on, except `merinde repair` with someone's typed answer. An update or restore that is still running does go back when the new version isn't healthy within 3 minutes, also if it has answered someone; that data is saved and reported |
| A cut-off `git checkout` | The next one waits for a git still at work, removes stale locks, and starts over with `--force`. Meanwhile the command `merinde` is a copy in `$DATA/checkout`, because the script itself is among the files. Not on a full disk |
| What was replaced | Dropped after an update, whose copy runs. After a restore, or when going back, renamed and dropped only once it is saved as `aside-<time>.tar.age`, for the server's backup key and the one before it. If people could have used it, `aside-<time>.unconfirmed` lies next to it: `status` and the admin website name the file, and it isn't deleted, until `merinde confirm` |
| Health | `merinde health` asks `http://127.0.0.1/v1/health`, which only this computer can. A missing certificate doesn't make the program unhealthy |

**Measured** (2026-12-28, Ubuntu 24.04 in Docker, with the containers' limits):

| | Idle | Most |
|-|------|------|
| `merinde` (limit 256 MB) | 13 MB | 100 MB, with 28 sign-ins at once |
| Postgres (limit 384 MB) | 37 MB | 128 MB, with its file cache |
| Docker itself | 120 MB | |
| Disk: images and what building left | 2.6 GB | |
| Disk: an empty database; a backup of it | 49 MB; 0.25 MB | |

- Installing and updating worked with 1 GB of memory and swap. So 1 GB is enough, and 2 GB leaves room.
- Disk: Ubuntu 3 GB, swap 2 GB, Docker 3 to 5 GB. 20 GB leaves about 10 for the database, its copy during an update, backups and photos.

## Order of work

One part at a time. Each ends with working code and tests.

| Part | Contains |
|------|----------|
| 1. Base ([#93](https://github.com/traista-eugen/merinde/issues/93)) | Program, Postgres, migrations and their tests, accounts and sessions |
| 2. Data ([#94](https://github.com/traista-eugen/merinde/issues/94)) | Household, pantry, recipes, plan, shopping list, live updates |
| 3. AI ([#95](https://github.com/traista-eugen/merinde/issues/95)) | Providers, all AI tasks, admin website and keys |
| 4. App ([#96](https://github.com/traista-eugen/merinde/issues/96)) | iOS talks to the new backend; the Supabase SDK is removed |
| 5. Server ([#97](https://github.com/traista-eugen/merinde/issues/97)) | Install, HTTPS, backup and restore; `supabase/` was deleted |
