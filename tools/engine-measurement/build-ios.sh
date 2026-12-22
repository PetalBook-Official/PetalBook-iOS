#!/bin/sh
# Builds the engine as a C library for the test app: build/iphoneos and
# build/iphonesimulator. Needs Go and Xcode.
set -eu
cd "$(dirname "$0")"
for sdk in iphoneos iphonesimulator; do
  target=arm64-apple-ios18.0
  [ $sdk = iphoneos ] || target=$target-simulator
  CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="$(xcrun --sdk $sdk -f clang) -isysroot $(xcrun --sdk $sdk --show-sdk-path) -target $target" \
    go build -trimpath -ldflags="-s -w" -buildmode=c-archive -o build/$sdk/libengine.a ./lib
  echo "build/$sdk/libengine.a"
done
