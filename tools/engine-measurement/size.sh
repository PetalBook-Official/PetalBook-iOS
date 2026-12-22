#!/bin/sh
# How much the library adds to the app: a stripped release build for a device,
# unsigned, with and without it. Run ./build-ios.sh first.
set -eu
cd "$(dirname "$0")"
build() {
  name=$1; shift
  xcodebuild -quiet -project App/EngineTest.xcodeproj -scheme EngineTest -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build/size/$name \
    CODE_SIGNING_ALLOWED=NO DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES \
    STRIP_STYLE=all "$@" build >&2
  app=build/size/$name/Build/Products/Release-iphoneos/EngineTest.app
  ditto -c -k --keepParent $app build/size/$name.zip
  echo "$name $(stat -f %z $app/EngineTest) $(find $app -type f -exec stat -f %z {} + | awk '{s+=$1} END {print s}') $(stat -f %z build/size/$name.zip)"
}
rm -rf build/size
mkdir -p build/size
{
  build with
  build without ENGINE_LDFLAGS= SWIFT_ACTIVE_COMPILATION_CONDITIONS=NO_ENGINE
} | awk '
  BEGIN { printf "%-8s %12s %12s %12s\n", "library", "binary MB", "app MB", "zipped MB" }
  { printf "%-8s %12.2f %12.2f %12.2f\n", $1, $2/1e6, $3/1e6, $4/1e6; b[$1]=$2; a[$1]=$3; z[$1]=$4 }
  END { printf "%-8s %12.2f %12.2f %12.2f\n", "adds", (b["with"]-b["without"])/1e6, (a["with"]-a["without"])/1e6, (z["with"]-z["without"])/1e6 }'
