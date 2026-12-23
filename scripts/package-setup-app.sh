#!/usr/bin/env bash
# Builds "BitChord iPhone Setup.app" (Release, ad-hoc signed), bundles the
# bitchord-setup CLI and the latest BitChord IPA, zips to build/release/.
# Usage: scripts/package-setup-app.sh [path/to/bitchord-setup]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLI="${1:-$ROOT/sideload/target/release/bitchord-setup}"
[ -x "$CLI" ] || { echo "CLI not found/executable: $CLI" >&2; exit 1; }
IPA="$(ls -t "$ROOT"/build/release/*.ipa 2>/dev/null | head -1 || true)"
[ -n "$IPA" ] || { echo "No IPA in $ROOT/build/release" >&2; exit 1; }
[ -f "$HOME/.local/toolchain/env.sh" ] && source "$HOME/.local/toolchain/env.sh"
DD="${DERIVED_DATA:-$ROOT/build/setup-app-dd}"
( cd "$ROOT/SetupApp" && xcodegen generate )
xcodebuild -project "$ROOT/SetupApp/BitChordSetup.xcodeproj" -scheme BitChordSetup \
  -configuration Release -derivedDataPath "$DD" -jobs 4 CODE_SIGNING_ALLOWED=NO build
APP_SRC="$DD/Build/Products/Release/BitChord iPhone Setup.app"
OUT="$ROOT/build/release"; mkdir -p "$OUT"
APP="$OUT/BitChord iPhone Setup.app"
rm -rf "$APP"; cp -R "$APP_SRC" "$APP"
mkdir -p "$APP/Contents/Resources"
cp "$CLI" "$APP/Contents/Resources/bitchord-setup"
chmod +x "$APP/Contents/Resources/bitchord-setup"
cp "$IPA" "$APP/Contents/Resources/BitChord.ipa"
shasum -a 256 "$APP/Contents/Resources/BitChord.ipa" | cut -d' ' -f1 > "$APP/Contents/Resources/BitChord.ipa.sha256"
codesign --force --deep --sign - "$APP/Contents/Resources/bitchord-setup"
codesign --force --deep --sign - "$APP"
ZIP="$OUT/BitChord-iPhone-Setup-Mac.zip"
rm -f "$ZIP"
( cd "$OUT" && ditto -c -k --keepParent "BitChord iPhone Setup.app" "$ZIP" )
echo "Wrote $ZIP"
