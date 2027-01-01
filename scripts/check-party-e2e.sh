#!/usr/bin/env bash
#
# Listen Together end to end, on this Mac: the app's own party server, socket,
# store and player binding over the real Kotlin client, one process per device.
# The player is a stand-in; audio, the camera and a second machine are not covered.
#
# Needs BitChordShared.xcframework (./scripts/build-shared-framework.sh) and a
# Wi-Fi or Ethernet address. Uses no Keychain.

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/AppleApp"
FW="$APP/Frameworks/BitChordShared.xcframework/macos-arm64"
DIR="${TMPDIR:-/tmp}/bitchord-party-e2e"

rm -rf "$DIR"
mkdir -p "$DIR"

xcrun swiftc \
  -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  -target arm64-apple-macos15.0 \
  -swift-version 5 \
  -parse-as-library \
  -F "$FW" \
  -framework BitChordShared \
  -o "$DIR/party" \
  "$APP/Sources/PlaybackSession/LocalPartyServer.swift" \
  "$APP/Sources/PlaybackSession/PartySocket.swift" \
  "$APP/Sources/PlaybackSession/PartySync.swift" \
  "$APP/Sources/UI/PartyStore.swift" \
  "$APP/Sources/PlaybackSession/QueueEntry.swift" \
  "$APP/Sources/PlaybackSession/PlaybackQueuePolicy.swift" \
  "$ROOT/scripts/party-verify/main.swift"

cleanup() {
  for name in host anna bo cleo server; do defaults delete "bcparty-$name" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT
python3 -I "$ROOT/scripts/party-verify/drive.py" "$DIR/party"
