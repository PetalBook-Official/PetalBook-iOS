#!/bin/sh
# Signs the archive for the App Store and exports build/export/PetalBook.ipa:
#   scripts/release-sign.sh <release|testflight> <version> <build>
# On a runner of GitHub only, which is thrown away afterwards: it makes a keychain and installs a profile. It never uploads.
# In the environment: DISTRIBUTION_CERTIFICATE (a .p12 in base64), DISTRIBUTION_CERTIFICATE_PASSWORD, and
# PROVISIONING_PROFILE (of the kind "App Store Connect", in base64); and TEST_SERVER for "testflight".
set -eu
cd "$(dirname "$0")/.."
fail() { echo "error: signing: $1" >&2; exit 1; }
[ $# -eq 3 ] || fail "usage: scripts/release-sign.sh <release|testflight> <version> <build>"
[ "${GITHUB_ACTIONS-}" = true ] || fail "only on a runner of GitHub: it changes the keychains of the machine"
umask 077
work=$(mktemp -d)
keychain="$work/release.keychain-db"
trap 'security delete-keychain "$keychain" 2>/dev/null || true; rm -rf "$work"' EXIT
buddy=/usr/libexec/PlistBuddy

printf %s "$PROVISIONING_PROFILE" | base64 -D > "$work/app.mobileprovision" || fail "PROVISIONING_PROFILE is not base64"
security cms -D -i "$work/app.mobileprovision" > "$work/profile.plist" 2>/dev/null || fail "PROVISIONING_PROFILE is no profile"
profile() { $buddy -c "Print :$1" "$work/profile.plist" 2>/dev/null || true; }
team=$(profile TeamIdentifier:0)
uuid=$(profile UUID)
[ -n "$team" ] && [ -n "$uuid" ] || fail "PROVISIONING_PROFILE names no team"
# The log is public.
echo "::add-mask::$team"
[ "$(profile Entitlements:application-identifier)" = "$team.app.petalbook.ios" ] || fail "the profile is not for app.petalbook.ios"
[ -z "$(profile ProvisionedDevices)$(profile ProvisionsAllDevices)" ] || fail "the profile is not of the kind App Store Connect"
[ -n "$(profile Entitlements:com.apple.developer.applesignin)" ] || fail "the profile has no Sign in with Apple: switch it on for the identifier, and make the profile again"
[ -n "$(profile Entitlements:com.apple.developer.associated-domains)" ] || fail "the profile has no Associated Domains: switch it on for the identifier, and make the profile again"
ends=$(plutil -extract ExpirationDate raw -o - "$work/profile.plist")
[ "$(date -u +%Y%m%d%H%M%S)" -lt "$(printf %s "$ends" | tr -cd 0-9)" ] || fail "the profile ended on $ends: make a new one"

printf %s "$DISTRIBUTION_CERTIFICATE" | base64 -D > "$work/certificate.p12" || fail "DISTRIBUTION_CERTIFICATE is not base64"
secret=$(uuidgen)
security create-keychain -p "$secret" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$secret" "$keychain"
security import "$work/certificate.p12" -k "$keychain" -f pkcs12 -P "$DISTRIBUTION_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null ||
  fail "DISTRIBUTION_CERTIFICATE does not open with DISTRIBUTION_CERTIFICATE_PASSWORD"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$secret" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" login.keychain-db
security find-identity -v -p codesigning "$keychain" > "$work/identities"
name=$(sed -n 's/.*"\(Apple Distribution: .*\)"$/\1/p' "$work/identities" | head -1)
[ -n "$name" ] || fail "DISTRIBUTION_CERTIFICATE holds no valid Apple Distribution certificate with its key: it may have ended"
echo "::add-mask::$name"
owner=${name#Apple Distribution: }
echo "::add-mask::${owner% (*}"

profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
cp "$work/app.mobileprovision" "$profiles/$uuid.mobileprovision"
options="$work/options.plist"
for entry in "method string app-store-connect" "destination string export" "signingStyle string manual" "teamID string $team" \
  "signingCertificate string Apple Distribution" "manageAppVersionAndBuildNumber bool false" "provisioningProfiles dict" \
  "provisioningProfiles:app.petalbook.ios string $uuid"; do $buddy -c "Add :$entry" "$options" >/dev/null; done
# An app that asks a test server can never go on sale.
[ "$1" = release ] || $buddy -c "Add :testFlightInternalTestingOnly bool true" "$options" >/dev/null
rm -rf build/export
sh scripts/hide-server.sh xcodebuild -exportArchive -archivePath build/PetalBook.xcarchive -exportPath build/export -exportOptionsPlist "$options"

# As it goes to Apple.
ditto -x -k build/export/PetalBook.ipa "$work/ipa"
python3 -I scripts/check-archive.py --store "$1" "$work/ipa/Payload/PetalBook.app" "$2" "$3"
