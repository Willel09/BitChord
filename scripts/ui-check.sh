#!/bin/zsh
# Compile-check the Apple app without signing, from whichever checkout or
# worktree this script lives in.
#
#   scripts/ui-check.sh mac|ios
#
# Machine-wide at most 2 builds run at once (8 GB RAM); others wait for a slot.
# Each checkout has its own DerivedData. Prints errors and a final result line.
set -u
source ~/.local/toolchain/env.sh 2>/dev/null
cd "$(dirname "$0")/../AppleApp" || exit 2
root=$(cd .. && pwd)
key=$(print -n "$root" | shasum | cut -c1-10)
derived=/tmp/bitchord-dd-$key

case ${1:-mac} in
    mac) destination='generic/platform=macOS' ;;
    ios) destination='generic/platform=iOS' ;;
    *) echo "usage: $0 mac|ios" >&2; exit 2 ;;
esac

lock=""
announced=0
while [[ -z $lock ]]; do
    for slot in 1 2; do
        candidate=/tmp/bitchord-build-slot-$slot.lock
        [[ -n $(find "$candidate" -maxdepth 0 -mmin +40 2>/dev/null) ]] && rmdir "$candidate" 2>/dev/null
        if mkdir "$candidate" 2>/dev/null; then lock=$candidate; break; fi
    done
    if [[ -z $lock ]]; then
        (( announced )) || echo "waiting for a free build slot…" >&2
        announced=1
        sleep 5
    fi
done
trap 'rmdir "$lock" 2>/dev/null' EXIT INT TERM

xcodegen generate --spec project.yml --quiet || exit 3
xcodebuild -project BitChord.xcodeproj -scheme BitChord -destination "$destination" \
    -configuration Debug -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" build -quiet 2>&1 \
    | grep -E '^/.*error:' | sort -u | head -80
status=${pipestatus[1]}
if (( status == 0 )); then echo "BUILD OK (${1:-mac})"; else echo "BUILD FAILED (${1:-mac}) status=$status"; fi
exit $status
