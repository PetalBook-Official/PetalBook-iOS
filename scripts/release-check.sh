#!/bin/sh
# What a release must not be: a development or test build, or one that asks another server.
#   scripts/release-check.sh before <path to Core>                       what it would be made from
#   scripts/release-check.sh after <PetalBook.app> <version> <build>     what was built
#   scripts/release-check.sh signed <PetalBook.app> <version> <build>    the same, and how it is signed
set -eu
cd_root() { cd "$(dirname "$0")/.."; }
fail() { echo "error: release check: $1" >&2; exit 1; }
# Written here as well as in build/server.json: a release changes its server in two places or not at all.
official=https://app.petalbook.app
host=${official#https://}
bundle=app.petalbook.ios
buddy=/usr/libexec/PlistBuddy

before() {
  [ $# -eq 1 ] || fail "say where Core is"
  core=$(cd "$1" && pwd)
  cd_root
  for name in TEST_SERVER SERVER_HOST DEV_ORIGIN SWIFT_ACTIVE_COMPILATION_CONDITIONS XCODE_XCCONFIG_FILE; do
    eval "[ -z \"\${$name+set}\" ]" || fail "$name is set, which can change what is built"
  done
  [ ! -e Config/Local.xcconfig ] || fail "Config/Local.xcconfig is there: a release takes no settings of one machine"
  origin=$(/usr/bin/plutil -extract origin raw -o - build/server.json) || fail "build/server.json names no server"
  [ "$origin" = "$official" ] || fail "build/server.json is not $official"
  [ "$(sed -n 's/^SERVER_HOST = //p' Config/Base.xcconfig)" = "$host" ] || fail "SERVER_HOST in Config/Base.xcconfig is not $host"
  [ -f vendor-web/version.txt ] || fail "vendor-web has no version: run scripts/web.sh with a clean Core"
  pin=$(sh scripts/core-pin.sh)
  case "$(git -C "$core" rev-parse HEAD)" in "$pin"*) ;; *) fail "Core is not at $pin, which engine/go.mod names" ;; esac
  # The defaults of the official server, which VITE_PETALBOOK_OFFICIAL=1 compiles in. An older Core has none.
  if [ -f "$core/web/src/lib/officialDefaults.ts" ]; then
    grep -rqF 'petalbook.app/docs/content-rules/' vendor-web/assets || fail "the interface was built without VITE_PETALBOOK_OFFICIAL=1"
  else
    echo "warning: Core $pin is older than cda91c67 and has no defaults of the official server: the first sign-in page of this release shows them only once the server has answered" >&2
  fi
}

after() {
  [ $# -eq 3 ] || fail "say which app, version and build number"
  info="$1/Info.plist"
  [ -f "$info" ] || fail "no app at $1"
  is() { value=$($buddy -c "Print :$1" "$info" 2>/dev/null) || fail "Info.plist has no $1"; [ "$value" = "$2" ] || fail "$1 is '$value', not '$2'"; }
  is CFBundleIdentifier $bundle
  is CFBundleDisplayName PetalBook
  is CFBundleShortVersionString "$2"
  is CFBundleVersion "$3"
  is ITSAppUsesNonExemptEncryption false
  # Of Config/Info-Debug.plist alone.
  for key in PBDevOrigin NSAppTransportSecurity NSLocalNetworkUsageDescription; do
    ! $buddy -c "Print :$key" "$info" >/dev/null 2>&1 || fail "Info.plist has $key: this is a development build"
  done
  [ -f "$1/vendor-web/index.html" ] || fail "the app holds no interface"
  # scripts/server-origin.sh compiles one server in, and this is it.
  LC_ALL=C grep -qaF "$official" "$1/PetalBook" || fail "the app does not name $official as its server"
}

# An App Store signature, with what the app asks of the system.
signed() {
  after "$@"
  codesign --verify --strict "$1" || fail "the signature is not valid"
  codesign -dvv "$1" 2>&1 | grep -q '^Authority=Apple Distribution: ' || fail "not signed for distribution"
  rights=$(mktemp)
  trap 'rm -f "$rights"' EXIT
  codesign -d --entitlements - --xml "$1" > "$rights" 2>/dev/null
  right() { $buddy -c "Print :$1" "$rights" 2>/dev/null || true; }
  [ "$(right com.apple.developer.applesignin:0)" = Default ] || fail "the signature has no Sign in with Apple"
  [ "$(right com.apple.developer.associated-domains:0)" = "webcredentials:$host" ] || fail "the signature does not name $host"
  [ "$(right get-task-allow)" != true ] || fail "signed for development"
}

mode=${1-}
case "$mode" in before | after | signed) shift; "$mode" "$@" ;; *) fail "say before, after or signed" ;; esac
echo "release check $mode: ok"
