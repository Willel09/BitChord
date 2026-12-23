#!/usr/bin/env bash
# Install BitChord straight onto your iPhone, signed with your own Apple ID
# (a free one works). No IPA, no sideload store.
#
#   scripts/install-iphone.sh            build, sign and install (USB or Wi-Fi)
#   scripts/install-iphone.sh --schedule also re-sign automatically every few
#                                        days while the iPhone is reachable
#   scripts/install-iphone.sh --unschedule
#   scripts/install-iphone.sh --refresh  (used by the schedule) quiet; only
#                                        re-signs when the last install is old
#
# Signing goes through Xcode: add your Apple ID once in
# Xcode > Settings > Accounts. This script never sees your password.
# Free Apple IDs: apps expire after 7 days (the schedule re-signs them),
# at most 3 sideloaded apps per phone, no iCloud sync.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
state="$HOME/Library/Application Support/BitChord iPhone"
cache="$HOME/Library/Caches/BitChord-iPhone"
agent_id="app.bitchord.iphone-refresh"
agent="$HOME/Library/LaunchAgents/$agent_id.plist"
refresh_after=$((4 * 86400))   # re-sign when the install is older than 4 days
mkdir -p "$state" "$cache"

mode=install
case "${1:-}" in
  --schedule) mode=schedule ;;
  --unschedule) mode=unschedule ;;
  --refresh) mode=refresh ;;
  ""|--install) ;;
  -h|--help) sed -n 2,16p "$0"; exit 0 ;;
  *) echo "Unknown option: $1" >&2; exit 2 ;;
esac

say()  { [[ $mode == refresh ]] || printf '\033[1m%s\033[0m\n' "$*"; }
info() { [[ $mode == refresh ]] || printf '  %s\n' "$*"; }
log()  { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$state/refresh.log"; }
die()  { printf '\n\033[31m%s\033[0m\n' "$*" >&2; [[ $mode == refresh ]] && log "FAIL: $*"; exit 1; }

if [[ $mode == unschedule ]]; then
  launchctl bootout "gui/$(id -u)/$agent_id" 2>/dev/null || true
  rm -f "$agent"
  echo "Automatic re-signing is off."
  exit 0
fi

if [[ $mode == refresh && -f "$state/last-install" ]]; then
  age=$(( $(date +%s) - $(cat "$state/last-install") ))
  (( age < refresh_after )) && exit 0
fi

command -v xcodebuild >/dev/null || die "Xcode is required (install it from the App Store)."

# --- 1. Apple ID team ---------------------------------------------------------
say "1. Your Apple ID"
team="${BITCHORD_TEAM:-}"
if [[ -z "$team" ]]; then
  team="$(
    for key in IDEProvisioningTeamByIdentifier IDEProvisioningTeams; do
      defaults export com.apple.dt.Xcode - 2>/dev/null \
        | plutil -extract "$key" json -o - - 2>/dev/null || true
    done | /usr/bin/python3 -I -c '
import json, sys
teams = []
for line in sys.stdin.read().replace("}{", "}\n{").splitlines():
    try: data = json.loads(line)
    except ValueError: continue
    for entries in data.values():
        for t in entries if isinstance(entries, list) else []:
            if t.get("teamID"): teams.append(t)
# Prefer a paid team when there is one, else the personal (free) team.
teams.sort(key=lambda t: bool(t.get("isFreeProvisioningTeam")) or t.get("teamType") == "Personal Team")
print(teams[0]["teamID"] if teams else "")
'
  )"
fi
if [[ -z "$team" ]]; then
  # Newer Xcode keeps the team list out of its preferences; the team ID is
  # also the OU of the "Apple Development" certificate Xcode creates.
  team="$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | /usr/bin/python3 -I -c '
import re, subprocess, sys
pems = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", sys.stdin.read(), re.S)
for pem in reversed(pems):
    out = subprocess.run(["openssl", "x509", "-noout", "-subject", "-nameopt", "multiline"],
                         input=pem, capture_output=True, text=True).stdout
    m = re.search(r"organizationalUnitName\s*=\s*([A-Z0-9]{10})", out)
    if m: print(m.group(1)); break
' || true)"
fi
if [[ -z "$team" ]]; then
  [[ $mode == refresh ]] && die "No Apple ID in Xcode."
  open -a Xcode 2>/dev/null || true
  die "Add your Apple ID in Xcode first:
  Xcode > Settings (⌘,) > Accounts > + > Apple ID, and sign in.
  A free Apple ID works.
  Already signed in? Select your account there, click Manage Certificates…,
  then + > Apple Development, close the window and run this again."
fi
info "Team $team"
lower_team="$(tr '[:upper:]' '[:lower:]' <<<"$team")"
bundle_id="app.bitchord.BitChord.$lower_team"
app_group="group.app.bitchord.BitChord.$lower_team"

# --- 2. iPhone ----------------------------------------------------------------
say "2. Your iPhone"
devices_json="$cache/devices.json"
xcrun devicectl list devices --json-output "$devices_json" >/dev/null 2>&1 || true
pick="$(/usr/bin/python3 -I - "$devices_json" "${BITCHORD_DEVICE:-}" <<'PY'
import json, sys
try: devs = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception: devs = []
want = sys.argv[2]
out = []
for d in devs:
    hw, cp, dp = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality") != "physical": continue
    udid = hw.get("udid", "")
    if want and want not in (udid, dp.get("name")): continue
    out.append((cp.get("tunnelState") == "connected" or cp.get("transportType") is not None,
                udid, dp.get("name", "iPhone"), cp.get("pairingState", ""),
                dp.get("developerModeStatus", ""), cp.get("transportType") or "-"))
out.sort(reverse=True)
if out: print("\t".join(str(x) for x in out[0][1:]))
PY
)"
if [[ -z "$pick" ]]; then
  [[ $mode == refresh ]] && { log "iPhone not reachable; will try later"; exit 0; }
  die "No iPhone found. Plug it in with a cable, unlock it, and tap Trust
  (\"Trust This Computer?\"), then run this again."
fi
IFS=$'\t' read -r udid name pairing devmode transport <<<"$pick"
info "$name ($transport)"
if [[ "$pairing" != paired ]]; then
  [[ $mode == refresh ]] && die "iPhone is not paired."
  die "Unlock the iPhone and tap Trust, enter your passcode, then run this again."
fi
if [[ "$devmode" == disabled ]]; then
  [[ $mode == refresh ]] && die "Developer Mode is off on the iPhone."
  die "Turn on Developer Mode on the iPhone:
  Settings > Privacy & Security > Developer Mode > On. The iPhone restarts;
  confirm with your passcode, then run this again.
  (If the switch is missing, run this script once more; it appears after
  the first install attempt.)"
fi

# --- 3. Build and sign -------------------------------------------------------
say "3. Building and signing BitChord (first time ~10 min, later much faster)"
project="$repo/AppleApp/BitChord.xcodeproj"
if [[ ! -d "$project" ]]; then
  if ! command -v xcodegen >/dev/null && [[ -f "$HOME/.local/toolchain/env.sh" ]]; then
    source "$HOME/.local/toolchain/env.sh"
  fi
  (cd "$repo/AppleApp" && xcodegen generate --spec project.yml --quiet) || die "Could not generate the Xcode project."
fi
[[ -d "$repo/AppleApp/Frameworks/BitChordShared.xcframework" && -d "$repo/AppleApp/Frameworks/NativeCoreFFI.xcframework" ]] \
  || die "The app's frameworks are missing; run scripts/build-native-core.sh and scripts/build-shared-framework.sh first."

# A personal team can't sign iCloud: sign the app with a copy of its
# entitlements minus the iCloud key-value store (lyrics-source sync).
entitlements="$cache/BitChord-personal.entitlements"
cp "$repo/AppleApp/BitChord.entitlements" "$entitlements"
/usr/libexec/PlistBuddy -c 'Delete :com.apple.developer.ubiquity-kvstore-identifier' "$entitlements" 2>/dev/null || true
# Free teams can't register App Groups either (the widget shares data with the
# app through one), so both are signed without it: the app works as normal, the
# widgets have no data to show.
/usr/libexec/PlistBuddy -c 'Delete :com.apple.security.application-groups' "$entitlements" 2>/dev/null || true
widget_entitlements="$cache/BitChordWidget-personal.entitlements"
cp "$repo/AppleApp/BitChordWidget.entitlements" "$widget_entitlements"
/usr/libexec/PlistBuddy -c 'Delete :com.apple.security.application-groups' "$widget_entitlements" 2>/dev/null || true

build_log="$state/build.log"
if ! xcodebuild \
  -project "$project" -scheme BitChord -configuration Release \
  -destination "id=$udid" -derivedDataPath "$cache/DerivedData" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  build \
  DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic \
  BITCHORD_BUNDLE_ID="$bundle_id" BITCHORD_APP_GROUP="$app_group" \
  CODE_SIGN_ENTITLEMENTS='$(BITCHORD_ENTITLEMENTS_$(TARGET_NAME))' \
  BITCHORD_ENTITLEMENTS_BitChord="$entitlements" \
  BITCHORD_ENTITLEMENTS_BitChordWidget="$widget_entitlements" \
  BITCHORD_BUILD_REVISION="$(git -C "$repo" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)" \
  > "$build_log" 2>&1; then
  hint="$(grep -E "error:" "$build_log" | sort -u | head -5)"
  case "$hint" in
    *"maximum number of apps"*|*"maximum App ID"*|*"limit"*)
      die "Apple's free-account limit was hit (3 apps per iPhone, 10 app IDs per week).
  Delete a sideloaded app you don't need, or wait a few days.
$hint" ;;
    *"No Account"*|*"sign in"*|*"session has expired"*|*"Unable to log in"*)
      die "Xcode's Apple ID sign-in has expired. Open Xcode > Settings > Accounts and sign in again.
$hint" ;;
    *) die "The build failed. Details: $build_log
$hint" ;;
  esac
fi
app="$cache/DerivedData/Build/Products/Release-iphoneos/BitChord.app"
[[ -d "$app" ]] || die "Build finished but BitChord.app is missing ($app)."

# --- 4. Install ---------------------------------------------------------------
say "4. Installing on $name"
if ! xcrun devicectl device install app --device "$udid" "$app" > "$state/install.log" 2>&1; then
  die "Install failed. Keep the iPhone unlocked and connected. Details: $state/install.log
$(grep -iE "error|fail" "$state/install.log" | head -4)"
fi
date +%s > "$state/last-install"
[[ $mode == refresh ]] && { log "re-signed and installed on $name"; exit 0; }

if xcrun devicectl device process launch --device "$udid" "$bundle_id" >/dev/null 2>&1; then
  say "Done! BitChord is open on your iPhone."
else
  say "Installed! One last step on the iPhone (first time only):"
  info "Settings > General > VPN & Device Management > your Apple ID > Trust."
  info "Then open BitChord from the Home Screen."
fi

# --- Optional schedule -------------------------------------------------------
if [[ $mode == schedule ]]; then
  mkdir -p "$(dirname "$agent")"
  cat > "$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$agent_id</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$repo/scripts/install-iphone.sh</string><string>--refresh</string></array>
  <key>StartInterval</key><integer>10800</integer>
  <key>RunAtLoad</key><false/>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$state/refresh.log</string>
  <key>StandardErrorPath</key><string>$state/refresh.log</string>
</dict></plist>
PLIST
  launchctl bootout "gui/$(id -u)/$agent_id" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$agent"
  say "Automatic re-signing is on."
  info "Every 3 hours this Mac checks; when the install is 4+ days old and the"
  info "iPhone is reachable (cable, or same Wi-Fi with 'Show this iPhone when on"
  info "Wi-Fi' on in Finder), it re-signs BitChord. Log: $state/refresh.log"
  info "Turn off: scripts/install-iphone.sh --unschedule"
else
  info ""
  info "Free Apple ID: the app stops opening after 7 days. Run this again, or"
  info "run it once with --schedule to let this Mac re-sign it automatically."
fi
