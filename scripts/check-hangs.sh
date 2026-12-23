#!/bin/bash
# Standalone Debug probe: synthetic history, no app launch, account or audio.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/bitchord-hangs.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fw="$PWD/AppleApp/Frameworks/BitChordShared.xcframework/macos-arm64"
src=AppleApp/Sources/PlaybackSession
xcrun swiftc -parse-as-library -D DEBUG -swift-version 5 -target arm64-apple-macos15.0 \
    -F "$fw" -framework BitChordShared -Xlinker -rpath -Xlinker "$fw" \
    "$src"/{QueueEntry,LastPlayed,ListeningStore,PlaybackQueuePolicy,SmartShuffleBridge}.swift \
    AppleApp/Sources/App/LoadingMonitor.swift scripts/hang-verify/check.swift -o "$tmp/check"
"$tmp/check" "$tmp"
