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
# The version of this interface, which updates have to exceed (docs/interface-updates.md). Core's own file comes first,
# once it has one. Else its last release's tag and the commits since: v0.3.0-28-g… is 0.3.0.28. None for a changed Core,
# new files included.
version=
if [ -z "$(git -C "$core" status --porcelain)" ]; then
  version=$(cat "$core/web/dist/version.txt" 2>/dev/null || git -C "$core" describe --tags --long --match 'v[0-9]*' --exclude 'v*-*' 2>/dev/null |
    sed -nE 's/^v([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-g[0-9a-f]+$/\1.\2/p')
fi
rm -f "$here/vendor-web/version.txt"
if [ -n "$version" ]; then echo "$version" > "$here/vendor-web/version.txt"; else echo "vendor-web: no version, so no updates of the interface: Core is changed or has no release's tag" >&2; fi
echo "vendor-web: ${version:-no version}, Core $(git -C "$core" describe --always --dirty)"
