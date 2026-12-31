#!/bin/sh
# The commit of Core that engine/go.mod names. The interface of a build comes from it too: one Core for both.
set -eu
cd "$(dirname "$0")/.."
pin=$(sed -nE 's|^replace petalbook\.app/core => github\.com/PetalBook-Official/PetalBook-Core v[^ ]*-([0-9a-f]{12})$|\1|p' engine/go.mod)
printf '%s\n' "$pin" | grep -qxE '[0-9a-f]{12}' || { echo "error: engine/go.mod names no commit of Core" >&2; exit 1; }
echo "$pin"
