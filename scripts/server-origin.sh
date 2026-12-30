#!/bin/sh
# Compiles the server's origin into the app, so nothing at run time can point the app at another server.
# It is the one in build/server.json. Only the configurations Test and TestFlight take another, TEST_SERVER, and need it.
set -eu
fail() { echo "error: $from: $1" >&2; exit 1; }
if [ "$CONFIGURATION" = Test ] || [ "$CONFIGURATION" = TestFlight ]; then
  from=TEST_SERVER
  origin=${TEST_SERVER-}
  [ -n "$origin" ] || fail "a test build needs the address of its server: scripts/test-build.sh <address>"
else
  from=build/server.json
  [ -z "${TEST_SERVER-}" ] || fail "TEST_SERVER is for the configurations Test and TestFlight only, not for $CONFIGURATION"
  origin=$(/usr/bin/plutil -extract origin raw -o - "$SCRIPT_INPUT_FILE_1")
fi
case "$origin" in
  *[!A-Za-z0-9.:/-]*) fail "not a plain origin" ;;
  https://*/* | https://:* | https://) fail "an origin has a host and no path" ;;
  https://*) ;;
  *) fail "the origin must be https" ;;
esac
# Without it the system does not let the web sheet come back to the app.
host=${origin#https://}
host=${host%%:*}
[ "${SERVER_HOST-}" = "$host" ] || fail "the app is signed for SERVER_HOST '${SERVER_HOST-}', but its server is $host"
new=$(printf 'enum BuiltOrigin {\n    static let server = "%s"\n}' "$origin")
# Runs with every build, and leaves an equal file alone, so that nothing is compiled again for it.
[ "$new" = "$(cat "$SCRIPT_OUTPUT_FILE_0" 2>/dev/null || true)" ] || printf '%s\n' "$new" > "$SCRIPT_OUTPUT_FILE_0"
