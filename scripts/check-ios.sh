#!/usr/bin/env bash
# Builds the iOS app and runs its unit tests on a simulator. Mac only (needs Xcode 16.3 or newer).
# Usage: scripts/check-ios.sh [--post]
#   --post   after a pass or failure, post local/ios on the checked-out (pushed) commit
# Env: IOS_SIMULATOR  simulator name; default is the first available iPhone
set -uo pipefail
cd "$(dirname "$0")/.."

post=false
[ "${1:-}" = "--post" ] && post=true

if ! command -v xcodebuild >/dev/null; then
  echo "xcodebuild not found: iOS checks run on the Mac only" >&2
  exit 2
fi

simulator=${IOS_SIMULATOR:-$(xcrun simctl list devices available | grep -m1 -o 'iPhone [^(]*' | sed 's/ *$//')}
if [ -z "$simulator" ]; then
  echo "no iPhone simulator available" >&2
  exit 2
fi
echo "Simulator: $simulator"

log=$(mktemp)
xcodebuild test \
  -project ios/Merinde.xcodeproj -scheme Merinde \
  -destination "platform=iOS Simulator,name=$simulator" \
  -derivedDataPath build/ios \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$log" | tail -n 40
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
rm -f "$log"
exit "$status"
