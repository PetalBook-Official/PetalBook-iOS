#!/bin/sh
# What the library adds to a stripped Release app for a device, unsigned. Run build.sh first.
set -eu
cd "$(dirname "$0")"
one() {
  name=$1; shift
  xcodebuild -quiet -project App/EngineP0.xcodeproj -scheme EngineP0 -configuration Release -destination generic/platform=iOS \
    -derivedDataPath build/size/$name CODE_SIGNING_ALLOWED=NO DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all "$@" build >&2
  app=build/size/$name/Build/Products/Release-iphoneos/EngineP0.app
  ditto -c -k --keepParent $app build/size/$name.zip
  echo "$name: program $(stat -f %z $app/EngineP0), zipped $(stat -f %z build/size/$name.zip) bytes"
}
rm -rf build/size; mkdir -p build/size
one with
one without SWIFT_ACTIVE_COMPILATION_CONDITIONS=NO_ENGINE
