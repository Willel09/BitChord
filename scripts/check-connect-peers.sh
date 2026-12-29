#!/usr/bin/env bash
#
# Two BitChord Connect peers over loopback, using the app's own session layer.
# Listens on port 47999 and browses Bonjour; needs no window server and no
# second device. QUIET_SECONDS (default 75) is how long the link stays silent.

set -euo pipefail

cd "$(dirname "$0")/.."
CHECK_DIR="${TMPDIR:-/tmp}/bitchord-connect-peers"
CONNECT="AppleApp/Sources/PlaybackSession/Connect"

rm -rf "$CHECK_DIR"
mkdir -p "$CHECK_DIR"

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
  scripts/connect-peers-verify/main.swift

status=0
"$CHECK_DIR/check" || status=1
rm -rf "$CHECK_DIR"
exit "$status"
