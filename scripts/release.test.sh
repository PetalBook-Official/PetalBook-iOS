#!/bin/sh
# The scripts of a release, without a key or a build: scripts/release.test.sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
wrong() { echo "failed: $1"; exit 1; }

# The version and the build number.
says() { [ "$(sh scripts/release-version.sh "$1" "$2" "$3" | tr '\n' ' ')" = "$4 " ] || wrong "$1 should give $4"; }
refuses() { ! sh scripts/release-version.sh "$@" >/dev/null 2>&1 || wrong "should refuse: $*"; }
at=2026-12-31T04:05:06Z
says v0.1.0 $at 7 "version=0.1.0 prerelease=false build=202612310405.7"
says v1.20.3-rc.12 $at 41 "version=1.20.3 prerelease=true build=202612310405.41"
for bad in "" 0.1.0 v1 v1.2 v1.2.3.4 v01.2.3 v1.2.3-rc v1.2.3-rc.0 v1.2.3-beta.1 v1.2.3-rc.1.2 'v1.2.3 ' 'v1.2.3;id' "v1.2.3
build=1"; do refuses "$bad" $at 7; done
for bad in "" 2026-12-31 "2026-12-31T04:05:06+08:00" 202612310405; do refuses v1.2.3 "$bad" 7; done
for bad in "" 0 -1 07 1.2 123456; do refuses v1.2.3 $at "$bad"; done
[ "$(sh scripts/release-version.sh v1.2.3-rc.1 | tr '\n' ' ')" = "version=1.2.3 prerelease=true " ] || wrong "a tag alone should give its version"
# Apple's limit for a build number.
longest=$(sh scripts/release-version.sh v1.2.3 $at 99999 | sed -n 's/^build=//p')
[ ${#longest} -le 18 ] || wrong "$longest has more than 18 characters"

# The Core a release takes its interface from.
sh scripts/core-pin.sh | grep -qxE '[0-9a-f]{12}' || wrong "engine/go.mod names no Core"

# What a release is made from: a copy of the repository with one thing changed each time.
core="$out/core"
mkdir -p "$core/web/src/lib"
git init -q "$core"
git -C "$core" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m core
pin=$(git -C "$core" rev-parse --short=12 HEAD)
fresh() {
  rm -rf "$out/repo"
  mkdir -p "$out/repo/build" "$out/repo/engine" "$out/repo/vendor-web/assets"
  cp -R scripts Config "$out/repo/"
  rm -f "$out/repo/Config/Local.xcconfig"
  cp build/server.json "$out/repo/build/"
  sed -E "s/^(replace .*-)[0-9a-f]{12}\$/\1$pin/" engine/go.mod > "$out/repo/engine/go.mod"
  echo 20261231.040506 > "$out/repo/vendor-web/version.txt"
  echo 'plain' > "$out/repo/vendor-web/assets/index.js"
}
before() { env -u TEST_SERVER -u SERVER_HOST -u DEV_ORIGIN "$@" sh "$out/repo/scripts/release-check.sh" before "$core" > "$out/said" 2>&1; }
stops() { ! before || wrong "a release should stop: $1"; grep -qF "$1" "$out/said" || wrong "should say '$1', but said: $(cat "$out/said")"; }
fresh; before || wrong "a release should go on: $(cat "$out/said")"
grep -qF "warning: Core $pin is older" "$out/said" || wrong "should warn of an older Core"
fresh; echo '{"origin": "https://test.example.com"}' > "$out/repo/build/server.json"; stops "build/server.json is not"
fresh; sed -i '' 's/^SERVER_HOST = .*/SERVER_HOST = test.example.com/' "$out/repo/Config/Base.xcconfig"; stops "SERVER_HOST in Config/Base.xcconfig"
fresh; touch "$out/repo/Config/Local.xcconfig"; stops "Config/Local.xcconfig is there"
fresh; rm "$out/repo/vendor-web/version.txt"; stops "vendor-web has no version"
fresh; cp engine/go.mod "$out/repo/engine/go.mod"; stops "Core is not at"
fresh; ! before TEST_SERVER=https://test.example.com || wrong "a release should stop with TEST_SERVER"
touch "$core/web/src/lib/officialDefaults.ts"
fresh; stops "without VITE_PETALBOOK_OFFICIAL=1"
fresh; echo '"https://petalbook.app/docs/content-rules/"' > "$out/repo/vendor-web/assets/index.js"
before || wrong "an official interface should go on: $(cat "$out/said")"
! grep -q warning "$out/said" || wrong "nothing to warn of with a newer Core"

# What was built: an app of a few files.
app="$out/PetalBook.app"
set_plist() { /usr/libexec/PlistBuddy -c "$1" "$app/Info.plist" >/dev/null; }
build() {
  rm -rf "$app"; mkdir -p "$app/vendor-web"; touch "$app/vendor-web/index.html"
  echo "x https://web.petalbook.app x" > "$app/PetalBook"
  for entry in "CFBundleIdentifier string app.petalbook.ios" "CFBundleDisplayName string PetalBook" "CFBundleShortVersionString string 1.2.3" \
    "CFBundleVersion string 202612310405.7" "ITSAppUsesNonExemptEncryption bool false"; do set_plist "Add :$entry"; done
}
after() { sh scripts/release-check.sh "${1-after}" "$app" 1.2.3 202612310405.7 > "$out/said" 2>&1; }
bad_app() { ! after || wrong "a release should stop: $1"; grep -qF "$1" "$out/said" || wrong "should say '$1', but said: $(cat "$out/said")"; }
build; after || wrong "the app should pass: $(cat "$out/said")"
build; set_plist "Set :CFBundleDisplayName PetalBook Test"; bad_app "CFBundleDisplayName is 'PetalBook Test'"
build; set_plist "Set :CFBundleVersion 1"; bad_app "CFBundleVersion is '1'"
build; set_plist "Set :CFBundleShortVersionString 1.2.4"; bad_app "CFBundleShortVersionString is '1.2.4'"
build; set_plist "Add :PBDevOrigin string http://localhost:5173"; bad_app "development build"
build; echo "https://test.example.com" > "$app/PetalBook"; bad_app "does not name https://web.petalbook.app"
build; rm "$app/vendor-web/index.html"; bad_app "holds no interface"
build; ! after signed || wrong "an app without a signature should not pass as signed"

# The profile that signs. `security` is the real one for reading it, and stops the script at everything else, so that this Mac's
# keychains stay as they are.
sh -n scripts/release-sign.sh
! env -u GITHUB_ACTIONS sh scripts/release-sign.sh 1.2.3 1 > "$out/said" 2>&1 || wrong "signing should stop outside a runner"
grep -qF "only on a runner of GitHub" "$out/said" || wrong "signing should say where it runs: $(cat "$out/said")"
mkdir -p "$out/bin"
# shellcheck disable=SC2016 # the stand-in expands them
printf '#!/bin/sh\n[ "$1" = cms ] || { echo "reached: $1" >&2; exit 9; }\nexec /usr/bin/security "$@"\n' > "$out/bin/security"
chmod +x "$out/bin/security"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$out/k.pem" -out "$out/c.pem" -subj /CN=test -days 2 2>/dev/null
profile() {
  rm -f "$out/p.plist"
  for entry in "UUID string 0-1" "TeamIdentifier array" "TeamIdentifier:0 string TEAM" \
    "Entitlements dict" "Entitlements:application-identifier string TEAM.app.petalbook.ios" "Entitlements:com.apple.developer.applesignin array" \
    "Entitlements:com.apple.developer.applesignin:0 string Default" "Entitlements:com.apple.developer.associated-domains string *"; do
    /usr/libexec/PlistBuddy -c "Add :$entry" "$out/p.plist" >/dev/null
  done
  plutil -insert ExpirationDate -date "${1-2098}-01-01T00:00:00Z" "$out/p.plist"
  [ -z "${2-}" ] || /usr/libexec/PlistBuddy -c "$2" "$out/p.plist"
  openssl cms -sign -nodetach -binary -in "$out/p.plist" -signer "$out/c.pem" -inkey "$out/k.pem" -outform DER -out "$out/p.der" 2>/dev/null
}
sign_says() {
  ! PATH="$out/bin:$PATH" GITHUB_ACTIONS=true PROVISIONING_PROFILE=$(base64 -i "$out/p.der") DISTRIBUTION_CERTIFICATE=eA== DISTRIBUTION_CERTIFICATE_PASSWORD=x \
    sh scripts/release-sign.sh 1.2.3 1 > "$out/said" 2>&1 || wrong "signing should stop: $1"
  grep -qF "$1" "$out/said" || wrong "signing should say '$1', but said: $(cat "$out/said")"
}
profile; sign_says "reached: create-keychain"
profile 2020; sign_says "the profile ended on 2020"
profile 2098 "Set :Entitlements:application-identifier TEAM.org.example.other"; sign_says "not for app.petalbook.ios"
profile 2098 "Delete :Entitlements:com.apple.developer.applesignin"; sign_says "no Sign in with Apple"
profile 2098 "Delete :Entitlements:com.apple.developer.associated-domains"; sign_says "no Associated Domains"
profile 2098 "Add :ProvisionedDevices array"; sign_says "not of the kind App Store Connect"
echo "release: all as expected"
