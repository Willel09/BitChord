#!/usr/bin/env bash
# Publish a BitChord update to github.com/Willel09/BitChord so installed copies
# update themselves:
#   - Mac: Sparkle reads releases/latest/download/appcast.xml (EdDSA-signed
#     with the keychain key under account "bitchord-willel09").
#   - iPhone: the app's update check reads the latest GitHub release; a signing
#     app (SideStore, AltStore) or BitChord iPhone Setup installs its IPA.
#
#   scripts/publish-update.sh [--version X.Y.Z] [--notes FILE] [--dry-run]
# Without --version the patch number is bumped. --dry-run builds and signs
# everything into build/update/ but pushes and publishes nothing.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
[[ -f "$HOME/.local/toolchain/env.sh" ]] && source "$HOME/.local/toolchain/env.sh"
GH_REPO="Willel09/BitChord"
SPARKLE_ACCOUNT="bitchord-willel09"
version=""; notes=""; dry=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) version="$2"; shift 2 ;;
    --notes) notes="$2"; shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h|--help) sed -n 2,12p "$0"; exit 0 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
done
fail() { echo "Error: $*" >&2; exit 1; }
for tool in xcodebuild xcodegen gh generate_appcast; do command -v "$tool" >/dev/null || fail "$tool missing (source ~/.local/toolchain/env.sh)"; done
if [[ $dry -eq 0 ]]; then gh auth status >/dev/null 2>&1 || fail "Log in first: gh auth login"; fi
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || fail "Commit your changes first."

# --- version ------------------------------------------------------------------
yml=AppleApp/project.yml
cur_v=$(sed -n 's/^    MARKETING_VERSION: "\(.*\)"/\1/p' "$yml")
cur_b=$(sed -n 's/^    CURRENT_PROJECT_VERSION: "\(.*\)"/\1/p' "$yml")
if [[ -z "$version" ]]; then IFS=. read -r a b c <<<"$cur_v"; version="$a.$b.$((c + 1))"; fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must look like 1.2.5"
build=$((cur_b + 1))
tag="v$version"
echo "== BitChord $cur_v ($cur_b) -> $version ($build)"
sed -i '' "s/^    MARKETING_VERSION: \".*\"/    MARKETING_VERSION: \"$version\"/; s/^    CURRENT_PROJECT_VERSION: \".*\"/    CURRENT_PROJECT_VERSION: \"$build\"/" "$yml"
git -c user.name="${GIT_AUTHOR_NAME:-BitChord release}" -c user.email="${GIT_AUTHOR_EMAIL:-release@localhost}" commit -qam "Release $version"
rev=$(git rev-parse --short=12 HEAD)
(cd AppleApp && xcodegen generate --spec project.yml --quiet)

out="$repo/build/update/$tag"; rm -rf "$out"; mkdir -p "$out/appcast"
dd=/tmp/bitchord-update-dd

# --- Mac app (Release, ad-hoc signed; Sparkle trusts the EdDSA signature) ------
echo "== Building Mac app"
xcodebuild -project AppleApp/BitChord.xcodeproj -scheme BitChord -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$dd" -jobs 4 \
  CODE_SIGNING_ALLOWED=NO BITCHORD_BUILD_REVISION="$rev" build > "$out/mac-build.log" 2>&1 \
  || fail "Mac build failed: $out/mac-build.log"
app="$out/BitChord.app"
ditto "$dd/Build/Products/Release/BitChord.app" "$app"
ents="$out/app.entitlements"; wents="$out/widget.entitlements"
cp AppleApp/BitChord.entitlements "$ents"; cp AppleApp/BitChordWidget.entitlements "$wents"
for k in com.apple.developer.ubiquity-kvstore-identifier com.apple.security.application-groups; do
  /usr/libexec/PlistBuddy -c "Delete :$k" "$ents" 2>/dev/null || true
done
/usr/libexec/PlistBuddy -c "Delete :com.apple.security.application-groups" "$wents" 2>/dev/null || true
# No App Group without a team: the widget reads the folder the app writes
# instead (BitChordAppGroup.fileStoreFolder).
ro=com.apple.security.temporary-exception.files.home-relative-path.read-only
/usr/libexec/PlistBuddy -c "Add :$ro array" -c "Add :$ro:0 string '/Library/Application Support/BitChord/Widget/'" "$wents"
find "$app/Contents/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -exec codesign --force --sign - --timestamp=none {} \;
for helper in "$app"/Contents/Frameworks/Sparkle.framework/Versions/B/{XPCServices/*.xpc,Autoupdate,Updater.app}; do
  [[ -e "$helper" ]] && codesign --force --sign - --timestamp=none "$helper"
done
codesign --force --sign - --timestamp=none "$app/Contents/Frameworks/Sparkle.framework" 2>/dev/null || true
codesign --force --sign - --timestamp=none --entitlements "$wents" "$app/Contents/PlugIns/BitChordWidget.appex"
codesign --force --sign - --timestamp=none --entitlements "$ents" "$app"
codesign --verify --deep "$app"
mac_zip="BitChord-$version-mac-arm64.zip"
(cd "$out" && ditto -c -k --sequesterRsrc --keepParent BitChord.app "appcast/$mac_zip")

# --- appcast -----------------------------------------------------------------
echo "== Signing appcast"
[[ -n "$notes" && -f "$notes" ]] && cp "$notes" "$out/appcast/${mac_zip%.zip}.md"
generate_appcast --account "$SPARKLE_ACCOUNT" \
  --download-url-prefix "https://github.com/$GH_REPO/releases/download/$tag/" \
  --embed-release-notes -o "$out/appcast/appcast.xml" "$out/appcast" > "$out/appcast.log" 2>&1 \
  || fail "generate_appcast failed: $out/appcast.log"

# --- iPhone IPA + Mac setup app ------------------------------------------------
echo "== Building iPhone IPA"
scripts/package-ios-ipa.sh "$version" --output-dir "$out" --overwrite > "$out/ipa.log" 2>&1 || fail "IPA failed: $out/ipa.log"
ipa=$(ls "$out"/*.ipa | head -1)
cp "$ipa" "$out/BitChord-$version-ios.ipa"
shasum -a 256 "$out/BitChord-$version-ios.ipa" | cut -d' ' -f1 > "$out/BitChord-$version-ios.ipa.sha256"
echo "== Building iPhone Setup app"
cli="$repo/sideload/target/aarch64-apple-darwin/release/bitchord-setup"
# Always built (cargo skips it when nothing changed): a leftover binary from an
# earlier release would otherwise ship stale installer code (1.2.29).
(cd sideload && cargo build --release -j 4 --target aarch64-apple-darwin -p bitchord-setup >/dev/null 2>&1) || fail "bitchord-setup build failed"
cp "$out/BitChord-$version-ios.ipa" build/release/ 2>/dev/null || true
scripts/package-setup-app.sh "$cli" > "$out/setup.log" 2>&1 || fail "Setup app failed: $out/setup.log"
cp build/release/BitChord-iPhone-Setup-Mac.zip "$out/"

assets=("$out/appcast/appcast.xml" "$out/appcast/$mac_zip" "$out/BitChord-$version-ios.ipa"
        "$out/BitChord-$version-ios.ipa.sha256" "$out/BitChord-iPhone-Setup-Mac.zip")
if [[ $dry -eq 1 ]]; then
  echo "== Dry run: built into $out (nothing pushed)"; printf '  %s\n' "${assets[@]}"
  git reset -q --hard HEAD~1
  exit 0
fi

# --- publish -------------------------------------------------------------------
echo "== Publishing $tag to github.com/$GH_REPO"
branch=$(git rev-parse --abbrev-ref HEAD)
gh auth setup-git >/dev/null 2>&1 || true
git tag -a "$tag" -m "BitChord $version"
git push origin "$branch" "$tag"
body="BitChord $version"; [[ -n "$notes" && -f "$notes" ]] && body="$(cat "$notes")"
gh release create "$tag" --repo "$GH_REPO" --title "BitChord $version" --notes "$body" --latest "${assets[@]}"
echo "== Done: https://github.com/$GH_REPO/releases/tag/$tag"
