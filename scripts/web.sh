#!/bin/sh
# Builds Core's web app and puts it where the app takes it from: scripts/web.sh <path to Core>
# For an official build alone: VITE_PETALBOOK_OFFICIAL=1 scripts/web.sh <path to Core>. It is not set here.
set -eu
core=$(cd "${1:?usage: scripts/web.sh <path to Core>}" && pwd)
here=$(cd "$(dirname "$0")/.." && pwd)
(cd "$core/web" && npm run build)
# The version of this interface, which updates have to exceed, comes from Core's tool alone (docs/interface-updates.md):
# it writes version.txt and navEntries.json into web/dist. None for a changed Core, new files included.
version=
if [ -z "$(git -C "$core" status --porcelain)" ] && [ -d "$core/scripts/interface" ]; then
  version=$(cd "$core" && go run ./scripts/interface stamp web/dist)
fi
rsync -a --delete "$core/web/dist/" "$here/vendor-web/"
# The entries of the bar at the bottom, which the app draws: one list for the web and the apps.
entries="$core/web/src/lib/navEntries.json"
[ ! -f "$entries" ] || cp "$entries" "$here/vendor-web/"
if [ -z "$version" ]; then
  rm -f "$here/vendor-web/version.txt"
  echo "vendor-web: no version, so no updates of the interface: Core is changed or has no scripts/interface" >&2
fi
echo "vendor-web: ${version:-no version}, Core $(git -C "$core" describe --always --dirty)"
