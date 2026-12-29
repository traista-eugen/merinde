#!/usr/bin/env bash
# Builds the iOS app for real iPhones and sends it to TestFlight. Mac only (needs Xcode 26 or newer).
# First time: docs/testflight.md. Uses the Apple account signed in to Xcode, so it needs no key or password.
# Usage: scripts/testflight.sh [--check]
#   --check   only build it, unsigned; needs no account and sends nothing
set -euo pipefail
cd "$(dirname "$0")/.."

check=false
case "${1:-}" in
  "") ;;
  --check) check=true ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac

stop() { echo "$1" >&2; exit 2; }
command -v xcodebuild >/dev/null || stop "xcodebuild not found: this runs on the Mac only"

archive=build/testflight/Merinde.xcarchive
log=build/testflight/log.txt
mkdir -p build/testflight
rm -rf "$archive"

# TestFlight wants a higher number every time: the day and the minute of the day, in UTC.
build=$(date -u +%Y%m%d).$((10#$(date -u +%H) * 60 + 10#$(date -u +%M)))
options=(-project ios/Merinde.xcodeproj -scheme Merinde -configuration Release -destination 'generic/platform=iOS'
  -derivedDataPath build/testflight/derived)

run() {
  if ! "$@" >>"$log" 2>&1; then
    { grep -E "error:|error " "$log" || true; } | sort -u | tail -n 15 >&2
    echo "It didn't work. Everything it said: $log" >&2
    exit 1
  fi
}
: >"$log"

if $check; then
  echo "Building, a few minutes…"
  run xcodebuild archive "${options[@]}" -archivePath "$archive" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO
  echo "It builds. Nothing was sent."
  exit 0
fi

settings=$(xcodebuild "${options[@]}" -showBuildSettings 2>>"$log") || stop "Xcode can't read the project. Open Xcode once; everything it said: $log"
setting() { sed -n "s/^ *$1 = //p" <<<"$settings" | sed -n 1p; }
team=$(setting DEVELOPMENT_TEAM)
server=$(setting MERINDE_SERVER)
[[ $team =~ ^[A-Z0-9]{10}$ ]] || stop "Set DEVELOPMENT_TEAM in ios/Config/Local.xcconfig (docs/testflight.md, step 2)"
[[ $server == https://* ]] || stop "Set MERINDE_SERVER in ios/Config/Local.xcconfig to your server's https address: a phone can't reach '${server:-nothing}'"
curl -fsS --max-time 15 -o /dev/null "$server/v1/health" || stop "$server doesn't answer. Is the server running?"
[ -z "$(git status --porcelain)" ] || stop "There are changes that aren't committed. Commit them first, so it's known what is on the phones"
git fetch -q origin main || stop "GitHub doesn't answer, so it can't be checked that this is the newest version"
[ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ] || stop "This isn't the newest version. Run: git switch main && git pull"

echo "Merinde $(setting MARKETING_VERSION) ($build), commit $(git rev-parse --short HEAD), team $team, server $server"
echo "Building, a few minutes…"
run xcodebuild archive "${options[@]}" -archivePath "$archive" -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$build"

plist=build/testflight/export.plist
cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>upload</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><true/>
</dict>
</plist>
PLIST
echo "Sending it to Apple…"
run xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$plist" -exportPath build/testflight/export -allowProvisioningUpdates
echo "Sent. Apple prepares it first; then TestFlight offers it on the phones."
