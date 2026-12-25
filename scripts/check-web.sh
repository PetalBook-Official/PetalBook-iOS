#!/bin/sh
# Core's web app is there, and a Release or Test build with updates of the interface has what they need.
set -eu
fail() { echo "error: $1" >&2; exit 1; }
[ -f "$SCRIPT_INPUT_FILE_1" ] || fail "vendor-web is missing: run scripts/web.sh <path to PetalBook-Core>"
[ "$INTERFACE_UPDATES" = YES ] || exit 0
# The whole file is one version, as the app reads it.
version=$(cat "$SCRIPT_INPUT_FILE_2" 2>/dev/null || true)
if [ "$(printf '%s\n' "$version" | wc -l)" -ne 1 ] || ! printf '%s\n' "$version" | grep -qE '^[0-9]{1,9}(\.[0-9]{1,9}){0,3}$'; then
  [ "$CONFIGURATION" = Debug ] || fail "vendor-web/version.txt does not name the version of Core's web: run scripts/web.sh with a clean Core that has scripts/interface"
  echo "warning: vendor-web/version.txt is missing, so this build does without updates of the interface: run scripts/web.sh"
fi
[ "$CONFIGURATION" != Debug ] || exit 0
for name in INTERFACE_KEY INTERFACE_RESERVE_KEY; do
  eval "key=\${$name-}"
  printf %s "$key" | grep -qE '^[0-9a-fA-F]{64}$' || fail "INTERFACE_UPDATES is on, but $name is not a key of 64 hex digits"
done
[ "$(printf %s "$INTERFACE_KEY" | tr A-F a-f)" != "$(printf %s "$INTERFACE_RESERVE_KEY" | tr A-F a-f)" ] ||
  fail "INTERFACE_UPDATES is on, but INTERFACE_RESERVE_KEY is the same key as INTERFACE_KEY"
printf %s "$INTERFACE_LOWEST_SERIAL" | grep -qE '^[0-9]{1,15}$' || fail "INTERFACE_UPDATES is on, but INTERFACE_LOWEST_SERIAL is not a number"
