#!/bin/sh
# Which server each configuration takes, and that the app is signed for the same one: scripts/server-origin.test.sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
official=$(/usr/bin/plutil -extract origin raw -o - build/server.json)
# As the configurations have it, and as scripts/test-build.sh passes it in.
own=$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)
host() { case "$1" in Test*) ;; *) echo "$own"; return ;; esac; sh scripts/server-host.sh "$2" 2>/dev/null || true; }
run() { rm -f "$out/o"; CONFIGURATION=$1 TEST_SERVER=$2 SERVER_HOST=${3-$(host "$1" "$2")} SCRIPT_INPUT_FILE_1=build/server.json SCRIPT_OUTPUT_FILE_0="$out/o" sh scripts/server-origin.sh 2>/dev/null; }
takes() { run "$1" "$2" && grep -qF "\"$3\"" "$out/o" || { echo "failed: $1 with '$2' should take $3"; exit 1; }; }
refuses() { ! run "$@" || { echo "failed: $1 should refuse '$2'"; exit 1; }; [ ! -e "$out/o" ]; }
takes Release "" "$official"
takes Debug "" "$official"
takes Test https://test.example.com:8443 https://test.example.com:8443
takes TestFlight https://test.example.com:8443 https://test.example.com:8443
refuses Release https://test.example.com
refuses Debug https://test.example.com
for bad in "" http://test.example.com https:// https://test.example.com/ https://test.example.com/a 'https://a"b'; do refuses Test "$bad"; refuses TestFlight "$bad"; done
# The system lets the web sheet come back to the host of the signature alone.
refuses Release "" test.example.com
refuses Release "" ""
refuses Test https://test.example.com:8443 "$own"
refuses Test https://test.example.com:8443 test.example.com:8443
grep -qF '<string>webcredentials:$(SERVER_HOST)</string>' Config/PetalBook.entitlements || { echo "failed: the entitlements do not name the server"; exit 1; }
echo "server-origin: all as expected"
