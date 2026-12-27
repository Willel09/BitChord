> **Removed in 1.2.31:** the in-app self-signing, the WireGuard/LocalDevVPN tunnel,
> the UniFFI iOS library and self-update. Only the `bitchord-setup` CLI protocol below
> is still current. iPhone signing renewal is done by SideStore or BitChord iPhone Setup.

# BitChord self-signing (kernl-style) — shared contract

Goal: work exactly like "kernl iPhone Setup". A Mac setup app installs BitChord
on the iPhone signed with the user's (free) Apple ID **with App Groups
registered through Apple's developer API** (so widgets + Lock Screen widgets
work), copies a pairing file + signing identity + Apple ID to the app, and from
then on BitChord re-signs and reinstalls ITSELF on the phone through a
WireGuard (or LocalDevVPN) loopback tunnel to 10.7.0.1 — no computer needed.

Reference: kernl's setup binary is built on `isideload` (MIT,
github.com/nab138/isideload, the library behind iloader) + `idevice`
(github.com/jkcoxson/idevice). The iOS loopback trick is `em_proxy`
(github.com/jkcoxson/em_proxy, boringtun) as SideStore does: the app runs a
WireGuard peer on 127.0.0.1:51820 and the user's WireGuard app tunnels
10.7.0.1 back to the device's own lockdownd. LocalDevVPN does the same without
em_proxy.

## Components / owners (disjoint dirs)

1. `sideload/` — Rust workspace (agent **core**)
   - crate `bitchord-sideload` (lib): wraps isideload + idevice. Compiles for
     `aarch64-apple-darwin` and `aarch64-apple-ios`.
   - binary `bitchord-setup` (Mac CLI, JSON-lines protocol below).
   - iOS staticlib + UniFFI bindings → `scripts/build-sideload.sh` produces
     `AppleApp/Frameworks/SideloadFFI.xcframework` + `AppleApp/Generated/Sideload.swift`
     (when run in a worktree: write into that worktree's own copies, NOT the
     symlinked main ones; coordinator runs it in main).
   - em_proxy start/stop exported for iOS.
2. `AppleApp/Sources/SelfRefresh/` + minimal hooks (agent **ios**)
3. `SetupApp/` — macOS SwiftUI app "BitChord iPhone Setup" (agent **setup**)

## Signing rules (core)
- Bundle IDs: `app.bitchord.BitChord.<TEAMID lowercase>`; widget `<that>.widget`.
- App Group: register `group.app.bitchord.BitChord.<teamid lowercase>`
  (addApplicationGroup / assignApplicationGroupToAppId) for BOTH app IDs;
  write it into both entitlements (`com.apple.security.application-groups`)
  and into BOTH Info.plists as `BitChordAppGroup` (the app reads that key —
  `AppleApp/Sources/SharedIntents/BitChordAppGroup.swift`) and `ALTAppGroups`.
- Drop entitlements a free team can't have (iCloud KVS
  `com.apple.developer.ubiquity-kvstore-identifier`).
- Info.plist additions on the app: `BGTaskSchedulerPermittedIdentifiers` +=
  `app.bitchord.self-refresh`; `UIBackgroundModes` keep existing + `fetch`,
  `processing`; `ALTDeviceID` = device UDID; `BitChordSelfSign` = true.
- The signing cert is NOT embedded in the bundle (no `ALTCertificate.p12`);
  it travels in Documents (`SelfSign/identity.p12`).

## Files the Mac setup copies into the app's Documents (house_arrest VendDocuments)
`SelfSign/pairing.plist` (lockdown pairing file, with WiFi debugging enabled
and `EnableWifiConnections`), `SelfSign/rppairing.plist` (Remote Pairing file
when the device uses it, iOS 17.4+/RSD), `SelfSign/identity.p12` +
`SelfSign/identity.json` ({team_id, cert_serial, p12_password}),
`SelfSign/credentials.json` ({apple_id, password}) — the iOS app moves the
credentials into the Keychain on first launch and deletes the file.

## Mac CLI protocol: `bitchord-setup <cmd> [--json]`
Commands: `devices`, `install --ipa PATH [--ipa-sha256 HEX] [--udid U] [--revoke-serial S]`,
`refresh-usb --ipa PATH [--ipa-sha256 HEX] [--udid U] [--revoke-serial S]`, `forget`.
`--ipa-sha256` is required by release builds of the CLI (debug builds, or
env `BITCHORD_ALLOW_UNVERIFIED_IPA=1`, may omit it); a mismatch → `error`
`other` before anything else happens. The IPA must also have
CFBundleIdentifier `app.bitchord.BitChord` and `PlugIns/BitChordWidget.appex`,
else `error` `other` (checked before the iPhone is registered or signed for).
stdin (one JSON per line) for secrets/answers:
`{"apple_id":"…","password":"…","remember":true}`, `{"two_factor":"123456"}`,
`{"revoke":"SERIAL"}`.
stdout JSON lines:
- `{"event":"step","step":"device|signin|install|finish","state":"active|done|error","message":"…"}`
- `{"event":"device","udid":"…","name":"…","ios":"18.2","paired":true,"developer_mode":true}`
- `{"event":"saved_account","apple_id":"…"}` — first line of `devices`, `install`, `refresh-usb`; `""` = none saved.
- `{"event":"choose_device","devices":[{"udid","name","ios","paired","developer_mode","connection"}…]}` —
  several iPhones and no `--udid`; followed by `error` code `choose_device` and exit 1
  (no stdin reply; re-run with `--udid`). Secrets only ever go to that one device.
- `{"event":"need_credentials"}` / `{"event":"need_two_factor","method":"device|sms"}`
  — `need_credentials` is always sent by install/refresh-usb. Reply with
  `{"apple_id","password","remember"}`; an empty password means "use the
  Keychain password", which only works if `apple_id` equals the saved
  account (case-insensitive), else `error` code `need_credentials`.
- `{"event":"too_many_certificates","certificates":[{"serial":"…","name":"…","created":"…"}]}`
- `{"event":"progress","fraction":0.42,"message":"Signing…"}`
- `{"event":"error","code":"wrong_password|locked|2fa_wrong|app_limit|app_id_limit|no_device|choose_device|need_credentials|untrusted|developer_mode_off|anisette|network|other","message":"human text"}`
- `{"event":"done","bundle_id":"…","expires":"ISO8601"}`
Remembered Apple ID → macOS Keychain (service `app.bitchord.iphone-setup`).
Anisette: default `https://ani.iloader.app` (same as kernl/iloader),
overridable with `BITCHORD_ANISETTE_URL`.

## iOS FFI (UniFFI, crate bitchord-sideload, feature "ios")
```
fn start_loopback_proxy(bind: String) -> Result<(), SideloadError>   // loopback WG peer on 127.0.0.1:51820 ("" = default); no-op if running
fn stop_loopback_proxy()
fn cancel_refresh()                           // stop refresh_self at the next stage (not during the install itself)
fn wireguard_keys() -> WireguardKeys          // fixed pair this proxy expects (base64)
fn wireguard_config() -> String               // complete .conf text using those keys
fn device_reachable(pairing_plist_path: String, host: String /* "10.7.0.1" */, timeout_ms: u32) -> bool
fn diagnose_tunnel(pairing_plist_path, host, timeout_ms: u32) -> TunnelDiagnosis   // device_reachable with the stage
fn loopback_proxy_status() -> ProxyStatus                                          // what the WireGuard peer saw
record TunnelDiagnosis { stage: TunnelStage, detail: String /* English */, elapsed_ms: u64 }
enum TunnelStage { Ok, PairingFile, Connect, Lockdown, Session, WrongDevice }
record ProxyStatus { running, listening, datagrams, handshakes, handshake_failures, initiations_sent,
                     tunnel_packets, swapped, dropped, rebinds, seconds_since_handshake: Option<u64>,
                     seconds_since_datagram: Option<u64>, last_error: Option<String>, last_dropped: Option<String> }
fn refresh_self(req: RefreshRequest, listener: Box<dyn RefreshListener>) -> Result<RefreshResult, SideloadError>
record RefreshRequest { app_bundle_path, documents_dir /* app Documents; reads SelfSign/… */, apple_id, password, host, anisette_url: Option<String>,
                        ipa_path: Option<String> = None, ipa_sha256: Option<String> = None /* self-update */ }
record WireguardKeys { private_key /* [Interface] PrivateKey */, peer_public_key /* [Peer] PublicKey */ }
callback RefreshListener { progress(fraction: f64, message: String); two_factor_code() -> Option<String> /* may block for minutes */ }
record RefreshResult { expires_unix: i64 }
enum SideloadError { NotReachable, WrongPassword, TwoFactorRequired, AppLimit, Network, Other{message} }
```
Generated Swift (AppleApp/Generated/Sideload.swift, module SideloadFFI):
`startLoopbackProxy(bind:) throws`, `stopLoopbackProxy()`, `wireguardKeys() -> WireguardKeys`,
`wireguardConfig() -> String`, `deviceReachable(pairingPlistPath:host:timeoutMs:) -> Bool`,
`refreshSelf(req:listener:) throws -> RefreshResult`; protocol `RefreshListener: AnyObject, Sendable`
{ `progress(fraction: Double, message: String)`, `twoFactorCode() -> String?` }.
`cancelRefresh()`. All functions are synchronous and may block: call them
off the main thread. `device_reachable` never panics (any failure → false).
`refresh_self` limits: connect 10 s, sign-in incl. 2FA 6 min, certificate
90 s, each Apple API step 90 s, install 5 min, whole refresh 10 min; then
`Network` ("Timed out while …"). Cancelled → `Other{"Refresh cancelled."}`.
It keeps the team of the running bundle ID (`app.bitchord.BitChord.<team>`):
if the Apple ID can't use that team → `Other` (nothing is switched or
overwritten). A profile without the App Group → `Other`, nothing installed.
refresh_self: log in, ensure cert (reuse identity.p12 when still valid),
ensure app IDs + group, new profiles, re-sign a copy of the running bundle
(from `app_bundle_path` into a temp dir), upload via AFC + installation_proxy
over the pairing file to `host`. The OS kills the app when the install
replaces it ("closes once, open it again").

## WireGuard
iOS app offers "Add BitChord to WireGuard": a `.conf` shared via
UIActivityViewController / `wireguard://` is not supported, so share file
(`wireguard_config()` returns exactly this):
```
[Interface]
PrivateKey = <wireguard_keys().private_key>
Address = 10.7.0.0/32
[Peer]
PublicKey = <wireguard_keys().peer_public_key>
AllowedIPs = 10.7.0.1/32
Endpoint = 127.0.0.1:51820
```
The keys are BitChord's own fixed constants, NOT em_proxy/SideStore's: the
loopback peer is our own boringtun (BSD-3-Clause) implementation because
em_proxy is AGPL-3.0. A SideStore WireGuard profile therefore does not work
with BitChord's proxy (LocalDevVPN needs no keys and works as is).

## Safety for agents
No Apple ID logins, no installs, no pairing changes on the real iPhone during
development. Read-only device listing is fine. The coordinator runs the real
end-to-end with the user.

## Core implementation notes (agent core) — additions/deviations
- Error codes: added `app_id_limit` (free Apple IDs: 10 new App IDs per 7
  days). `developer_mode_off` only appears if installd refuses for that
  reason; with Developer Mode off the install still proceeds: the `device`
  event says `"developer_mode":false` and the CLI reveals the Developer Mode
  switch in Settings (AMFI) so the user can turn it on afterwards.
- `device` event has an extra `"connection":"usb"|"wifi"`; `need_two_factor`
  may carry `"numbers":[{"id":1,"number":"+1 •••• 12"}]` and `"last_error"`.
- Extra stdin answers: `{"sms":<id>}` (text the code to that number),
  `{"send_to_devices":true}`, `{"resend":true}`, `{"cancel":true}`;
  `{"revoke":["A","B"]}` (several), `{"revoke":null}` / `[]` = don't revoke
  (then: `error` code `other`, "Nothing was revoked…"). Without `--json` the
  CLI prints text and also accepts plain-text answers.
- Exit status: 0 after `done` (or `devices` listing), 1 after an `error`
  event, 2 usage error. `forget` prints a `step finish done` line.
- Pairing: the CLI reuses usbmuxd's existing pair record when the Mac is
  already trusted (no second Trust prompt) and only pairs (cable required)
  when it isn't; then sets `EnableWifiDebugging` + `EnableWifiConnections`
  (domain `com.apple.mobile.wireless_lockdown`). `rppairing.plist` is made
  via `com.apple.dt.remotepairingdeviced.lockdown` when available
  (best effort; otherwise classic pairing only).
- `refresh-usb` re-signs/reinstalls and refreshes only identity.p12/json.
- `identity.json` = `{team_id, cert_serial, p12_password, machine_name:"BitChord",
  cert_expires_unix}`. The phone keeps its own anisette state + key copy in
  `SelfSign/state.json` (created by `refresh_self`; keep it, deleting it
  makes Apple see a new "Mac" and may ask for 2FA again).
- Mac CLI state: Keychain service `app.bitchord.iphone-setup`, account =
  the Apple ID email, data JSON {apple_id,password}; at most one item (saving
  another Apple ID replaces it). Keychain save/delete failures are `error`
  events. A wrong saved password deletes the item. Anisette state + certificate
  key: `~/Library/Application Support/BitChord iPhone Setup/state.json` (0600).
- Certificate machine name is `BitChord` on both sides; the phone seeds the
  key from identity.p12 so it reuses the Mac's certificate.
- Linking: SideloadFFI.xcframework (ios-arm64, ios-arm64-simulator,
  macos-arm64) is a static framework; link it with `embed: false` plus SDK
  `Security.framework`, `CoreFoundation.framework`, `libiconv.tbd`. Its
  object exports only UniFFI symbols so it links next to NativeCoreFFI
  (otherwise `rust_eh_personality` is a duplicate symbol). ~3.5 MB code+data.
- Setup needs the iPhone on a cable (or usbmuxd Wi-Fi sync visible in
  Finder); a phone seen only by CoreDevice/devicectl is not listed.
- Cancel on the Mac: stdin `{"cancel":true}` is honoured at any time (the
  current stage aborts with `error` `other` "cancelled"); the GUI may then
  terminate the process. The install to installd itself isn't interrupted.
  Mac stage limits: Apple API steps 90 s, sign-in incl. 2FA 10 min, install
  10 min, overall 45 min.
- `install`/`refresh-usb` pair an unpaired iPhone on USB (Trust prompt, 3 min
  to answer); over Wi-Fi an unpaired iPhone → `untrusted`.
- Terminal (non `--json`) mode reads the password and 2FA code without echo.
- TLS to lockdownd is pinned: the patched idevice (`sideload/vendor`,
  see PATCHES.md) accepts only the pairing record's `DeviceCertificate`
  (same bytes or same public key) and verifies handshake signatures; after
  the session the device's `UniqueDeviceID` must equal the pairing file's.
  Upstream idevice (and kernl/SideStore) accept any certificate.
- Loopback WireGuard peer: binds loopback only, accepts datagrams only from
  127.0.0.1, learns the peer endpoint only after successful decapsulation,
  and only reflects well-formed IPv4 packets 10.7.0.0 → 10.7.0.1.
- Anisette: a provisioning websocket EOF is an `anisette` error (upstream
  isideload looped forever; patched in `sideload/vendor/isideload`).

## Self-update (refresh_self with `ipa_path`)
- With `ipa_path` set, `refresh_self` signs that IPA instead of the running
  bundle. Before any network use it checks: `ipa_sha256` (64 hex, required)
  equals the file's SHA-256; the archive unpacks (zip-slip safe, ≤ 3 GB) to
  exactly one `Payload/*.app`; its CFBundleIdentifier is exactly
  `app.bitchord.BitChord`; `PlugIns/BitChordWidget.appex` exists; and it is
  strictly newer than the running app (CFBundleVersion, ties broken by
  CFBundleShortVersionString). Failures are `Other`; the no-downgrade one's
  message starts with `not newer`.
- It is then signed exactly like a refresh: team of the running bundle ID,
  same bundle IDs / App Group, Info.plist additions (BitChordSelfSign,
  ALTDeviceID, BGTask IDs, BitChordAppGroup, ALTAppGroups), and installed.
- Releases: tag `vX.Y.Z` with `BitChord-X.Y.Z-ios.ipa` and
  `BitChord-X.Y.Z-ios.ipa.sha256`. The app downloads only from
  `https://github.com/Willel09/BitChord/releases/download/<tag>/…` and follows
  redirects only to `objects.githubusercontent.com` /
  `release-assets.githubusercontent.com` (https, no credentials, port 443).

## Tunnel lifecycle and diagnosis (WireGuard mode)
- The WireGuard peer lives in BitChord's process, so it only works while
  BitChord runs (foreground, or a background task). iOS may defunct its UDP
  socket while the app is suspended: the peer rebinds on socket errors, and
  `start_loopback_proxy` is idempotent and self-healing (it probes the
  socket with a `BITCHORD-PROBE` datagram and restarts a dead peer). The app
  calls it at launch, on every foreground and before every tunnel check.
- After BitChord (and so the peer) restarted, the WireGuard app still holds
  the old session and would wait 15 s+ before re-handshaking; the peer now
  answers a data packet for an unknown session by starting the handshake
  itself (rate-limited to 1/s).
- `diagnose_tunnel` stages: PairingFile → Connect (TCP to host:62078;
  timeout vs refused) → Lockdown (plain GetValue) → WrongDevice (UDID) →
  Session (StartSession + pinned TLS). The app combines it with the
  `loopback_proxy_status` counters taken before/after the check into:
  proxy not running / no WireGuard traffic / handshake rejected (keys) /
  wrong tunnel address / lockdownd timeout / connection refused / lockdown
  query failed / pairing/TLS rejected / wrong iPhone. Each failure is
  logged as a `selfsign:` line (unified log subsystem app.bitchord category
  selfsign, DebugLog, and the exportable diagnostic log) and shown in
  Settings › Self-signing › Tunnel.
