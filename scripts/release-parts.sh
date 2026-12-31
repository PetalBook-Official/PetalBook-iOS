#!/bin/sh
# Takes the interface and the engine out of the file of a prerelease, puts them where the app takes them from, and prints the build
# number: scripts/release-parts.sh <PetalBook.parts.zip>
# Foreign programs (npm's) ran where that file was made, and the keys are where it is opened. So nothing else in it is taken, and
# nothing of it can run here or change a setting.
set -eu
fail() { echo "error: the parts of the prerelease: $1" >&2; exit 1; }
[ -f "${1-}" ] || fail "say which file"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -q "$1" -d "$work" >&2 || fail "it does not open"
cd "$(dirname "$0")/.."
# shellcheck disable=SC2012 # one plain comparison
[ "$(cd "$work" && LC_ALL=C ls -A | tr '\n' ' ')" = "build.txt vendor-engine vendor-web " ] || fail "it holds something else than build.txt, vendor-engine and vendor-web"
[ -z "$(find "$work" ! -type f ! -type d)" ] || fail "it holds links"
build=$(cat "$work/build.txt")
[ "$(printf '%s\n' "$build" | wc -l)" -eq 1 ] && printf %s "$build" | grep -qE '^[0-9]{12}\.[1-9][0-9]{0,4}$' || fail "it has no build number"
rm -rf vendor-web vendor-engine
mv "$work/vendor-web" "$work/vendor-engine" .
echo "$build"
