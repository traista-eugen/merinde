#!/usr/bin/env bash
# Checks for the Go backend: format, vet, the image, migrations on a fresh Postgres, access rule tests (pgTAP),
# unit and API tests with the race detector, and the admin page's own tests. Needs Go, Node and Docker. Runs take turns through a lock, and each one removes its
# containers and data again.
# Usage: scripts/check-server.sh [--post]
#   --post  also posts the result as the local/server status of the checked-out commit, which must be pushed
set -euo pipefail

post=false
case "${1:-}" in
  "") ;;
  --post) post=true ;;
  *) echo "usage: $0 [--post]" >&2; exit 2 ;;
esac

cd "$(git rev-parse --show-toplevel)"
tested=$(git rev-parse HEAD)

# A status describes a commit, so check exactly what was pushed.
if $post; then
  if [ -n "$(git status --porcelain)" ]; then
    echo "uncommitted changes: commit and push before posting a status" >&2
    exit 1
  fi
  if [ -z "$(git branch -r --contains HEAD)" ]; then
    echo "commit $(git rev-parse --short HEAD) is not pushed yet; push first" >&2
    exit 1
  fi
fi

# One check at a time. mkdir is atomic, so only one run can create the lock.
lock=/tmp/merinde-server-check.lock
waited=0
until mkdir "$lock" 2>/dev/null; do
  # Older than 30 minutes: left behind by a run that was killed.
  if [ -n "$(find "$lock" -maxdepth 0 -mmin +30 2>/dev/null)" ]; then
    echo "removing a stale lock from: $(cat "$lock/owner" 2>/dev/null)" >&2
    rm -rf "$lock"
    continue
  fi
  if [ "$waited" -ge 1200 ]; then
    echo "gave up after 20 minutes; still running: $(cat "$lock/owner" 2>/dev/null)" >&2
    exit 1
  fi
  if [ "$waited" -eq 0 ]; then
    echo "waiting for another server check: $(cat "$lock/owner" 2>/dev/null)" >&2
  fi
  sleep 2
  waited=$((waited + 2))
done
log=$(mktemp)
# Only this project's containers and data. The name is in the file too, but COMPOSE_PROJECT_NAME would beat that.
stack() { docker compose --progress quiet --project-name merinde-check-server --file server/tests/compose.yaml "$@"; }
# shellcheck disable=SC2329 # the trap calls it
cleanup() {
  stack down --volumes --timeout 1 >/dev/null 2>&1 || true
  rm -rf "$lock" "$log"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo "$(git rev-parse --abbrev-ref HEAD) (pid $$, since $(date '+%H:%M'))" > "$lock/owner"

# step <title> <command...>: runs one check, showing its output and keeping it in $log
step() {
  echo "==> $1"
  shift
  "$@" 2>&1 | tee "$log"
}

# post_status <state> <summary>: a status goes to the commit that is checked out now, so that must still be the
# one that is tested
post_status() {
  if [ "$(git rev-parse HEAD)" != "$tested" ] || [ -n "$(git status --porcelain)" ]; then
    echo "the checkout changed during the check of ${tested:0:7}; not posting $1, run it again" >&2
    exit 1
  fi
  scripts/status.sh local/server "$1" "$2"
}

# finish <success|failure> <summary>: reports the result, posts it with --post, and exits
finish() {
  echo
  echo "local/server $1: $2"
  if $post; then
    post_status "$1" "$2"
  fi
  if [ "$1" = success ]; then
    exit 0
  fi
  exit 1
}

if $post; then
  post_status pending "running migrations and tests"
fi

in_server() { (cd server && "$@"); }
command -v go >/dev/null || finish failure "Go isn't installed (brew install go)"

command -v node >/dev/null || finish failure "Node isn't installed (brew install node)"

scripts=(scripts/check-deploy.sh scripts/check-server.sh scripts/status.sh server/deploy/merinde server/deploy/fetch-backup.sh server/deploy/tests/hook.sh server/deploy/tests/fetch.sh server/postgres/init.sh)
for script in "${scripts[@]}"; do
  step "bash -n $script" bash -n "$script" || finish failure "$script: $(head -n 1 "$log")"
done
if command -v shellcheck >/dev/null; then
  step "shellcheck" shellcheck "${scripts[@]}" || finish failure "shellcheck: see the output"
fi

unformatted=$(gofmt -l server)
[ -z "$unformatted" ] || finish failure "gofmt: $(echo "$unformatted" | tr '\n' ' ')"
step "go vet" in_server go vet ./... || finish failure "go vet: $(grep -m1 '\.go:' "$log" || echo 'see the output')"

step "the admin page's tests" node --test server/internal/admin/site_test.mjs \
  || finish failure "admin page: $(grep -m1 '^✖' "$log" || echo 'see the output')"
page_tests=$(grep -oE '(ℹ|#) pass [0-9]+' "$log" | grep -oE '[0-9]+' || true)

echo "==> building the image"
if ! stack build merinde >"$log" 2>&1; then
  tail -n 30 "$log"
  finish failure "the image didn't build"
fi

echo "==> starting Postgres"
stack down --volumes --timeout 1 >/dev/null 2>&1 || true # left behind by a run that was killed
if ! stack up --build --detach --wait >"$log" 2>&1; then
  tail -n 30 "$log"
  finish failure "Postgres didn't start (is Docker running?)"
fi

# The same address and password as in server/tests/compose.yaml.
export MERINDE_TEST_DATABASE_URL=postgres://merinde:check-only@127.0.0.1:54390/merinde
migrations=$(find server/migrations -name '*.sql' | wc -l | tr -d ' ')
# shellcheck disable=SC2329 # step calls it
migrate() { stack run --rm --no-deps -T merinde migrate; }
step "applying $migrations migrations to a fresh database" migrate \
  || finish failure "migrations failed: $(grep -m1 '^merinde:' "$log" || echo 'see the output')"
grep -q "\"applied\":$migrations}" "$log" || finish failure "not every migration was applied"
step "and again, which must change nothing" migrate || finish failure "migrating twice failed"
grep -q '"applied":0}' "$log" || finish failure "a second start applied migrations again"

# As the superuser, who may become any role; the tests then switch to the role they are about.
step "access rule tests" stack exec -T --env PGOPTIONS='--search_path=public,extensions' postgres \
  sh -c 'pg_prove --username postgres --dbname merinde /tests/*.test.sql' \
  || finish failure "access rule tests failed: $(grep -m1 -E '^# Failed test|ERROR:' "$log" | sed -E 's/^# Failed test [0-9]+: //; s/.*ERROR: *//')"
db_tests=$(grep -oE 'Tests=[0-9]+' "$log" | tail -n 1 | cut -d= -f2 || true)

go_tests() { in_server go test -race -count=1 -timeout 3m -json ./... >"$log" 2>&1; }
echo "==> Go tests, with the race detector"
if ! go_tests; then
  # Without room for the tests they fail in odd places, so say what the database had to refuse.
  stack logs --no-log-prefix postgres 2>/dev/null | grep -oE '(FATAL|PANIC): .*|.*No space left.*' | sort | uniq -c | sort -rn | head -n 5
  # Only what failed, and what it said.
  grep -E '"Output":"(.*(FAIL|panic|DATA RACE|_test\.go:|\.go:[0-9]+))' "$log" | sed -E 's/.*"Output":"//; s/(\\n)?"\}$//' | head -n 60
  finish failure "Go tests failed: $(grep '"Action":"fail"' "$log" | grep -oE '"Test":"[^"]+"' | head -n 3 | cut -d'"' -f4 | tr '\n' ' ')"
fi
grep '"Action":"pass"' "$log" | grep -v '"Test"' | sed -E 's/.*"Package":"([^"]+)".*"Elapsed":([0-9.]+).*/ok  \1  \2s/'
# Without the database these tests skip themselves, which would look like success.
if grep -q '"Action":"skip".*"Test"' "$log"; then
  finish failure "Go tests were skipped: $(grep '"Action":"skip".*"Test"' "$log" | grep -oE '"Test":"[^"]+"' | head -n 3 | cut -d'"' -f4 | tr '\n' ' ')"
fi
passed=$(grep '"Action":"pass"' "$log" | grep -c '"Test"')

finish success "$migrations migrations; ${db_tests:-?} access rule, $passed Go and ${page_tests:-?} admin page tests passed"
