#!/bin/sh
# Core's web app is there, and a Release build with updates of the interface has what they need.
set -eu
fail() { echo "error: $1" >&2; exit 1; }
[ -f "$SCRIPT_INPUT_FILE_1" ] || fail "vendor-web is missing: run scripts/web.sh <path to PetalBook-Core>"
[ "$INTERFACE_UPDATES" = YES ] || exit 0
# The whole file is one version, as the app reads it.
version=$(cat "$SCRIPT_INPUT_FILE_2" 2>/dev/null || true)
if [ "$(printf '%s\n' "$version" | wc -l)" -ne 1 ] || ! printf '%s\n' "$version" | grep -qE '^[0-9]{1,9}(\.[0-9]{1,9}){0,3}$'; then
  [ "$CONFIGURATION" != Release ] || fail "vendor-web/version.txt does not name the version of Core's web: run scripts/web.sh with a clean Core that has its tags"
  echo "warning: vendor-web/version.txt is missing, so this build does without updates of the interface: run scripts/web.sh"
fi
[ "$CONFIGURATION" = Release ] || exit 0
printf %s "$INTERFACE_KEY" | grep -qE '^[0-9a-fA-F]{64}$' || fail "INTERFACE_UPDATES is on, but INTERFACE_KEY is not a key of 64 hex digits"
printf %s "$INTERFACE_LOWEST_SERIAL" | grep -qE '^[0-9]{1,15}$' || fail "INTERFACE_UPDATES is on, but INTERFACE_LOWEST_SERIAL is not a number"
