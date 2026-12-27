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
| `local/admin` | any computer | format, lint, types and tests of the admin website |
| `local/review` | the Windows PC | independent Claude code review; `success` only when no findings are open |

A PR needs `local/review` plus the status for each part it touches: `ios/` needs `local/ios`, `supabase/` needs `local/backend`, and `admin/` needs `local/admin`.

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

**Admin website:** every PR that touches `admin/` runs `scripts/check-admin.sh --post` after pushing. It needs only Node, no Supabase stack.

The backend check:

- Starts the local Supabase stack if it isn't running (`npx supabase start`, needs Docker Desktop).
- `npx supabase db reset`: applies every migration to a fresh database.
- `npx supabase test db`: the pgTAP tests in `supabase/tests/`.
- `npx deno test supabase/functions`, if any `*_test.ts` files exist there.
- `--post` sets `local/backend` to `pending`, then `success` or `failure` with a short summary. It refuses uncommitted or unpushed work. Without `--post` it only prints the result.
- All worktrees share one stack (project `merinde`), so runs take turns through a lock at `/tmp/merinde-backend-check.lock`. A second run waits up to 20 minutes. A lock older than 30 minutes is treated as stale.
- `db reset` wipes local data, so don't keep anything you need in the local database.

### Keeping parallel branches apart

- **Xcode:** use folder-synced groups (Xcode 16) so adding files doesn't edit `project.pbxproj`.
- **Database:** one new timestamped migration per change; never edit a merged migration.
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
