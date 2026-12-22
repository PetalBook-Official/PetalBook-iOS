#!/bin/sh
# The files of the upload checks, all made here, none anybody's own: tools/uploads/files.sh <folder>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
swift "$here/photo.swift" "$1/photo.jpg"
swift "$here/../packaged-web/video.swift" "$1/clip.mp4"
# Over 100 MB, and nothing that compresses.
head -c 150000000 /dev/urandom > "$1/large.bin"
(cd "$1" && shasum -a 256 photo.jpg clip.mp4 large.bin | tee sha256.txt && ls -l photo.jpg clip.mp4 large.bin)
