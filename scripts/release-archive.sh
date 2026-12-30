#!/bin/sh
# Archives the app for the App Store, without any key: scripts/release-archive.sh <version> <build>
# The archive is build/PetalBook.xcarchive. It never uploads. scripts/release-sign.sh signs it.
set -eu
cd "$(dirname "$0")/.."
[ $# -eq 2 ] || { echo "usage: scripts/release-archive.sh <version> <build>" >&2; exit 1; }
archive=build/PetalBook.xcarchive
rm -rf "$archive"
xcodebuild archive -project PetalBook.xcodeproj -scheme PetalBook -configuration Release -destination generic/platform=iOS \
  -archivePath "$archive" -derivedDataPath build/release -quiet \
  MARKETING_VERSION="$1" CURRENT_PROJECT_VERSION="$2" CODE_SIGNING_ALLOWED=NO
app="$archive/Products/Applications/PetalBook.app"
sh scripts/release-check.sh after "$app" "$1" "$2"
# What the app asks of the system is in no unsigned app, and the export takes it from the signature that is there. So the app gets
# one in nobody's name ("ad hoc"), which no iPhone and no store accepts.
rights=$(mktemp)
trap 'rm -f "$rights"' EXIT
sed "s/\$(SERVER_HOST)/$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)/" Config/PetalBook.entitlements > "$rights"
codesign --force --sign - --entitlements "$rights" --generate-entitlement-der "$app"
echo "Archived, and signed in nobody's name: $archive"
