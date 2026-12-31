#!/bin/sh
# The scripts of a release, without a key or a build: scripts/release.test.sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
wrong() { echo "failed: $1"; exit 1; }
# On a runner too, the scripts write as they do on a Mac. The cases about a runner say so themselves.
unset GITHUB_ACTIONS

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
kind=release
before() { env -u TEST_SERVER -u SERVER_HOST -u DEV_ORIGIN "$@" sh "$out/repo/scripts/release-check.sh" $kind "$core" > "$out/said" 2>&1; }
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
kind="testflight"; before || wrong "TestFlight should have the official defaults too: $(cat "$out/said")"
fresh; stops "without VITE_PETALBOOK_OFFICIAL=1"

# What was built: scripts/check-archive.py on a small app, signed in nobody's name. The icon is what `xcrun assetutil` says of it.
unset TEST_SERVER
mkdir -p "$out/icon"
printf '#!/bin/sh\necho "[{\\"AssetType\\": \\"Icon Image\\", \\"Name\\": \\"PetalBook\\", \\"PixelWidth\\": ${ICON-1024}}]"\n' > "$out/icon/xcrun"
chmod +x "$out/icon/xcrun"
address=https://test.example.com:8443
app="$out/PetalBook.xcarchive/Products/Applications/PetalBook.app"
set_plist() { /usr/libexec/PlistBuddy -c "$1" "$app/Info.plist" >/dev/null; }
# <server> <name> <writes> [more code]: the app of one configuration.
build() {
  rm -rf "$app"; mkdir -p "$app/vendor-web/assets" "$app/zh-Hans.lproj" "$app/zh-Hant.lproj"
  touch "$app/vendor-web/index.html" "$app/Assets.car"
  echo plain > "$app/vendor-web/assets/index.js"
  printf 'const char *first = "first"; const char *server = "%s"; %s int main(void) { return 0; }\n' "$1" "${4-}" | cc -x c -o "$app/PetalBook" -
  codesign --remove-signature "$app/PetalBook" # the linker's own
  cp PetalBook/PrivacyInfo.xcprivacy "$app/"
  for entry in "CFBundleIdentifier string app.petalbook.ios" "CFBundleExecutable string PetalBook" "CFBundleDisplayName string $2" \
    "CFBundleShortVersionString string 1.2.3" "CFBundleVersion string 202612310405.7" "ITSAppUsesNonExemptEncryption bool false" \
    "CFBundleSupportedPlatforms array" "CFBundleSupportedPlatforms:0 string iPhoneOS" "PBEngineWrites string $3" "PBInterfaceUpdates string NO" \
    "NSCameraUsageDescription string a" "NSMicrophoneUsageDescription string b" "CFBundleIcons dict" "CFBundleIcons:CFBundlePrimaryIcon dict" \
    "CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName string PetalBook"; do set_plist "Add :$entry"; done
  for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
    /usr/libexec/PlistBuddy -c "Add :$key string c" "$app/zh-Hans.lproj/InfoPlist.strings" >/dev/null
    /usr/libexec/PlistBuddy -c "Add :$key string c" "$app/zh-Hant.lproj/InfoPlist.strings" >/dev/null
  done
}
release() { build https://web.petalbook.app PetalBook NO; }
trial() { build $address PetalBook YES; }
sign() {
  sed "s/\$(SERVER_HOST)/$1/" Config/PetalBook.entitlements > "$out/rights.plist"
  [ -z "${2-}" ] || /usr/libexec/PlistBuddy -c "$2" "$out/rights.plist"
  codesign --force --sign - --entitlements "$out/rights.plist" "$app" 2>/dev/null || wrong "the app was not signed"
}
check() { PATH="$out/icon:$PATH" python3 scripts/check-archive.py "$@" > "$out/said" 2>&1; }
right() { check "$@" || wrong "should pass: $(cat "$out/said")"; silent; }
bad() { said=$1; shift; ! check "$@" || wrong "should stop: $said"; grep -qF "$said" "$out/said" || wrong "should say '$said', but said: $(cat "$out/said")"; silent; }
silent() { ! grep -qF example.com "$out/said" || wrong "the address of the test server was printed: $(cat "$out/said")"; }
all="$out/PetalBook.xcarchive 1.2.3 202612310405.7"

release; sign web.petalbook.app; right release $all; right release "$app"
bad "TEST_SERVER is missing" testflight $all
export TEST_SERVER=$address
right release $all # whatever is given
bad "does not ask the test server that was given alone" testflight $all
trial; sign test.example.com; right testflight $all
bad "does not ask the official server alone" release $all
bad "PBEngineWrites is 'YES', and a release build has 'NO'" release $all
bad "named 'PetalBook', not 'PetalBook Test'" test $all
TEST_SERVER=https://other.example.com; bad "does not ask" testflight $all
for no in http://test.example.com https://test.example.com/ https://Test.example.com https://; do TEST_SERVER=$no; bad "TEST_SERVER has to be" testflight $all; done
TEST_SERVER=$address
echo '"https://petalbook.app/docs/content-rules/"' > "$app/vendor-web/assets/index.js"; bad "built for the official server" test $all
trial; sign web.petalbook.app; bad "lacks associated domains" testflight $all
trial; sign test.example.com "Delete :com.apple.developer.applesignin"; bad "lacks Sign in with Apple" testflight $all
trial; sign test.example.com "Add :aps-environment string production"; bad "more than this version may: aps-environment" testflight $all
trial; sign test.example.com "Add :com.apple.security.application-groups array"; bad "more than this version may: com.apple.security" testflight $all
trial; set_plist "Set :PBEngineWrites NO"; bad "PBEngineWrites is 'NO', and a testflight build has 'YES'" testflight $all
build $address "PetalBook Test" YES; sign test.example.com; right test $all; bad "named 'PetalBook Test', not 'PetalBook'" testflight $all
trial; sign test.example.com; bad "not signed for distribution" --store testflight $all
set_plist "Add :Late string x"; bad "signature is broken" testflight "$app"
unset TEST_SERVER
release; right release $all; grep -qF "it is not signed, so" "$out/said" || wrong "should say that it is not signed"
bad "it is not signed" --store release $all
bad "not 1.2.4" release "$app" 1.2.4 202612310405.7
ICON=512; export ICON; bad "no icon of 1024" release $all; unset ICON
release; set_plist "Add :PBDevOrigin string http://localhost:5173"; bad "Info.plist has PBDevOrigin" release $all
release; set_plist "Add :UIBackgroundModes array"; set_plist "Add :UIBackgroundModes:0 string audio"; bad "background modes are ['audio']" release $all
release; set_plist "Delete :NSCameraUsageDescription"; bad "differ from InfoPlist.xcstrings: NSCameraUsageDescription" release $all
release; rm "$app/zh-Hans.lproj/InfoPlist.strings"; bad "missing in zh-Hans" release $all
release; rm "$app/zh-Hant.lproj/InfoPlist.strings"; bad "missing in zh-Hant" release $all
release; rm "$app/PrivacyInfo.xcprivacy"; bad "no privacy manifest" release $all
release; plutil -replace NSPrivacyTracking -bool true "$app/PrivacyInfo.xcprivacy"; bad "declares tracking" release $all
release; set_plist "Set :PBEngineWrites YES"; bad "PBEngineWrites is 'YES'" release $all
release; rm "$app/vendor-web/index.html"; bad "holds no interface" release $all
release; cp /dev/null "$app/PetalBook.debug.dylib"; bad "holds PetalBook.debug.dylib" release $all
# Each of them stops, in one build after another; a Debug build has its code in the library beside the program.
for mark in setInspectable: DebugActions DebugDriver DebugEdgeTouch PBUploadPassword PBDevOrigin; do
  release; echo "$mark" > "$app/Code.dylib"; bad "the app holds $mark" release $all
done
build https://web.petalbook.app PetalBook NO 'const char *more = "https://test.example.com";'; bad "does not ask the official server alone" release $all

# The address stays out of a log, also when the command fails, and its status is kept.
hidden() { TEST_SERVER=$address GITHUB_ACTIONS=$1 sh scripts/hide-server.sh sh -c 'echo "a $TEST_SERVER b test.example.com c"; echo "err $TEST_SERVER" >&2; exit 7' > "$out/said" 2>&1; }
status=0; hidden false || status=$?
[ $status = 7 ] || wrong "hide-server.sh should keep the status, not give $status"
[ "$(cat "$out/said")" = "a https://<test server> b <test server> c
err https://<test server>" ] || wrong "hide-server.sh printed: $(cat "$out/said")"
! hidden true || wrong "hide-server.sh should fail on a runner too"
[ "$(grep -F example.com "$out/said")" = "::add-mask::$address
::add-mask::test.example.com" ] || wrong "hide-server.sh should mask the address and its host: $(cat "$out/said")"
[ "$(sh scripts/hide-server.sh echo plain)" = plain ] || wrong "without an address the command runs as it is"
# As Xcode writes a setting; and bytes that are no text do not end the log.
[ "$(TEST_SERVER=$address LC_ALL=en_US.UTF-8 sh scripts/hide-server.sh printf 'https\\://test.example.com\\:8443 \377 end' | LC_ALL=C tr -d '\377')" = 'https\://<test server>  end' ] || wrong "hide-server.sh should hide Xcode's form"
# The archive stops before Xcode when the address does not fit.
stops_early() { ! "$@" > "$out/said" 2>&1 || wrong "should stop: $*"; silent; }
stops_early sh scripts/release-archive.sh testflight 1.2.3 1
grep -qF "TEST_SERVER is not the address" "$out/said" || wrong "should say what is missing: $(cat "$out/said")"
stops_early env TEST_SERVER=http://test.example.com sh scripts/release-archive.sh testflight 1.2.3 1
stops_early env "TEST_SERVER=$address
x" sh scripts/release-archive.sh testflight 1.2.3 1
stops_early env TEST_SERVER=$address sh scripts/release-archive.sh release 1.2.3 1
grep -qF "a release asks the official server only" "$out/said" || wrong "a release should refuse a test server: $(cat "$out/said")"
# Xcode fails and prints its settings: nothing of the address is seen, in a copy of the repository.
fresh
mkdir -p "$out/xcode"
printf '#!/bin/sh\necho "xcodebuild $*"; exit 65\n' > "$out/xcode/xcodebuild"
chmod +x "$out/xcode/xcodebuild"
stops_early env PATH="$out/xcode:$PATH" TEST_SERVER=$address sh "$out/repo/scripts/release-archive.sh" testflight 1.2.3 1
grep -qF "TEST_SERVER=https://<test server>" "$out/said" || wrong "Xcode was not run with the address: $(cat "$out/said")"
grep -qF -- "-configuration TestFlight" "$out/said" || wrong "not the configuration TestFlight"
# Both scripts look at what they made, and the one that signs hides the address too: that part needs a certificate to run.
grep -q '^python3 -I scripts/check-archive.py "$kind" ' scripts/release-archive.sh || wrong "release-archive.sh does not check"
grep -q '^python3 -I scripts/check-archive.py --store "$1" ' scripts/release-sign.sh || wrong "release-sign.sh does not check"
grep -q '^sh scripts/hide-server.sh xcodebuild -exportArchive ' scripts/release-sign.sh || wrong "release-sign.sh does not hide the address"

# The parts of a prerelease: nothing but the two folders comes out.
parts() { rm -rf "$out/parts" "$out/p.zip"; mkdir -p "$out/parts/vendor-web" "$out/parts/vendor-engine"; echo "${1-202612310405.7}" > "$out/parts/build.txt"; echo new > "$out/parts/vendor-web/index.html"; }
pack() { (cd "$out/parts" && zip -qry "$out/p.zip" .); fresh; }
take() { sh "$out/repo/scripts/release-parts.sh" "$out/p.zip" > "$out/said" 2>&1; }
no_parts() { pack; ! take || wrong "should refuse parts: $1"; grep -qF "$1" "$out/said" || wrong "should say '$1', but said: $(cat "$out/said")"; [ -f "$out/repo/vendor-web/version.txt" ] || wrong "refused parts were taken"; }
parts; pack; take || wrong "the parts should be taken: $(cat "$out/said")"
[ "$(cat "$out/said")" = 202612310405.7 ] && [ "$(cat "$out/repo/vendor-web/index.html")" = new ] && [ ! -e "$out/repo/build.txt" ] && [ ! -e "$out/repo/vendor-web/version.txt" ] || wrong "the parts did not come out right"
parts; mkdir "$out/parts/scripts"; touch "$out/parts/scripts/json.py"; no_parts "something else"
parts; mkdir "$out/parts/Config"; touch "$out/parts/Config/Local.xcconfig"; no_parts "something else"
parts; touch "$out/parts/.hidden"; no_parts "something else"
parts; ln -s index.html "$out/parts/vendor-web/link"; no_parts "links"
parts "1; id"; no_parts "no build number"
parts "202612310405.7
uploaded=true"; no_parts "no build number"

# The profile that signs. `security` is the real one for reading it, and stops the script at everything else, so that this Mac's
# keychains stay as they are.
sh -n scripts/release-sign.sh
! sh scripts/release-sign.sh release 1.2.3 1 > "$out/said" 2>&1 || wrong "signing should stop outside a runner"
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
    sh scripts/release-sign.sh release 1.2.3 1 > "$out/said" 2>&1 || wrong "signing should stop: $1"
  grep -qF "$1" "$out/said" || wrong "signing should say '$1', but said: $(cat "$out/said")"
}
profile; sign_says "reached: create-keychain"
profile 2020; sign_says "the profile ended on 2020"
profile 2098 "Set :Entitlements:application-identifier TEAM.org.example.other"; sign_says "not for app.petalbook.ios"
profile 2098 "Delete :Entitlements:com.apple.developer.applesignin"; sign_says "no Sign in with Apple"
profile 2098 "Delete :Entitlements:com.apple.developer.associated-domains"; sign_says "no Associated Domains"
profile 2098 "Add :ProvisionedDevices array"; sign_says "not of the kind App Store Connect"
echo "release: all as expected"
