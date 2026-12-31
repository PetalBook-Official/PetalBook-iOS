#!/bin/sh
# Signs the archive for the App Store and exports build/export/PetalBook.ipa:
#   scripts/release-sign.sh <release|testflight> <version> <build>
# On a runner of GitHub only, which is thrown away afterwards: it makes a keychain and installs profiles. It never uploads.
# In the environment: DISTRIBUTION_CERTIFICATE (a .p12 in base64), DISTRIBUTION_CERTIFICATE_PASSWORD, and two profiles of the kind
# "App Store Connect", in base64: PROVISIONING_PROFILE (the app's) and PROVISIONING_PROFILE_NOTICES (its extension's); and
# TEST_SERVER for "testflight".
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

profile() { $buddy -c "Print :$1" "$read" 2>/dev/null || true; }
# <secret> <its value> <App ID>: reads the profile, which has to be for that App ID, of the store's kind and not ended.
# It sets team and uuid, and leaves the profile to `profile`.
take() {
  printf %s "$2" | base64 -D > "$work/$3.mobileprovision" || fail "$1 is not base64"
  read="$work/$3.plist"
  security cms -D -i "$work/$3.mobileprovision" > "$read" 2>/dev/null || fail "$1 is no profile"
  team=$(profile TeamIdentifier:0)
  uuid=$(profile UUID)
  [ -n "$team" ] && [ -n "$uuid" ] || fail "$1 names no team"
  # The log is public.
  echo "::add-mask::$team"
  [ "$(profile Entitlements:application-identifier)" = "$team.$3" ] || fail "$1: the profile is not for $3"
  [ -z "$(profile ProvisionedDevices)$(profile ProvisionsAllDevices)" ] || fail "$1: the profile is not of the kind App Store Connect"
  profile Entitlements:keychain-access-groups | grep -qxE " *$team\.(\*|app\.petalbook\.push)" || fail "$1: the profile has no keychain group of the team"
  ends=$(plutil -extract ExpirationDate raw -o - "$read")
  [ "$(date -u +%Y%m%d%H%M%S)" -lt "$(printf %s "$ends" | tr -cd 0-9)" ] || fail "$1: the profile ended on $ends: make a new one"
}
take PROVISIONING_PROFILE "$PROVISIONING_PROFILE" app.petalbook.ios
app_team=$team app_uuid=$uuid
again="switch it on for the identifier, and make the profile again"
[ -n "$(profile Entitlements:com.apple.developer.applesignin)" ] || fail "the profile has no Sign in with Apple: $again"
[ -n "$(profile Entitlements:com.apple.developer.associated-domains)" ] || fail "the profile has no Associated Domains: $again"
[ "$(profile Entitlements:aps-environment)" = production ] || fail "the profile has no push for production: $again"
take PROVISIONING_PROFILE_NOTICES "$PROVISIONING_PROFILE_NOTICES" app.petalbook.ios.push
[ "$team" = "$app_team" ] || fail "PROVISIONING_PROFILE_NOTICES: the profile is of another team than the app's"
[ "$uuid" != "$app_uuid" ] || fail "PROVISIONING_PROFILE_NOTICES: the profile has the id of the app's"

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
cp "$work/app.petalbook.ios.mobileprovision" "$profiles/$app_uuid.mobileprovision"
cp "$work/app.petalbook.ios.push.mobileprovision" "$profiles/$uuid.mobileprovision"
# The archive was made without a team. Its prefix goes in now, into the signature that the export reads and into both Info.plists.
if [ "$1" = release ]; then
  host=$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)
else
  host=$(sh scripts/server-host.sh "${TEST_SERVER-}")
fi
sh scripts/release-adhoc.sh build/PetalBook.xcarchive/Products/Applications/PetalBook.app "$host" "$team."
options="$work/options.plist"
for entry in "method string app-store-connect" "destination string export" "signingStyle string manual" "teamID string $team" \
  "signingCertificate string Apple Distribution" "manageAppVersionAndBuildNumber bool false" "provisioningProfiles dict" \
  "provisioningProfiles:app.petalbook.ios string $app_uuid" "provisioningProfiles:app.petalbook.ios.push string $uuid"; do $buddy -c "Add :$entry" "$options" >/dev/null; done
# An app that asks a test server can never go on sale.
[ "$1" = release ] || $buddy -c "Add :testFlightInternalTestingOnly bool true" "$options" >/dev/null
rm -rf build/export
sh scripts/hide-server.sh xcodebuild -exportArchive -archivePath build/PetalBook.xcarchive -exportPath build/export -exportOptionsPlist "$options"

# As it goes to Apple.
ditto -x -k build/export/PetalBook.ipa "$work/ipa"
python3 -I scripts/check-archive.py --store "$1" "$work/ipa/Payload/PetalBook.app" "$2" "$3"
