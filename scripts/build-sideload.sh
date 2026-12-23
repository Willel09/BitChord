#!/usr/bin/env bash
# sideload/ -> AppleApp/Frameworks/SideloadFFI.xcframework +
# AppleApp/Generated/Sideload.swift (UniFFI), plus the Mac CLI
# sideload/target/aarch64-apple-darwin/release/bitchord-setup.
# See docs/self-sign/CONTRACT.md.
#
#   scripts/build-sideload.sh                 iOS device + macOS + iOS Simulator slices
#   SIDELOAD_TARGETS="aarch64-apple-ios aarch64-apple-darwin" scripts/build-sideload.sh
#   JOBS=4 (default) limits parallel rustc jobs (8 GB machines).
#
# The macOS slice is the real library (the app target also builds for
# macOS); the Simulator slice compiles but can't reach a device.
#
# Refuses to write through a symlinked AppleApp/Frameworks or
# AppleApp/Generated (git worktrees share them with the main checkout);
# replace them with real copies first, or set SIDELOAD_ALLOW_SYMLINK=1.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/sideload"
unset CARGO_TARGET_DIR
export MACOSX_DEPLOYMENT_TARGET=15.0
export IPHONEOS_DEPLOYMENT_TARGET=18.0
export IPHONESIMULATOR_DEPLOYMENT_TARGET=18.0
JOBS="${JOBS:-4}"

for d in "$ROOT/AppleApp/Frameworks" "$ROOT/AppleApp/Generated"; do
  if [ -L "$d" ] && [ "${SIDELOAD_ALLOW_SYMLINK:-0}" != 1 ]; then
    echo "error: $d is a symlink (worktree?). Replace it with a real copy or set SIDELOAD_ALLOW_SYMLINK=1." >&2
    exit 1
  fi
done

read -r -a TARGETS <<< "${SIDELOAD_TARGETS:-aarch64-apple-ios aarch64-apple-darwin aarch64-apple-ios-sim}"
have_darwin=0
for t in "${TARGETS[@]}"; do [ "$t" = aarch64-apple-darwin ] && have_darwin=1; done
[ $have_darwin = 1 ] || TARGETS+=(aarch64-apple-darwin)   # bindgen reads the host library

for t in "${TARGETS[@]}"; do
  # --crate-type staticlib on its own: with "rlib" also requested cargo
  # skips LTO and the archive grows ~8x.
  cargo rustc -j "$JOBS" --release --target "$t" -p bitchord-sideload --features ios \
    --lib --crate-type staticlib
done

# Mac CLI for the setup app.
cargo build -j "$JOBS" --release --target aarch64-apple-darwin -p bitchord-setup

BINDINGS="$ROOT/sideload/bindings"
rm -rf "$BINDINGS/swift"
mkdir -p "$BINDINGS/swift"
cargo run -j "$JOBS" --release --quiet -p bitchord-sideload --features "ios uniffi/cli" --bin uniffi-bindgen -- \
  generate --library "target/aarch64-apple-darwin/release/libbitchord_sideload.a" \
  --language swift --out-dir "$BINDINGS/swift"

SWIFT_SRC="$(ls "$BINDINGS/swift/"*.swift | head -1)"
HEADER_SRC="$(ls "$BINDINGS/swift/"*.h | head -1)"
FFI_MODULE="$(basename "$HEADER_SRC" .h)"
mv "$SWIFT_SRC" "$BINDINGS/swift/Sideload.swift"
mv "$HEADER_SRC" "$BINDINGS/swift/SideloadFFI.h"
sed -i '' "s/$FFI_MODULE/SideloadFFI/g" "$BINDINGS/swift/Sideload.swift"

# The app also links NativeCoreFFI, another Rust staticlib: both export
# rust_eh_personality and a std panic symbol ("duplicate symbol" at link).
# Re-link our LTO object so it only exports the UniFFI API; the remaining
# archive members (compiler_builtins, ring asm) are pulled in lazily.
SYMS="$ROOT/sideload/target/sideload-exports.txt"
printf '_uniffi_*\n_ffi_bitchord_sideload_*\n_UNIFFI_META_*\n' > "$SYMS"
harden() {
  local lib="$1" out="$2" work member
  work="$(mktemp -d)"
  member="$(ar t "$lib" | grep '^bitchord_sideload-' | head -1)"
  (cd "$work" && ar x "$lib" "$member")
  xcrun ld -r -exported_symbols_list "$SYMS" "$work/$member" -o "$work/sideload_ffi.o"
  cp "$lib" "$out"
  ar d "$out" "$member"
  ar q "$out" "$work/sideload_ffi.o"
  ranlib "$out" 2>/dev/null || true
  rm -rf "$work"
  if nm -gU "$out" 2>/dev/null | grep -qE ' _rust_eh_personality$'; then
    echo "error: $out still exports rust_eh_personality" >&2; exit 1
  fi
}

MODULE_MAP='framework module SideloadFFI {
    umbrella header "SideloadFFI.h"
    export *
    module * { export * }
}'

STAGE="$ROOT/sideload/build-xcframework"
rm -rf "$STAGE"
CREATE_ARGS=()
platform_dir_for() { case "$1" in aarch64-apple-darwin) echo macos ;; aarch64-apple-ios) echo ios ;; *) echo ios-simulator ;; esac; }
min_os_for()       { case "$1" in aarch64-apple-darwin) echo 15.0 ;; *) echo 18.0 ;; esac; }
platform_name_for(){ case "$1" in aarch64-apple-darwin) echo MacOSX ;; aarch64-apple-ios) echo iPhoneOS ;; *) echo iPhoneSimulator ;; esac; }

for t in "${TARGETS[@]}"; do
  FW="$STAGE/$(platform_dir_for "$t")/SideloadFFI.framework"
  LIB="$ROOT/sideload/target/$t/release/SideloadFFI.a"
  harden "$ROOT/sideload/target/$t/release/libbitchord_sideload.a" "$LIB"
  if [ "$t" = aarch64-apple-darwin ]; then
    CONTENT="$FW/Versions/A"
    mkdir -p "$CONTENT/Headers" "$CONTENT/Modules" "$CONTENT/Resources"
    cp "$LIB" "$CONTENT/SideloadFFI"
    cp "$BINDINGS/swift/SideloadFFI.h" "$CONTENT/Headers/SideloadFFI.h"
    printf '%s\n' "$MODULE_MAP" > "$CONTENT/Modules/module.modulemap"
    ln -s A "$FW/Versions/Current"
    ln -s Versions/Current/Headers "$FW/Headers"
    ln -s Versions/Current/Modules "$FW/Modules"
    ln -s Versions/Current/Resources "$FW/Resources"
    ln -s Versions/Current/SideloadFFI "$FW/SideloadFFI"
    PLIST="$CONTENT/Resources/Info.plist"
  else
    mkdir -p "$FW/Headers" "$FW/Modules"
    cp "$LIB" "$FW/SideloadFFI"
    cp "$BINDINGS/swift/SideloadFFI.h" "$FW/Headers/SideloadFFI.h"
    printf '%s\n' "$MODULE_MAP" > "$FW/Modules/module.modulemap"
    PLIST="$FW/Info.plist"
  fi
  /usr/libexec/PlistBuddy \
    -c "Add :CFBundleDevelopmentRegion string en" \
    -c "Add :CFBundleExecutable string SideloadFFI" \
    -c "Add :CFBundleIdentifier string app.bitchord.BitChord.sideload-ffi" \
    -c "Add :CFBundleInfoDictionaryVersion string 6.0" \
    -c "Add :CFBundleName string SideloadFFI" \
    -c "Add :CFBundlePackageType string FMWK" \
    -c "Add :CFBundleShortVersionString string 0.1.0" \
    -c "Add :CFBundleVersion string 1" \
    -c "Add :CFBundleSupportedPlatforms array" \
    -c "Add :CFBundleSupportedPlatforms:0 string $(platform_name_for "$t")" \
    -c "Add :MinimumOSVersion string $(min_os_for "$t")" \
    "$PLIST" >/dev/null
  CREATE_ARGS+=(-framework "$FW")
done

mkdir -p "$ROOT/AppleApp/Frameworks" "$ROOT/AppleApp/Generated"
rm -rf "$ROOT/AppleApp/Frameworks/SideloadFFI.xcframework"
xcodebuild -create-xcframework "${CREATE_ARGS[@]}" \
  -output "$ROOT/AppleApp/Frameworks/SideloadFFI.xcframework" >/dev/null
cp "$BINDINGS/swift/Sideload.swift" "$ROOT/AppleApp/Generated/Sideload.swift"

echo "OK: AppleApp/Frameworks/SideloadFFI.xcframework + AppleApp/Generated/Sideload.swift"
echo "    Mac CLI: sideload/target/aarch64-apple-darwin/release/bitchord-setup"
