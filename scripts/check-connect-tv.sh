#!/usr/bin/env bash
#
# The Samsung TV as a BitChord Connect device: the app's own Swift session
# layer against the TV's own service (Node) and page code (remote.js, player.js,
# queue.js), on this machine. Silent: the audio element is a stand-in.
# Needs Node; the TV installer's copy is used when none is on the PATH.

set -euo pipefail

cd "$(dirname "$0")/.."
NODE="${NODE:-$(command -v node || true)}"
if [ -z "$NODE" ]; then
  for candidate in "$HOME/Library/Application Support/BitChord/tv-installer/"node-*/bin/node; do
    [ -x "$candidate" ] && NODE="$candidate"
  done
fi
[ -n "$NODE" ] || { echo "Node is needed: set NODE=/path/to/node" >&2; exit 1; }

CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bitchord-connect-tv.XXXXXX")"
trap 'rm -rf "$CHECK_DIR"' EXIT
CONNECT="AppleApp/Sources/PlaybackSession/Connect"

xcrun swiftc \
  -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  -target arm64-apple-macos15.0 \
  -swift-version 5 \
  -o "$CHECK_DIR/check" \
  "$CONNECT/ConnectCrypto.swift" \
  "$CONNECT/ConnectProtocol.swift" \
  "$CONNECT/ConnectDiscovery.swift" \
  "$CONNECT/ConnectSession.swift" \
  "$CONNECT/ConnectSyncPolicy.swift" \
  scripts/connect-tv-verify/main.swift

"$NODE" scripts/connect-tv-verify/tv.js "$CHECK_DIR/check"
