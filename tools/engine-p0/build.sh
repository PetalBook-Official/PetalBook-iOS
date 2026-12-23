#!/bin/sh
# Builds the trial's library for devices and simulators as build/EngineP0.xcframework: build.sh <path to PetalBook-Core>
set -eu
core=$(cd "${1:?usage: build.sh <path to PetalBook-Core>}" && pwd)
cd "$(dirname "$0")"
mkdir -p build
printf 'go 1.27\n\nuse (\n\t..\n\t%s\n)\n' "$core" > build/go.work
export GOWORK="$PWD/build/go.work" ZERO_AR_DATE=1
rm -rf build/EngineP0.xcframework
for sdk in iphoneos iphonesimulator; do
  target=arm64-apple-ios18.0
  [ $sdk = iphoneos ] || target=$target-simulator
  CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="$(xcrun --sdk $sdk -f clang) -isysroot $(xcrun --sdk $sdk --show-sdk-path) -target $target" \
    go build -trimpath -buildmode=c-archive -o build/$sdk/libEngineP0.a ./lib
  mkdir -p build/$sdk/include
  mv build/$sdk/libEngineP0.h build/$sdk/include/
  printf 'module EngineP0Library {\n  header "libEngineP0.h"\n  export *\n}\n' > build/$sdk/include/module.modulemap
done
xcodebuild -create-xcframework -library build/iphoneos/libEngineP0.a -headers build/iphoneos/include \
  -library build/iphonesimulator/libEngineP0.a -headers build/iphonesimulator/include -output build/EngineP0.xcframework
git -C "$core" describe --always --dirty > build/core.txt
