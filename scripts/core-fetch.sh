#!/bin/sh
# Fetches the Core that engine/go.mod names into a new folder, for scripts/web.sh: scripts/core-fetch.sh <folder>
set -eu
folder=${1:?usage: scripts/core-fetch.sh <folder>}
[ ! -e "$folder" ] || { echo "error: $folder is there already" >&2; exit 1; }
pin=$(sh "$(dirname "$0")/core-pin.sh")
# go.mod has the first 12 digits only, which a server does not take as the name of a commit.
git clone -q --filter=blob:none --no-checkout https://github.com/PetalBook-Official/PetalBook-Core.git "$folder"
git -C "$folder" -c advice.detachedHead=false checkout -q "$pin"
echo "Core $(git -C "$folder" rev-parse HEAD)"
