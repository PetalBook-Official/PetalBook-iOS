#!/bin/sh
# Archives the app for testers (docs/test-build.md):
#   scripts/test-build.sh [--testflight] <https address of the server> [version] [build number]
# With --testflight it is the app for the testers of TestFlight, which nowhere says "test" (docs/release.md).
# Without a team to sign for it stops before signing, with an archive that cannot be uploaded, and ends with 3.
# It never uploads.
set -eu
cd "$(dirname "$0")/.."
configuration=Test
[ "${1-}" != --testflight ] || { configuration=TestFlight; shift; }
server=${1:?usage: scripts/test-build.sh [--testflight] <https address of the server> [version] [build number]}
host=$(sh scripts/server-host.sh "$server")
setting() { xcodebuild -project PetalBook.xcodeproj -target PetalBook -configuration "$configuration" -showBuildSettings 2>/dev/null | sed -n "s/^ *$1 = //p"; }
version=${2:-$(setting MARKETING_VERSION)}
# The minute in UTC: always higher than the build before.
build=${3:-$(date -u +%Y%m%d%H%M)}
printf %s "$version" | grep -qE '^[0-9]+(\.[0-9]+){0,2}$' || { echo "error: the version is up to three numbers: $version" >&2; exit 1; }
printf %s "$build" | grep -qE '^[0-9]+(\.[0-9]+){0,2}$' || { echo "error: the build number is up to three numbers: $build" >&2; exit 1; }
team=$(setting DEVELOPMENT_TEAM)
archive="build/PetalBook-$configuration-$version-$build.xcarchive"
set -- -project PetalBook.xcodeproj -scheme PetalBook -configuration "$configuration" -destination generic/platform=iOS \
  -archivePath "$archive" -quiet TEST_SERVER="$server" SERVER_HOST="$host" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build"
if [ -n "$team" ]; then
  xcodebuild archive "$@"
  echo "Signed for team $team: $archive"
else
  xcodebuild archive "$@" CODE_SIGNING_ALLOWED=NO
  echo "Archived without a signature: $archive"
  echo "Stopped at signing: set DEVELOPMENT_TEAM in Config/Local.xcconfig, sign in to Xcode, and run this again." >&2
  exit 3
fi
