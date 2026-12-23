#!/bin/sh
# Which server each configuration takes: scripts/server-origin.test.sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
official=$(/usr/bin/plutil -extract origin raw -o - build/server.json)
run() { rm -f "$out/o"; CONFIGURATION=$1 TEST_SERVER=$2 SCRIPT_INPUT_FILE_1=build/server.json SCRIPT_OUTPUT_FILE_0="$out/o" sh scripts/server-origin.sh 2>/dev/null; }
takes() { run "$1" "$2" && grep -qF "\"$3\"" "$out/o" || { echo "failed: $1 with '$2' should take $3"; exit 1; }; }
refuses() { ! run "$1" "$2" || { echo "failed: $1 should refuse '$2'"; exit 1; }; [ ! -e "$out/o" ]; }
takes Release "" "$official"
takes Debug "" "$official"
takes Test https://test.example.com:8443 https://test.example.com:8443
refuses Release https://test.example.com
refuses Debug https://test.example.com
for bad in "" http://test.example.com https:// https://test.example.com/ https://test.example.com/a 'https://a"b'; do refuses Test "$bad"; done
echo "server-origin: all as expected"
