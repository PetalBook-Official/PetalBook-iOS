#!/bin/sh
# Builds Core's web app and puts it where the app takes it from: scripts/web.sh <path to Core>
set -eu
core=$(cd "${1:?usage: scripts/web.sh <path to Core>}" && pwd)
here=$(cd "$(dirname "$0")/.." && pwd)
(cd "$core/web" && npm run build)
rsync -a --delete "$core/web/dist/" "$here/vendor-web/"
# The entries of the bar at the bottom, which the app draws: one list for the web and the apps.
entries="$core/web/src/lib/navEntries.json"
[ ! -f "$entries" ] || cp "$entries" "$here/vendor-web/"
echo "vendor-web: Core $(git -C "$core" describe --always --dirty)"
