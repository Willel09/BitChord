#!/usr/bin/env bash
# sideload/ -> the Mac CLI sideload/target/aarch64-apple-darwin/release/bitchord-setup
# (used by BitChord iPhone Setup). JOBS=4 (default) limits rustc jobs (8 GB machines).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/sideload"
unset CARGO_TARGET_DIR
export MACOSX_DEPLOYMENT_TARGET=15.0
JOBS="${JOBS:-4}"

cargo build -j "$JOBS" --release --target aarch64-apple-darwin -p bitchord-setup

echo "OK: Mac CLI sideload/target/aarch64-apple-darwin/release/bitchord-setup"
