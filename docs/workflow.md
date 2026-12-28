# Workflow

## Where things live

| What | Where |
|------|-------|
| Ideas, open questions | [brainstorm.md](brainstorm.md) |
| What we're building (MVP) | [requirements.md](requirements.md) |
| Work items and their status | GitHub Issues |
| Big-picture timeline | [roadmap.md](roadmap.md) + GitHub milestones |
| Why we chose X | [decisions/](decisions/) |

## From idea to shipped

1. Capture it in `brainstorm.md`.
2. When it's in scope, write it as a user story in `requirements.md`.
3. Open an issue with the **Feature** template, set a milestone, and add the issue number back in `requirements.md`.
4. Branch as `<issue-number>-short-name`, e.g. `12-user-login`.
5. Open a PR containing `Closes #12`; merging it closes the issue.

## Building in parallel

There are no GitHub Actions. Every check runs on our own machines and reports to GitHub as a **commit status** on the PR's latest commit. A new push has no statuses yet, so every push needs fresh checks and a fresh review.

| Status | Runs on | What it checks |
|--------|---------|----------------|
| `local/ios` | the Mac | `xcodebuild` build and tests on the iOS simulator (`scripts/check-ios.sh --post`) |
| `local/backend` | the Windows PC | migrations and database tests (local Supabase in Docker), edge function tests |
| `local/server` | the Mac (Go, Node and Docker) | Go backend and the admin website in it: format, vet, image, migrations, access rule tests, unit, API and page tests (`scripts/check-server.sh --post`) |
| `local/review` | the Windows PC | independent Claude code review; `success` only when no findings are open |

A PR needs `local/review` plus the status for each part it touches: `ios/` needs `local/ios`, `server/` needs `local/server`, and `supabase/` needs `local/backend`.

### The loop

1. **Build:** one session per issue (or per area), on its own branch and worktree. iOS sessions run on the Mac over SSH; backend sessions run on the Windows PC.
2. **Test:** the builder runs its checks, posts its status with `scripts/status.sh`, and opens the PR with `Closes #n`. Builders never merge.
3. **Review:** a separate reviewer session reviews the PR, posts findings as PR comments, and sets `local/review`.
4. **Fix:** the builder addresses the comments, re-runs its checks and pushes. The new commit has no statuses, so it gets reviewed again. Repeat until clean.
5. **Merge:** the coordinating session squash-merges only when every required status on the latest commit is `success` and no findings are open.

### Posting a status

```bash
scripts/status.sh local/backend success "migrations and 42 tests passed"
```

It posts to the checked-out commit, which must already be pushed.

**Backend:** every PR that touches `supabase/` runs this on the Windows PC after pushing:

```bash
scripts/check-backend.sh --post
```

**Go backend:** every PR that touches `server/` runs `scripts/check-server.sh --post` after pushing. It takes about 20 seconds (a minute or two the first time).

- Builds the image and applies every migration with it to a fresh Postgres, twice: the second time must change nothing.
- Runs the pgTAP tests in `server/tests/database/`, then all Go tests with the race detector. A skipped test counts as a failure.
- Runs the admin page's own tests (`server/internal/admin/site_test.mjs`) with Node, which needs no packages. Go's tests check its files, headers and API.
- Uses its own Compose project (`merinde-check-server`), port 54390 and lock (`/tmp/merinde-server-check.lock`), and removes its containers and data afterwards. The local stack from `server/compose.yaml` can keep running.
- `scripts/check-deploy.sh`, after changing `server/deploy/`, `server/Dockerfile` or `internal/https`: installs the backend on a made-up server in Docker, updates, breaks and restores it. About 6 minutes, and more the first time; it posts nothing.

The Supabase check (`local/backend`), until `supabase/` is deleted:

- Starts the local Supabase stack if it isn't running (`npx supabase start`, needs Docker Desktop).
- `npx supabase db reset`: applies every migration to a fresh database.
- `npx supabase test db`: the pgTAP tests in `supabase/tests/`.
- `npx deno test supabase/functions`, if any `*_test.ts` files exist there.
- `--post` sets `local/backend` to `pending`, then `success` or `failure` with a short summary. It refuses uncommitted or unpushed work. Without `--post` it only prints the result.
- All worktrees share one stack (project `merinde`), so runs take turns through a lock at `/tmp/merinde-backend-check.lock`. A second run waits up to 20 minutes. A lock older than 30 minutes is treated as stale.
- `db reset` wipes local data, so don't keep anything you need in the local database.

### Keeping parallel branches apart

- **Xcode:** use folder-synced groups (Xcode 16) so adding files doesn't edit `project.pbxproj`.
- **Database:** one new timestamped migration per change, in `server/migrations/`; never edit a merged migration. If a later one was merged first, rename yours: the program refuses a new file that sorts before one it has applied.
- **Folders:** each area keeps to its own folders, e.g. `ios/Merinde/Features/Recipes/` and `supabase/functions/recipe-*`.
- **Shared code** (design system, shared models) changes in its own small PR, merged first.

## Labels

| Label | Use for |
|-------|---------|
| `feature` | New user-facing capability |
| `bug` | Something broken |
| `task` | Setup, tooling, refactoring, chores |
| `docs` | Documentation-only work |
| `priority: high` / `priority: low` | Unlabelled means normal priority |
| `area: …` | Added once the architecture is decided |

## Decisions

Any choice that would be hard to reverse or that someone might later ask "why?" about gets a short record: copy [decisions/0000-template.md](decisions/0000-template.md) to the next number.
