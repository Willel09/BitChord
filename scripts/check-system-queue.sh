#!/usr/bin/env bash
# The queue as Vorssaint's "Up next" reads it: a silent probe app answers with
# the shipping SystemPlaybackQueue, and Vorssaint's own adapter lists and jumps.
# Needs Vorssaint in /Applications. The probe plays no audio but is briefly the
# Mac's Now Playing app.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
bundle=app.bitchord.queueprobe
app="$scratch/Probe.app"
mkdir -p "$app/Contents/MacOS"
xcrun swiftc -module-cache-path "$scratch/module-cache" -o "$app/Contents/MacOS/Probe" \
  "$repo/AppleApp/Sources/PlaybackSession/SystemPlaybackQueue.swift" \
  "$repo/scripts/system-queue-verify/main.swift"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign -s - -f "$app" 2>/dev/null
python3 -I "$repo/scripts/system-queue-verify/drive.py" "$app" "$bundle" "$scratch/probe.log"
