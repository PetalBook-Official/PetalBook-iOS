#!/bin/sh
# Signs the app and its extension in nobody's name ("ad hoc"), which no iPhone and no store accepts:
#   scripts/release-adhoc.sh <app> <host of the server> [prefix of the team, with its dot]
# What they ask of the system is in no unsigned app, and the export takes it from the signature that is there. scripts/release-archive.sh
# knows no team and gives no prefix. scripts/release-sign.sh gives the one of the profile, before it exports: it is in the keychain
# groups, and in PBPushGroup of both Info.plists, which no export changes.
set -eu
cd "$(dirname "$0")/.."
fail() { echo "error: signing ad hoc: $1" >&2; exit 1; }
[ $# -ge 2 ] || fail "usage: scripts/release-adhoc.sh <app> <host of the server> [prefix of the team, with its dot]"
app=$1 host=$2 prefix=${3-}
extension="$app/PlugIns/PetalBookNotices.appex"
[ -d "$extension" ] || fail "the app has no extension for notices"
[ "$(ls -A "$app/PlugIns")" = PetalBookNotices.appex ] && [ ! -e "$app/Extensions" ] || fail "the app holds other extensions, which the scripts of a release cannot sign"
rights=$(mktemp)
trap 'rm -f "$rights"' EXIT
# The extension first: the signature of the app holds the one of the extension. Both archived configurations are for Apple's
# production service.
for part in "$extension Config/PetalBookNotices.entitlements" "$app Config/PetalBook.entitlements"; do
  code=${part% *}
  /usr/libexec/PlistBuddy -c "Set :PBPushGroup ${prefix}app.petalbook.push" "$code/Info.plist" || fail "an Info.plist has no PBPushGroup"
  sed -e "s/\$(SERVER_HOST)/$host/" -e "s/\$(AppIdentifierPrefix)/$prefix/" -e "s/\$(APS_ENVIRONMENT)/production/" "${part##* }" > "$rights"
  codesign --force --sign - --entitlements "$rights" --generate-entitlement-der "$code"
done
