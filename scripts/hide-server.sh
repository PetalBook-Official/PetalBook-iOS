#!/bin/sh
# Runs a command, and keeps the address in TEST_SERVER out of what it prints: scripts/hide-server.sh <command> …
# The log of a run is public, and Xcode prints every setting when a step of a build fails. On a runner of GitHub, the address
# and its host are hidden in everything that comes later, too.
set -eu
[ -n "${TEST_SERVER-}" ] || exec "$@"
host=${TEST_SERVER#*://}
host=${host%%[:/]*}
# Without the address in one piece, also the port is taken away here: Xcode writes it as "\:8443".
[ "${GITHUB_ACTIONS-}" != true ] || printf '::add-mask::%s\n' "$TEST_SERVER" "$host"
said=$(mktemp)
trap 'rm -f "$said"' EXIT
status=0
"$@" > "$said" 2>&1 || status=$?
LC_ALL=C sed -E "s/$(printf %s "$host" | sed 's/[^A-Za-z0-9-]/\\&/g')(\\\\*:[0-9]+)?/<test server>/g" "$said" || echo "the output could not be shown"
exit $status
