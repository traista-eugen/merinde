#!/usr/bin/env bash
# Checks for the admin website: format, lint, types and tests (Deno). Needs no Supabase stack.
# Usage: scripts/check-admin.sh [--post]
#   --post  also posts the result as the local/admin status of the checked-out commit, which must be pushed
set -euo pipefail

post=false
case "${1:-}" in
  "") ;;
  --post) post=true ;;
  *) echo "usage: $0 [--post]" >&2; exit 2 ;;
esac

cd "$(git rev-parse --show-toplevel)"
if $post && [ -n "$(git status --porcelain)" ]; then
  echo "uncommitted changes: commit and push before posting a status" >&2
  exit 1
fi

export NO_COLOR=1
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
npx --yes deno --version >/dev/null # download it once, before the checks run side by side

npx --yes deno fmt --check admin >"$logs/format" 2>&1 & format=$!
npx --yes deno lint admin >"$logs/lint" 2>&1 & lint=$!
npx --yes deno check admin/build.ts admin/dev.ts >"$logs/types" 2>&1 & types=$!
npx --yes deno test --allow-read=admin admin >"$logs/tests" 2>&1 & tests=$!

failed=""
for name in format lint types tests; do
  if wait "${!name}"; then
    echo "==> $name: ok"
  else
    echo "==> $name: failed"
    cat "$logs/$name"
    failed="$failed $name"
  fi
done

if [ -z "$failed" ]; then
  state=success
  summary="$(grep -oE '[0-9]+ passed' "$logs/tests" | tail -n 1 | cut -d' ' -f1) admin website tests passed"
else
  state=failure
  summary="failed:$failed"
fi
echo "local/admin $state: $summary"
if $post; then
  scripts/status.sh local/admin "$state" "$summary"
fi
[ "$state" = success ]
