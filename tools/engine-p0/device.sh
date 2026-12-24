#!/bin/sh
# The trial on a real iPhone, unlocked and on a cable: device.sh <device name or identifier>
# Needs build.sh to have run, a team in App/Local.xcconfig, and profiles for both identifiers on this Mac. It registers
# nothing with the developer account: without them it stops and says so. Results: build/device/results.jsonl, plain.jsonl.
set -eu
device=${1:?usage: device.sh <device name or identifier>}
cd "$(dirname "$0")"
id=app.petalbook.ios.enginep0; out=build/device; mkdir -p $out
app() { # app <bundle identifier> <folder> [setting…]
  bundle=$1; folder=$2; shift 2
  xcodebuild -quiet -project App/EngineP0.xcodeproj -scheme EngineP0 -configuration Release -destination generic/platform=iOS \
    -derivedDataPath build/$folder PRODUCT_BUNDLE_IDENTIFIER="$bundle" "$@" build > $out/$folder.log 2>&1 || {
    if grep -qiE 'provisioning profile|development team|no account|requires a team' $out/$folder.log; then
      echo "$bundle cannot be signed: this needs a team in App/Local.xcconfig and a profile for that identifier." >&2
      echo "Registering $id and $id.plain is for the account's owner to agree to; this script does not do it." >&2
      exit 3
    fi
    cat $out/$folder.log >&2; exit 1
  }
  xcrun devicectl device install app --device "$device" build/$folder/Build/Products/Release-iphoneos/EngineP0.app >/dev/null
}
start() { # start <bundle identifier> <operation> [phone|computer limits]: ends the one before, and gives the process number
  xcrun devicectl device process launch --terminate-existing --device "$device" --json-output $out/launch.json "$1" -- -op "$2" -limits "${3:-phone}" >/dev/null
  /usr/bin/plutil -extract result.process.processIdentifier raw -o - $out/launch.json
}
fetch() { xcrun devicectl device copy from --device "$device" --domain-type appDataContainer --domain-identifier "$1" --source Documents/results.jsonl --destination "$out/$2" >/dev/null; }
count() { fetch $id results.jsonl 2>/dev/null && grep -c "\"op\":\"$1\"" $out/results.jsonl || true; }
wait_for() { # wait_for <operation> <how many lines> <seconds>
  n=0; while [ "$(count "$1")" -lt "$2" ]; do n=$((n + 3)); [ $n -lt "$3" ] || { echo "no result of $1 after $3 s" >&2; exit 1; }; sleep 3; done
}
app $id with
app $id.plain plain SWIFT_ACTIVE_COMPILATION_CONDITIONS=NO_ENGINE
echo "1. Indexing, searching, saving, the page"
for _ in 1 2 3; do for limits in phone computer; do
  have=$(count page); start $id measure $limits >/dev/null; wait_for page $((${have:-0} + 1)) 600
done; done
echo "2. Ten starts with the engine and ten without"
for _ in 1 2 3 4 5 6 7 8 9 10; do start $id start >/dev/null; sleep 3; start $id.plain start >/dev/null; sleep 3; done
fetch $id.plain plain.jsonl
echo "3. Twenty kills in the middle of saving"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  have=$(count check)
  pid=$(start $id save-forever); sleep $((2 + n % 3))
  xcrun devicectl device process signal --device "$device" --pid "$pid" --signal SIGKILL >/dev/null
  start $id check >/dev/null; wait_for check $((${have:-0} + 1)) 60
done
fetch $id results.jsonl
echo "Done: $out"
echo "By hand: open the app, tap Sleep and wake, lock the phone for a minute, unlock it, wait 5 s. Then copy the results again."
