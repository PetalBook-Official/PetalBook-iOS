#!/bin/sh
# What a release tag says, as lines for $GITHUB_OUTPUT: scripts/release-version.sh <tag> [<time of the run> <number of the run>]
#   version     the version of the app, without "-rc.N": Apple takes numbers only
#   build       the build number: the minute in UTC, as scripts/test-build.sh makes it, and the number of the run. Each run has
#               a higher one, and a run that is repeated has its own again
#   prerelease  true for a release candidate, which goes to the testers and not to review
set -eu
fail() { echo "error: $1" >&2; exit 1; }
[ $# -eq 1 ] || [ $# -eq 3 ] || fail "usage: scripts/release-version.sh <tag> [<time of the run> <number of the run>]"
one_line() { [ "$(printf '%s\n' "$1" | wc -l)" -eq 1 ]; }
number='(0|[1-9][0-9]{0,3})'
one_line "$1" && printf %s "$1" | grep -qE "^v$number\.$number\.$number(-rc\.[1-9][0-9]{0,3})?\$" ||
  fail "the tag '$1' is neither vX.Y.Z nor vX.Y.Z-rc.N"
version=${1#v}
echo "version=${version%%-*}"
case "$1" in *-rc.*) echo "prerelease=true" ;; *) echo "prerelease=false" ;; esac
[ $# -eq 3 ] || exit 0
one_line "$2" && printf %s "$2" | grep -qE '^20[0-9]{2}-[01][0-9]-[0-3][0-9]T[0-2][0-9]:[0-5][0-9]:[0-5][0-9]Z$' ||
  fail "not a time in UTC: '$2'"
# Apple takes 18 characters: 12 for the minute, a period and 5 for the run.
one_line "$3" && printf %s "$3" | grep -qE '^[1-9][0-9]{0,4}$' || fail "not the number of a run: '$3'"
echo "build=$(printf %s "$2" | cut -c1-16 | tr -d ':T-').$3"
