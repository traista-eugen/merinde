#!/usr/bin/env bash
# Builds the iOS app and runs its unit tests on a simulator. Mac only (needs Xcode 16.3 or newer).
# Usage: scripts/check-ios.sh [--post]
#   --post   after a pass or failure, post local/ios on the checked-out (pushed) commit
# Env: IOS_SIMULATOR  simulator name; default is the last available iPhone (newest runtime)
set -uo pipefail
cd "$(dirname "$0")/.."

post=false
[ "${1:-}" = "--post" ] && post=true

if ! command -v xcodebuild >/dev/null; then
  echo "xcodebuild not found: iOS checks run on the Mac only" >&2
  exit 2
fi

# simctl lists runtimes oldest first, so the last iPhone is on the newest runtime (the app needs iOS 17+).
simulator=${IOS_SIMULATOR:-$(xcrun simctl list devices available | grep -o 'iPhone [^(]*' | tail -n 1 | sed 's/ *$//')}
if [ -z "$simulator" ]; then
  echo "no iPhone simulator available" >&2
  exit 2
fi
echo "Simulator: $simulator"

# A status describes the commit, so it must not describe uncommitted edits.
# Xcode writes Package.resolved on the first package resolve; it only pins versions, so it
# doesn't block --post, but it should be committed.
resolved=ios/Merinde.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
if $post && [ -n "$(git status --porcelain -- . ":!$resolved")" ]; then
  echo "uncommitted changes: commit and push first, then re-run with --post" >&2
  exit 2
fi
if [ -n "$(git status --porcelain -- "$resolved")" ]; then
  echo "note: commit $resolved/Package.resolved so package versions are pinned" >&2
fi

xcodebuild test \
  -project ios/Merinde.xcodeproj -scheme Merinde \
  -destination "platform=iOS Simulator,name=$simulator" \
  -derivedDataPath build/ios \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tail -n 40
status=${PIPESTATUS[0]}

if [ "$status" -eq 0 ]; then
  state=success
  summary="build and unit tests passed on $simulator"
else
  state=failure
  summary="xcodebuild failed on $simulator"
fi
echo "local/ios: $state"
$post && scripts/status.sh local/ios "$state" "$summary"
exit "$status"
