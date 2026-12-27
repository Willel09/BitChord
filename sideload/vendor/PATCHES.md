# Vendored crates

## idevice 0.1.68 (`vendor/idevice`)

Upstream: https://github.com/jkcoxson/idevice (crates.io `idevice` 0.1.68),
MIT License, Copyright (c) Jackson Coxson. Used through `[patch.crates-io]`
in `sideload/Cargo.toml` so isideload uses the patched copy as well.

BitChord changes (search for "BitChord patch"):

- `src/sni.rs`: upstream's verifier accepted any server certificate and
  skipped handshake signature checks. The patched verifier accepts the
  server only if its certificate is the pairing record's `DeviceCertificate`
  (byte-identical or same SubjectPublicKeyInfo) and verifies the TLS 1.2/1.3
  handshake signatures with it. `with_client_auth_cert(...).unwrap()` became `?`.
- `src/lib.rs` `Idevice::start_session`: a missing socket returns
  `NoEstablishedConnection` instead of panicking.

To update: copy the new crates.io release over `vendor/idevice`, re-apply
the two changes above, run `cargo test -p bitchord-sideload --features ios`.

MIT License text (applies to vendor/idevice):

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## isideload git rev aa13fec (`vendor/isideload`)

Upstream: https://github.com/nab138/isideload (crate `isideload` 0.6.4), MIT,
see `vendor/isideload/LICENSE`. Used via `[patch."https://github.com/nab138/isideload"]`.

BitChord changes:

- `src/anisette/remote_v3/mod.rs` provisioning loop: on websocket EOF
  upstream did `continue`, busy-looping forever (no await point, so even an
  outer timeout never fires). Now it fails with "Anisette provisioning
  socket closed (EOF)" (mapped to error code `anisette`).

### isideload: Apple's 2026-12-25 sign-in change (-20970)

Apple began answering the GrandSlam init with -20970 ("Your account
information was entered incorrectly.") when the request does not name its
client app, whatever the password. Applied here, from nab138/isideload
476ca113 and d5c6e65d (search "BitChord patch"):

- `src/auth/grandslam.rs`: `X-Apple-Client-App-Name: Xcode` and
  `X-Apple-I-Client-Bundle-Id: com.apple.dt.Xcode` on every GrandSlam request.
- `src/anisette/mod.rs`: `capp: Xcode` in the client-provided data.
- `src/anisette/remote_v3/mod.rs`: state key `ani_state_3`, so a new anisette
  identity is made (Apple also refuses a stale one with -29004).
- `src/anisette/remote_v3/mod.rs`: client info override `Mac OS X;26.2.2;25C56`
  (Apple refuses `27.2.1;26B131` with -29004 since 2026-12-25).
- `bitchord-sideload/src/signer.rs` (not vendored): on -29004 the anisette
  identity is dropped and a fresh one tried, up to 20 times. Apple refuses
  most new identities at init, before the password (nab138/iloader#1648).
