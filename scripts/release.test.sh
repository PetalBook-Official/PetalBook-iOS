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
extension="$app/PlugIns/PetalBookNotices.appex"
set_plist() { /usr/libexec/PlistBuddy -c "$1" "$app/Info.plist" >/dev/null; }
set_extension() { /usr/libexec/PlistBuddy -c "$1" "$extension/Info.plist" >/dev/null; }
# <file> [more code]: a small program without a signature.
program() {
  printf '%s int main(void) { return 0; }\n' "${2-}" | cc -x c -o "$1" -
  codesign --remove-signature "$1" # the linker's own
}
program "$out/notices"
# <server> <name> <writes> [more code]: the app of one configuration.
build() {
  rm -rf "$app"; mkdir -p "$app/vendor-web/assets" "$app/zh-Hans.lproj" "$app/zh-Hant.lproj"
  touch "$app/vendor-web/index.html" "$app/Assets.car"
  echo plain > "$app/vendor-web/assets/index.js"
  program "$app/PetalBook" "const char *first = \"first\"; const char *server = \"$1\"; ${4-}"
  cp PetalBook/PrivacyInfo.xcprivacy "$app/"
  for entry in "CFBundleIdentifier string app.petalbook.ios" "CFBundleExecutable string PetalBook" "CFBundleDisplayName string $2" \
    "CFBundleShortVersionString string 1.2.3" "CFBundleVersion string 202612310405.7" \
    "CFBundleSupportedPlatforms array" "CFBundleSupportedPlatforms:0 string iPhoneOS" "PBEngineWrites string $3" "PBInterfaceUpdates string NO" \
    "NSCameraUsageDescription string a" "NSMicrophoneUsageDescription string b" "CFBundleIcons dict" "CFBundleIcons:CFBundlePrimaryIcon dict" \
    "CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName string PetalBook" "PBPushGroup string app.petalbook.push" \
    "UIBackgroundModes array" "UIBackgroundModes:0 string remote-notification"; do set_plist "Add :$entry"; done
  mkdir -p "$extension"
  cp "$out/notices" "$extension/PetalBookNotices"
  for entry in "CFBundleIdentifier string app.petalbook.ios.push" "CFBundleExecutable string PetalBookNotices" "CFBundlePackageType string XPC!" \
    "CFBundleShortVersionString string 1.2.3" "CFBundleVersion string 202612310405.7" "CFBundleSupportedPlatforms array" \
    "CFBundleSupportedPlatforms:0 string iPhoneOS" "PBPushGroup string app.petalbook.push" "NSExtension dict" \
    "NSExtension:NSExtensionPointIdentifier string com.apple.usernotifications.service"; do set_extension "Add :$entry"; done
  for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
    /usr/libexec/PlistBuddy -c "Add :$key string c" "$app/zh-Hans.lproj/InfoPlist.strings" >/dev/null
    /usr/libexec/PlistBuddy -c "Add :$key string c" "$app/zh-Hant.lproj/InfoPlist.strings" >/dev/null
  done
}
release() { build https://web.petalbook.app PetalBook NO; }
trial() { build $address PetalBook YES; }
# <file of rights> <code> <host> [commands for PlistBuddy, one a line]
sign_code() {
  sed -e "s/\$(SERVER_HOST)/$3/" -e "s/\$(AppIdentifierPrefix)//" -e "s/\$(APS_ENVIRONMENT)/production/" "$1" > "$out/rights.plist"
  [ -z "${4-}" ] || printf '%s\n' "$4" | while IFS= read -r edit; do /usr/libexec/PlistBuddy -c "$edit" "$out/rights.plist" >/dev/null || exit 1; done
  codesign --force --sign - --entitlements "$out/rights.plist" "$2" 2>/dev/null || wrong "$2 was not signed"
}
# <host> [edits of the app's rights] [edits of the extension's]: the extension first.
sign() {
  [ ! -d "$extension" ] || sign_code Config/PetalBookNotices.entitlements "$extension" "$1" "${3-}"
  sign_code Config/PetalBook.entitlements "$app" "$1" "${2-}"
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
trial; sign test.example.com "Add :com.apple.security.application-groups array"; bad "more than this version may: com.apple.security" testflight $all
trial; set_plist "Set :PBEngineWrites NO"; bad "PBEngineWrites is 'NO', and a testflight build has 'YES'" testflight $all
build $address "PetalBook Test" YES; sign test.example.com; right test $all; bad "named 'PetalBook Test', not 'PetalBook'" testflight $all
trial; sign test.example.com; bad "not signed for distribution" --store testflight $all
set_plist "Add :Late string x"; bad "signature of the app is broken" testflight "$app"
unset TEST_SERVER
release; right release $all; grep -qF "it is not signed, so" "$out/said" || wrong "should say that it is not signed"
bad "it is not signed" --store release $all
bad "not 1.2.4" release "$app" 1.2.4 202612310405.7
ICON=512; export ICON; bad "no icon of 1024" release $all; unset ICON
release; set_plist "Add :PBDevOrigin string http://localhost:5173"; bad "Info.plist has PBDevOrigin" release $all
for word in true false; do
  release; set_plist "Add :ITSAppUsesNonExemptEncryption bool $word"; bad "the app answers Apple's question about encryption" release $all
  release; set_extension "Add :ITSAppUsesNonExemptEncryption bool $word"; bad "the extension answers Apple's question about encryption" release $all
done
release; set_plist "Set :UIBackgroundModes:0 audio"; bad "background modes are ['audio']" release $all
release; set_plist "Delete :UIBackgroundModes"; bad "remote-notification is missing" release $all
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

# The extension: exactly one, and what it is.
host=web.petalbook.app
one="exactly one extension"
release; rm -rf "$app/PlugIns"; sign $host; bad "$one" release $all
release; cp -R "$extension" "$app/PlugIns/Other.appex"; sign $host; codesign --force --sign - "$app/PlugIns/Other.appex" 2>/dev/null; bad "$one" release $all
release; mkdir "$app/Extensions"; cp -R "$extension" "$app/Extensions/"; bad "$one" release $all
release; mv "$extension" "$app/PlugIns/Other.appex"; bad "$one" release $all
release; set_extension "Set :CFBundleIdentifier app.petalbook.ios.other"; sign $host; bad "identifier of the extension is not" release $all
for number in CFBundleShortVersionString CFBundleVersion; do
  release; set_extension "Set :$number 9"; sign $host; bad "another version or build number" release $all
done
release; set_extension "Set :CFBundleSupportedPlatforms:0 iPhoneSimulator"; sign $host; bad "extension is made for the simulator" release $all
release; set_extension "Set :NSExtension:NSExtensionPointIdentifier com.apple.share-services"; sign $host; bad "point of the extension" release $all
# What it may not hold.
release; program "$extension/PetalBookNotices" 'const char *go = "runtime.goexit";'; sign $host; bad "extension holds the engine" release $all
release; mkdir -p "$extension/Frameworks/PetalBookEngine.framework"; bad "extension holds the engine" release $all
release; mkdir "$extension/vendor-web"; sign $host; bad "extension holds the interface" release $all
release; echo x > "$extension/page.html"; sign $host; bad "extension holds the interface" release $all
release; echo web.petalbook.app > "$extension/server.txt"; sign $host; bad "address of a server" release $all
release; program "$extension/PetalBookNotices" 'const char *more = "https://elsewhere.invalid";'; sign $host; bad "address of a server" release $all
release; program "$extension/PetalBookNotices" 'const char *mark = "DebugDriver";'; sign $host; bad "the app holds DebugDriver" release $all

# The keychain groups: the app's own first, and the extension has the one for notices alone.
keys=keychain-access-groups
swap="Set :$keys:0 app.petalbook.push
Set :$keys:1 app.petalbook.ios"
release; sign $host "$swap"; bad "keychain groups of the app are not its own first" release $all
release; sign $host "Delete :$keys:1"; bad "keychain groups of the app are not" release $all
release; sign $host "Add :$keys: string app.petalbook.other"; bad "keychain groups of the app are not" release $all
release; sign $host "Delete :$keys"; bad "keychain groups of the app are not" release $all
release; sign $host "" "Add :$keys: string app.petalbook.ios"; bad "may read the app's own keychain group" release $all
release; sign $host "" "Set :$keys:0 app.petalbook.ios"; bad "may read the app's own keychain group" release $all
release; sign $host "" "Set :$keys:0 *"; bad "keychain group for notices alone" release $all
release; sign $host "" "Delete :$keys"; bad "keychain group for notices alone" release $all
release; sign $host "" "Add :aps-environment string production"; bad "extension asks for more than it may: aps-environment" release $all
release; sign_code Config/PetalBook.entitlements "$app" $host; rm -rf "$extension/_CodeSignature"; codesign --remove-signature "$extension/PetalBookNotices"
bad "the extension is not signed" release $all
release; set_plist "Set :PBPushGroup app.petalbook.ios"; sign $host; bad "PBPushGroup is not the group" release $all
release; set_extension "Set :PBPushGroup app.petalbook.ios"; sign $host; bad "PBPushGroup is not the group" release $all
release; set_extension "Delete :PBPushGroup"; bad "PBPushGroup is not the group" release $all # not signed at all

# Which of Apple's services.
other="Set :aps-environment development"
debugged="Add :get-task-allow bool true"
release; sign $host "$other"; bad "aps-environment is not production" release $all
release; sign $host "Delete :aps-environment"; bad "aps-environment is not production" release $all
release; sign $host "$other
$debugged"; right release $all
bad "aps-environment is not production" --store release $all
export TEST_SERVER=$address; trial; sign test.example.com "$other"; bad "aps-environment is not production" testflight $all; unset TEST_SERVER

# Signed by a team, as scripts/release-adhoc.sh fills it in: the prefix is everywhere, or the check stops.
release; sh scripts/release-adhoc.sh "$app" $host TEAM. >/dev/null 2>&1 || wrong "release-adhoc.sh should sign with a prefix"; right release $all
codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -qF '<string>TEAM.app.petalbook.ios</string><string>TEAM.app.petalbook.push</string>' || wrong "the groups should have the prefix, the app's own first"
own_app="Add :application-identifier string TEAM.app.petalbook.ios"
own_extension="Add :application-identifier string TEAM.app.petalbook.ios.push"
team_app="$own_app
Set :$keys:0 TEAM.app.petalbook.ios
Set :$keys:1 TEAM.app.petalbook.push"
team_extension="$own_extension
Set :$keys:0 TEAM.app.petalbook.push"
team() { release; set_plist "Set :PBPushGroup TEAM.app.petalbook.push"; set_extension "Set :PBPushGroup TEAM.app.petalbook.push"; }
team; sign $host "$team_app" "$team_extension"; right release $all
release; sign $host "$team_app" "$team_extension"; bad "PBPushGroup is not the group" release $all
team; sign $host "$own_app" "$team_extension"; bad "keychain groups of the app are not" release $all
team; sign $host "$team_app" "$own_extension"; bad "keychain group for notices alone" release $all
team; sign $host "$team_app" "$team_extension
Set :application-identifier TEAM.app.petalbook.ios"; bad "extension is signed with another application identifier" release $all
release; sign $host; bad "names no application identifier" --store release $all
release; rm -rf "$app/PlugIns"; ! sh scripts/release-adhoc.sh "$app" $host >/dev/null 2>&1 || wrong "release-adhoc.sh should stop without the extension"

# scripts/release-archive.sh from end to end, with a stand-in for Xcode that leaves the sample unsigned.
release; rm -rf "$out/unsigned"; cp -R "$out/PetalBook.xcarchive" "$out/unsigned"
fresh; mkdir -p "$out/repo/PetalBook" "$out/archiver"
cp PetalBook/PrivacyInfo.xcprivacy PetalBook/InfoPlist.xcstrings "$out/repo/PetalBook/"
# shellcheck disable=SC2016 # the stand-in expands them
printf '#!/bin/sh\nmkdir -p build && cp -R "%s" build/PetalBook.xcarchive\n' "$out/unsigned" > "$out/archiver/xcodebuild"
chmod +x "$out/archiver/xcodebuild"
env -u TEST_SERVER PATH="$out/archiver:$out/icon:$PATH" sh "$out/repo/scripts/release-archive.sh" release 1.2.3 202612310405.7 > "$out/said" 2>&1 ||
  wrong "release-archive.sh should sign an app with its extension: $(cat "$out/said")"
grep -qF "ok: the extension has the keychain group for notices alone" "$out/said" || wrong "the archive's extension was not checked"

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
# <file> <uuid> <App ID> <year> [edit]
make() {
  rm -f "$out/$1.plist"
  for entry in "UUID string $2" "TeamIdentifier array" "TeamIdentifier:0 string TEAM" "Entitlements dict" \
    "Entitlements:application-identifier string TEAM.$3" "Entitlements:keychain-access-groups array" "Entitlements:keychain-access-groups:0 string TEAM.*"; do
    /usr/libexec/PlistBuddy -c "Add :$entry" "$out/$1.plist" >/dev/null
  done
  plutil -insert ExpirationDate -date "$4-01-01T00:00:00Z" "$out/$1.plist"
  [ -z "${5-}" ] || /usr/libexec/PlistBuddy -c "$5" "$out/$1.plist"
}
seal() { openssl cms -sign -nodetach -binary -in "$out/$1.plist" -signer "$out/c.pem" -inkey "$out/k.pem" -outform DER -out "$out/$1.der" 2>/dev/null; }
# [year] [edit]: the app's, and the extension's as it should be.
profile() {
  make p 0-1 app.petalbook.ios "${1-2098}"
  for entry in "com.apple.developer.applesignin array" "com.apple.developer.applesignin:0 string Default" \
    "com.apple.developer.associated-domains string *" "aps-environment string production"; do
    /usr/libexec/PlistBuddy -c "Add :Entitlements:$entry" "$out/p.plist" >/dev/null
  done
  [ -z "${2-}" ] || /usr/libexec/PlistBuddy -c "$2" "$out/p.plist"
  seal p
  make n 0-2 app.petalbook.ios.push 2098; seal n
}
# [year] [edit]: another one for the extension.
notices() { make n 0-2 app.petalbook.ios.push "${1-2098}" "${2-}"; seal n; }
signing() {
  GITHUB_ACTIONS=true PROVISIONING_PROFILE=$(base64 -i "$out/p.der") PROVISIONING_PROFILE_NOTICES=$(base64 -i "$out/n.der") \
    DISTRIBUTION_CERTIFICATE=eA== DISTRIBUTION_CERTIFICATE_PASSWORD=x "$@"
}
sign_says() {
  ! PATH="$out/bin:$PATH" signing sh scripts/release-sign.sh release 1.2.3 1 > "$out/said" 2>&1 || wrong "signing should stop: $1"
  grep -qF "$1" "$out/said" || wrong "signing should say '$1', but said: $(cat "$out/said")"
}
profile; sign_says "reached: create-keychain"
profile 2020; sign_says "PROVISIONING_PROFILE: the profile ended on 2020"
profile 2098 "Set :Entitlements:application-identifier TEAM.org.example.other"; sign_says "not for app.petalbook.ios"
profile 2098 "Delete :Entitlements:com.apple.developer.applesignin"; sign_says "no Sign in with Apple"
profile 2098 "Delete :Entitlements:com.apple.developer.associated-domains"; sign_says "no Associated Domains"
profile 2098 "Delete :Entitlements:aps-environment"; sign_says "no push for production"
profile 2098 "Set :Entitlements:aps-environment development"; sign_says "no push for production"
profile 2098 "Add :ProvisionedDevices array"; sign_says "not of the kind App Store Connect"
second="PROVISIONING_PROFILE_NOTICES: the profile"
profile; notices 2020; sign_says "$second ended on 2020"
profile; notices 2098 "Set :Entitlements:application-identifier TEAM.app.petalbook.ios"; sign_says "$second is not for app.petalbook.ios.push"
profile; notices 2098 "Set :Entitlements:application-identifier TEAM.*"; sign_says "$second is not for app.petalbook.ios.push"
profile; notices 2098 "Add :ProvisionedDevices array"; sign_says "$second is not of the kind App Store Connect"
profile; notices 2098 "Add :ProvisionsAllDevices bool true"; sign_says "$second is not of the kind App Store Connect"
profile; notices 2098 "Delete :Entitlements:keychain-access-groups"; sign_says "$second has no keychain group"
profile; notices 2098 "Set :UUID 0-1"; sign_says "$second has the id of the app's"
profile; make n 0-2 app.petalbook.ios.push 2098 "Set :TeamIdentifier:0 OTHER"
/usr/libexec/PlistBuddy -c "Set :Entitlements:application-identifier OTHER.app.petalbook.ios.push" -c "Set :Entitlements:keychain-access-groups:0 OTHER.*" "$out/n.plist"
seal n; sign_says "$second is of another team"
profile; echo nothing > "$out/n.der"; sign_says "PROVISIONING_PROFILE_NOTICES is no profile"

# Up to the export, in a copy of the repository with the unsigned archive: `security` does nothing but read the profiles, with the real home
# folder, which it needs for that. The profiles are installed in another one, and Xcode only keeps its options.
mkdir -p "$out/all" "$out/home"
# shellcheck disable=SC2016 # the stand-ins expand them
printf '#!/bin/sh\ncase "$1" in cms) HOME="%s" exec /usr/bin/security "$@" ;; find-identity) echo "  1) 0 \\"Apple Distribution: test (TEAM)\\"" ;; esac\n' "$HOME" > "$out/all/security"
# shellcheck disable=SC2016
printf '#!/bin/sh\nwhile [ $# -gt 1 ]; do shift; done\ncp "$1" "%s"; exit 65\n' "$out/options.plist" > "$out/all/xcodebuild"
chmod +x "$out/all/security" "$out/all/xcodebuild"
fresh; mkdir -p "$out/repo/PetalBook"
cp PetalBook/PrivacyInfo.xcprivacy PetalBook/InfoPlist.xcstrings "$out/repo/PetalBook/"
cp -R "$out/unsigned" "$out/repo/build/PetalBook.xcarchive"
profile
! HOME="$out/home" PATH="$out/all:$PATH" signing sh "$out/repo/scripts/release-sign.sh" release 1.2.3 202612310405.7 > "$out/said" 2>&1 || wrong "signing should end at Xcode"
[ -f "$out/options.plist" ] || wrong "signing did not reach the export: $(cat "$out/said")"
for pair in "app.petalbook.ios 0-1" "app.petalbook.ios.push 0-2"; do
  [ "$(/usr/libexec/PlistBuddy -c "Print :provisioningProfiles:${pair% *}" "$out/options.plist")" = "${pair#* }" ] || wrong "the export should name the profile of ${pair% *}"
done
signed="$out/repo/build/PetalBook.xcarchive/Products/Applications/PetalBook.app"
for code in "$signed" "$signed/PlugIns/PetalBookNotices.appex"; do
  [ "$(plutil -extract PBPushGroup raw -o - "$code/Info.plist")" = TEAM.app.petalbook.push ] || wrong "PBPushGroup should have the team's prefix before the export"
done
PATH="$out/icon:$PATH" python3 scripts/check-archive.py release "$signed" > "$out/said" 2>&1 || wrong "what goes into the export should pass: $(cat "$out/said")"
# Both halves of the workflow that need the second profile have it.
[ "$(grep -c 'PROVISIONING_PROFILE_NOTICES: \${{ secrets.PROVISIONING_PROFILE_NOTICES }}' .github/workflows/release.yml)" = 2 ] || wrong "release.yml should give the second profile twice"
grep -q 'for name in .* PROVISIONING_PROFILE_NOTICES ' .github/workflows/release.yml || wrong "release.yml should miss the second profile"
echo "release: all as expected"
