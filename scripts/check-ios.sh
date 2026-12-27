#!/usr/bin/env bash
# Builds the iOS app, runs its unit tests on a simulator and checks that every string has a Romanian text. Mac only (needs Xcode 16.3 or newer).
# Usage: scripts/check-ios.sh [--post]
#   --post   after a pass or failure, post local/ios on the checked-out (pushed) commit
# Env: IOS_SIMULATOR  simulator name; default is an iPhone on the newest iOS runtime (17+)
set -uo pipefail
cd "$(dirname "$0")/.."

post=false
[ "${1:-}" = "--post" ] && post=true

if ! command -v xcodebuild >/dev/null; then
  echo "xcodebuild not found: iOS checks run on the Mac only" >&2
  exit 2
fi

# Pick the destination by UDID, so names with brackets ("iPhone SE (3rd generation)") don't matter.
# Newest iOS runtime first (the app needs iOS 17+); IOS_SIMULATOR=<name> overrides.
pick_simulator() {
  xcrun simctl list devices available -j | python3 -c '
import json, re, sys
runtimes = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"\.iOS-(\d+)-(\d+)$", runtime)
    if not m or int(m.group(1)) < 17:
        continue
    phones = sorted((d for d in devices if d["name"].startswith("iPhone") and d.get("isAvailable", True)), key=lambda d: d["name"])
    if phones:
        runtimes.append(((int(m.group(1)), int(m.group(2))), phones[0]["name"], phones[0]["udid"]))
if runtimes:
    _, name, udid = max(runtimes, key=lambda r: r[0])
    print(name + "|" + udid)
' 2>/dev/null
}

if [ -n "${IOS_SIMULATOR:-}" ]; then
  simulator=$IOS_SIMULATOR
  destination="platform=iOS Simulator,name=$simulator"
else
  picked=$(pick_simulator)
  if [ -z "$picked" ]; then
    echo "no iPhone simulator on iOS 17 or newer is available" >&2
    exit 2
  fi
  simulator=${picked%%|*}
  destination="platform=iOS Simulator,id=${picked##*|}"
fi
echo "Simulator: $simulator"

# A status describes the commit, so it must not describe uncommitted edits.
# A changed Package.resolved only pins versions, so it doesn't block --post, but it should be committed.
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
  -destination "$destination" \
  -derivedDataPath build/ios \
  -disableAutomaticPackageResolution -skipPackageUpdates \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tail -n 40
status=${PIPESTATUS[0]}

if [ "$status" -eq 0 ]; then
  state=success
  summary="build and unit tests passed on $simulator"
  if ! python3 scripts/check-ios-strings.py; then
    status=1
    state=failure
    summary="strings without a Romanian translation"
  fi
else
  state=failure
  summary="xcodebuild failed on $simulator"
fi
echo "local/ios: $state"
$post && scripts/status.sh local/ios "$state" "$summary"
exit "$status"
