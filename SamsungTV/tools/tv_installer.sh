#!/bin/sh
# Builds BitChord.wgt into ~/Downloads and opens SmartTV Installer, which signs it
# and installs it on a Samsung TV. No Tizen Studio needed.
#
#   sh tv_installer.sh            set up (first time: a few hundred MB) and open
#   sh tv_installer.sh --setup    set up only, don't open the window
#
# SmartTV Installer (GPL-3, github.com/Krishnakant010/smarttv-installer) is
# downloaded at one fixed commit; Node.js at one fixed version, checksum-checked.
set -eu

COMMIT=643da21e315d5d879d044abf996a60ab40feab79   # v1.1.0
NODE=v22.24.0
HERE=$(cd "$(dirname "$0")" && pwd)
APP="$HERE/../app"
DIR="${BITCHORD_TV_DIR:-$HOME/Library/Application Support/BitChord/tv-installer}"
OUT="${BITCHORD_TV_WGT:-$HOME/Downloads/BitChord.wgt}"

case "$(uname -m)" in
  arm64) ARCH=arm64; SUM=3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b ;;
  *)     ARCH=x64;   SUM=c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741 ;;
esac

echo "Packing BitChord.wgt…"
rm -f "$OUT"
(cd "$APP" && /usr/bin/zip -qrX "$OUT" . -x '.*' -x '*/.*')

mkdir -p "$DIR"
NODEDIR="$DIR/node-$NODE-darwin-$ARCH"
if [ ! -x "$NODEDIR/bin/node" ]; then
  echo "Downloading Node.js…"
  curl -fsSL -o "$DIR/node.tar.gz" "https://nodejs.org/dist/$NODE/node-$NODE-darwin-$ARCH.tar.gz"
  echo "$SUM  $DIR/node.tar.gz" | shasum -a 256 -c - >/dev/null
  tar -xzf "$DIR/node.tar.gz" -C "$DIR"
  rm "$DIR/node.tar.gz"
fi
PATH="$NODEDIR/bin:$PATH"

SRC="$DIR/smarttv-installer-$COMMIT"
if [ ! -f "$SRC/.ready" ]; then
  echo "Downloading TV installer (first time takes a few minutes)…"
  rm -rf "$SRC"
  curl -fsSL -o "$DIR/installer.tar.gz" "https://codeload.github.com/Krishnakant010/smarttv-installer/tar.gz/$COMMIT"
  tar -xzf "$DIR/installer.tar.gz" -C "$DIR"
  rm "$DIR/installer.tar.gz"
  # Versions and checksums come from the project's lock file.
  (cd "$SRC" && npm ci --no-audit --no-fund --loglevel=error)
  touch "$SRC/.ready"
fi

[ "${1:-}" = "--setup" ] && { echo "Ready."; exit 0; }
# macOS blocks local network access (EHOSTUNREACH) when an app or agent starts
# the installer, but always allows programs run from Terminal. So move there.
if [ ! -t 0 ]; then
  printf '#!/bin/sh\nexec /bin/sh "%s/tv_installer.sh"\n' "$HERE" > "$DIR/open.command"
  chmod +x "$DIR/open.command"
  echo "Opening TV installer in Terminal…"
  exec open -a Terminal "$DIR/open.command"
fi

echo "Opening TV installer…"
cd "$SRC"
exec "$SRC/node_modules/.bin/electron" .
