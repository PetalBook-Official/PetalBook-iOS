#!/bin/sh
# What a release or a prerelease would be made from: scripts/release-check.sh <release|testflight> <path to Core>
# What was made of it: scripts/check-archive.py.
set -eu
fail() { echo "error: release check: $1" >&2; exit 1; }
[ $# -eq 2 ] || fail "usage: scripts/release-check.sh <release|testflight> <path to Core>"
kind=$1
core=$(cd "$2" && pwd)
cd "$(dirname "$0")/.."
official=$(sed -n "s/^OFFICIAL = '\(https:.*\)'\$/\1/p" scripts/check-archive.py)
[ -n "$official" ] || fail "scripts/check-archive.py names no official server"
for name in TEST_SERVER SERVER_HOST DEV_ORIGIN SWIFT_ACTIVE_COMPILATION_CONDITIONS XCODE_XCCONFIG_FILE; do
  eval "[ -z \"\${$name+set}\" ]" || fail "$name is set, which can change what is built"
done
[ ! -e Config/Local.xcconfig ] || fail "Config/Local.xcconfig is there: a release takes no settings of one machine"
origin=$(/usr/bin/plutil -extract origin raw -o - build/server.json) || fail "build/server.json names no server"
[ "$origin" = "$official" ] || fail "build/server.json is not $official"
[ "$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)" = "${official#https://}" ] || fail "SERVER_HOST in Config/Base.xcconfig is not ${official#https://}"
[ -f vendor-web/version.txt ] || fail "vendor-web has no version: run scripts/web.sh with a clean Core"
pin=$(sh scripts/core-pin.sh)
case "$(git -C "$core" rev-parse HEAD)" in "$pin"*) ;; *) fail "Core is not at $pin, which engine/go.mod names" ;; esac
# The defaults of the official server, which VITE_PETALBOOK_OFFICIAL=1 compiles in. An older Core has none.
has=false
! grep -rqF 'petalbook.app/docs/content-rules/' vendor-web/assets || has=true
case "$kind" in
testflight) [ $has = false ] || fail "the interface was built for the official server: run scripts/web.sh without VITE_PETALBOOK_OFFICIAL" ;;
release)
  if [ -f "$core/web/src/lib/officialDefaults.ts" ]; then
    [ $has = true ] || fail "the interface was built without VITE_PETALBOOK_OFFICIAL=1"
  else
    echo "warning: Core $pin is older than cda91c67 and has no defaults of the official server: the first sign-in page of this release shows them only once the server has answered" >&2
  fi
  ;;
*) fail "say release or testflight" ;;
esac
echo "release check: ok"
