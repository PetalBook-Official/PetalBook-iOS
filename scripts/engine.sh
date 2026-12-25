#!/bin/sh
# Builds Core's engine for a phone (engine/) as a library and puts it where the app takes it from: scripts/engine.sh
# Core is the version engine/go.mod names, and Go the version below, from go.dev. The same sources and the same Xcode
# give the same bytes, wherever they are built.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
# The newest release of the Go that Core's go.mod asks for, with the checksums of https://go.dev/dl/.
go=1.27.5
case $(uname -m) in
arm64) arch=arm64 sum=fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0 ;;
*) echo "scripts/engine.sh: a Mac with Apple silicon is needed" >&2; exit 1 ;;
esac

root="${XDG_CACHE_HOME:-$HOME/Library/Caches}/petalbook-build/go$go"
mkdir -p "$(dirname "$root")"
# Beside it, so that a whole Go comes into its place in one step.
work=$(mktemp -d "$(dirname "$root")/work.XXXXXX")
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
if [ ! -x "$root/bin/go" ]; then
  curl -fsSL -o "$work/go.tar.gz" "https://go.dev/dl/go$go.darwin-$arch.tar.gz"
  echo "$sum  $work/go.tar.gz" | shasum -a 256 -c - >/dev/null || { echo "scripts/engine.sh: what go.dev gave is not go$go" >&2; exit 1; }
  tar -xzf "$work/go.tar.gz" -C "$work"
  rm -rf "$root"
  mv "$work/go" "$root"
fi

# Nothing of this Mac's own settings, nor a go.work beside the repository.
export GOROOT="$root" GOTOOLCHAIN=local GOENV=off GOWORK=off GOFLAGS=-mod=readonly CGO_ENABLED=1 GOOS=ios GOARCH=arm64 ZERO_AR_DATE=1
unset CGO_LDFLAGS CGO_CPPFLAGS GOEXPERIMENT GOARM64 GOFIPS140 SDKROOT
# Go's symbols stay, so that a report of a crash says where it was. No debug information of C and no build id: both
# hold the place of Xcode.
export CGO_CFLAGS="-O2 -g0"
for sdk in iphoneos iphonesimulator; do
  target=arm64-apple-ios18.0
  [ $sdk = iphoneos ] || target=$target-simulator
  mkdir -p "$work/$sdk/Headers"
  (cd "$here/engine" && CC="'$(xcrun --sdk $sdk -f clang)' -isysroot '$(xcrun --sdk $sdk --show-sdk-path)' -target $target" \
    "$root/bin/go" build -trimpath -buildvcs=false -ldflags="-buildid=" -buildmode=c-archive -o "$work/$sdk/libPetalBookEngine.a" ./lib)
  mv "$work/$sdk/libPetalBookEngine.h" "$work/$sdk/Headers/PetalBookEngine.h"
  # What Go itself needs of the system is linked by whoever imports the module.
  printf 'module PetalBookEngine {\n  header "PetalBookEngine.h"\n  link framework "CoreFoundation"\n  link framework "Security"\n  link "resolv"\n  export *\n}\n' > "$work/$sdk/Headers/module.modulemap"
done
xcodebuild -create-xcframework -output "$work/PetalBookEngine.xcframework" \
  -library "$work/iphoneos/libPetalBookEngine.a" -headers "$work/iphoneos/Headers" \
  -library "$work/iphonesimulator/libPetalBookEngine.a" -headers "$work/iphonesimulator/Headers" >/dev/null
# The licences of what is in it: Core's own list, which has to name every module of this library.
licenses="$(cd "$here/engine" && "$root/bin/go" list -m -f '{{.Dir}}' petalbook.app/core)/internal/thirdparty/go-licenses.txt"
for module in $(cd "$here/engine" && "$root/bin/go" list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}{{end}}{{end}}' ./lib | sort -u); do
  case $module in petalbook.app/core) continue ;; esac
  grep -q "^$module v" "$licenses" || { echo "scripts/engine.sh: no licence of $module in Core's list" >&2; exit 1; }
done
install -m 644 "$licenses" "$work/Licenses.txt"
rm -rf "$here/vendor-engine"
mkdir "$here/vendor-engine"
mv "$work/PetalBookEngine.xcframework" "$work/Licenses.txt" "$here/vendor-engine/"
echo "vendor-engine: Core $(cd "$here/engine" && "$root/bin/go" list -m -f '{{.Replace.Version}}' petalbook.app/core), go$go"
