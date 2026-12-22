#!/bin/sh
# Copies the repositories the app kept (one for each space, and one for each
# suspend test) to the Mac and checks them with git.
#   ./fsck.sh simulator <simulator id> <folder>
#   ./fsck.sh device <device id or name> <folder> [one repository]
# The folder must not exist yet. It also shows what git status says in each,
# which is nothing unless a suspend test was ended in the middle.
set -eu
[ $# = 3 ] || [ $# = 4 ] || { sed -n '2,7p' "$0" >&2; exit 2; }
bundle=${BUNDLE_ID:-app.petalbook.ios.enginetest}
[ ! -e "$3" ] || { echo "$3 exists" >&2; exit 2; }
case $1 in
  simulator)
    data=$(xcrun simctl get_app_container "$2" "$bundle" data)
    cp -Rc "$data/Documents/engine/final${4:+/$4}" "$3" ;;
  device)
    xcrun devicectl device copy from --device "$2" --domain-type appDataContainer \
      --domain-identifier "$bundle" --source "Documents/engine/final${4:+/$4}" --destination "$3" ;;
  *) echo "simulator or device" >&2; exit 2 ;;
esac
bad=0 found=0
for git in $(find "$3" -type d -name .git | sort); do
  repo=${git%/.git}
  found=$((found + 1))
  echo "== ${repo#"$3"/}"
  git -C "$repo" -c core.fileMode=false fsck --full || bad=$((bad + 1))
  git -C "$repo" -c core.fileMode=false status --porcelain | head -5
done
echo "$found repositories, $bad with fsck errors"
[ $found -gt 0 ] && [ $bad = 0 ]
