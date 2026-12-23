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
- Embed the signing cert as `ALTCertificate.p12` in the app bundle (as
  AltStore/kernl) only if needed by the refresh; preferred: Documents.

## Files the Mac setup copies into the app's Documents (house_arrest VendDocuments)
`SelfSign/pairing.plist` (lockdown pairing file, with WiFi debugging enabled
and `EnableWifiConnections`), `SelfSign/rppairing.plist` (Remote Pairing file
when the device uses it, iOS 17.4+/RSD), `SelfSign/identity.p12` +
`SelfSign/identity.json` ({team_id, cert_serial, p12_password}),
`SelfSign/credentials.json` ({apple_id, password}) — the iOS app moves the
credentials into the Keychain on first launch and deletes the file.

## Mac CLI protocol: `bitchord-setup <cmd> [--json]`
Commands: `devices`, `install --ipa PATH [--udid U] [--revoke-serial S]`,
`refresh-usb --ipa PATH`, `forget`.
stdin (one JSON per line) for secrets/answers:
`{"apple_id":"…","password":"…","remember":true}`, `{"two_factor":"123456"}`,
`{"revoke":"SERIAL"}`.
stdout JSON lines:
- `{"event":"step","step":"device|signin|install|finish","state":"active|done|error","message":"…"}`
- `{"event":"device","udid":"…","name":"…","ios":"18.2","paired":true,"developer_mode":true}`
- `{"event":"need_credentials"}` / `{"event":"need_two_factor","method":"device|sms"}`
- `{"event":"too_many_certificates","certificates":[{"serial":"…","name":"…","created":"…"}]}`
- `{"event":"progress","fraction":0.42,"message":"Signing…"}`
- `{"event":"error","code":"wrong_password|locked|2fa_wrong|app_limit|no_device|untrusted|developer_mode_off|anisette|network|other","message":"human text"}`
- `{"event":"done","bundle_id":"…","expires":"ISO8601"}`
Remembered Apple ID → macOS Keychain (service `app.bitchord.iphone-setup`).
Anisette: default `https://ani.iloader.app` (same as kernl/iloader),
overridable with `BITCHORD_ANISETTE_URL`.

## iOS FFI (UniFFI, crate bitchord-sideload, feature "ios")
```
fn start_loopback_proxy(bind: String) -> Result<(), SideloadError>   // em_proxy on 127.0.0.1:51820
fn stop_loopback_proxy()
fn device_reachable(pairing_plist_path: String, host: String /* "10.7.0.1" */, timeout_ms: u32) -> bool
fn refresh_self(req: RefreshRequest, listener: Box<dyn RefreshListener>) -> Result<RefreshResult, SideloadError>
record RefreshRequest { app_bundle_path, documents_dir, apple_id, password, host, anisette_url }
callback RefreshListener { progress(fraction, message); two_factor_code() -> Option<String> }
record RefreshResult { expires_unix: i64 }
enum SideloadError { NotReachable, WrongPassword, TwoFactorRequired, AppLimit, Network, Other{message} }
```
refresh_self: log in, ensure cert (reuse identity.p12 when still valid),
ensure app IDs + group, new profiles, re-sign a copy of the running bundle
(from `app_bundle_path` into a temp dir), upload via AFC + installation_proxy
over the pairing file to `host`. The OS kills the app when the install
replaces it ("closes once, open it again").

## WireGuard
iOS app offers "Add BitChord to WireGuard": a `.conf` shared via
UIActivityViewController / `wireguard://` is not supported, so share file:
```
[Interface]
PrivateKey = <generated>
Address = 10.7.0.0/32
[Peer]
PublicKey = <matching em_proxy key>
AllowedIPs = 10.7.0.1/32
Endpoint = 127.0.0.1:51820
```
(Match exactly what SideStore/em_proxy expects; core exposes the keys.)

## Safety for agents
No Apple ID logins, no installs, no pairing changes on the real iPhone during
development. Read-only device listing is fine. The coordinator runs the real
end-to-end with the user.
