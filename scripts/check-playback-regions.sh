#!/bin/bash
# Edge detection while a song downloads: at most two decodes, and the same
# edges as detecting every second. Generated audio by default; pass
# file@duration@download-seconds to measure real tracks (they are only read).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
NATIVE="$ROOT/AppleApp/Frameworks/NativeCoreFFI.xcframework/macos-arm64"
if [ $# -eq 0 ]; then
  python3 -I - "$WORK/song.wav" <<'PY'
import math, struct, sys, wave
rate, out = 22050, wave.open(sys.argv[1], "wb")
out.setnchannels(2); out.setsampwidth(2); out.setframerate(rate)
tone = b"".join(struct.pack("<hh", v, v) for v in (int(9000 * math.sin(i * 0.1253)) for i in range(rate)))
quiet = bytes(rate * 4)
out.writeframes(quiet * 4 + tone * 80 + quiet * 6)
PY
  set -- "$WORK/song.wav@90@6" "$WORK/song.wav@90@1"
fi
xcrun swiftc -module-cache-path "$WORK/modules" -parse-as-library -o "$WORK/verify" \
 -F "$NATIVE" -framework NativeCoreFFI -framework CoreAudio -framework AudioToolbox \
 "$ROOT/AppleApp/Generated/NativeCore.swift" \
 "$ROOT/AppleApp/Sources/PlaybackSession/PlaybackRegionStore.swift" \
 "$ROOT/scripts/regions-verify/Stubs.swift" "$ROOT/scripts/regions-verify/main.swift"
mkdir "$WORK/home"
CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" "$WORK/verify" "$WORK" "$@"
