#!/bin/sh
# Archives the app for Apple, without any key: scripts/release-archive.sh <release|testflight> <version> <build>
# "testflight" is the configuration TestFlight, for the server in TEST_SERVER, which is not printed.
# The archive is build/PetalBook.xcarchive. It never uploads. scripts/release-sign.sh signs it.
set -eu
cd "$(dirname "$0")/.."
fail() { echo "error: $1" >&2; exit 1; }
[ $# -eq 3 ] || fail "usage: scripts/release-archive.sh <release|testflight> <version> <build>"
kind=$1 version=$2 build=$3
case "$kind" in
release)
  [ -z "${TEST_SERVER+set}" ] || fail "TEST_SERVER is set: a release asks the official server only"
  host=$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)
  set -- -configuration Release
  ;;
testflight)
  [ "$(printf '%s\n' "${TEST_SERVER-}" | wc -l)" -eq 1 ] && printf %s "${TEST_SERVER-}" | grep -qxE 'https://[a-z0-9.-]+(:[0-9]+)?' ||
    fail "TEST_SERVER is not the address of a test server: https, in small letters, without a path"
  host=$(sh scripts/server-host.sh "$TEST_SERVER")
  set -- -configuration TestFlight TEST_SERVER="$TEST_SERVER" SERVER_HOST="$host"
  ;;
*) fail "say release or testflight" ;;
esac
archive=build/PetalBook.xcarchive
rm -rf "$archive"
sh scripts/hide-server.sh xcodebuild archive -project PetalBook.xcodeproj -scheme PetalBook -destination generic/platform=iOS \
  -archivePath "$archive" -derivedDataPath build/release -quiet \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" CODE_SIGNING_ALLOWED=NO "$@"
app="$archive/Products/Applications/PetalBook.app"
[ ! -e "$app/PlugIns" ] && [ ! -e "$app/Extensions" ] || fail "the app holds extensions, which the scripts of a release cannot sign yet"
# What the app asks of the system is in no unsigned app, and the export takes it from the signature that is there. So the app gets
# one in nobody's name ("ad hoc"), which no iPhone and no store accepts.
rights=$(mktemp)
trap 'rm -f "$rights"' EXIT
sed "s/\$(SERVER_HOST)/$host/" Config/PetalBook.entitlements > "$rights"
codesign --force --sign - --entitlements "$rights" --generate-entitlement-der "$app"
python3 -I scripts/check-archive.py "$kind" "$archive" "$version" "$build"
echo "Archived, and signed in nobody's name: $archive"
