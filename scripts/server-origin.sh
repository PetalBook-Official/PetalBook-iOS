#!/bin/sh
# Compiles the origin in build/server.json into the app, so nothing at run time
# can point the app at another server.
set -eu
origin=$(/usr/bin/plutil -extract origin raw -o - "$SCRIPT_INPUT_FILE_1")
case "$origin" in
  *[!A-Za-z0-9.:/-]*) echo "error: build/server.json: not a plain origin" >&2; exit 1 ;;
  https://*/* | https://:* | https://) echo "error: build/server.json: an origin has a host and no path" >&2; exit 1 ;;
  https://*) ;;
  *) echo "error: build/server.json: the origin must be https" >&2; exit 1 ;;
esac
printf 'enum BuiltOrigin {\n    static let server = "%s"\n}\n' "$origin" > "$SCRIPT_OUTPUT_FILE_0"
