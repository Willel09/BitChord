//! `bitchord-setup` — BitChord iPhone Setup CLI. Protocol: docs/self-sign/CONTRACT.md.
//!
//!   bitchord-setup devices [--json]
//!   bitchord-setup install --ipa PATH [--ipa-sha256 HEX] [--udid U] [--revoke-serial S] [--json]
//!   bitchord-setup refresh-usb --ipa PATH [--ipa-sha256 HEX] [--udid U] [--revoke-serial S] [--json]
//!   bitchord-setup forget [--json]

mod io;
mod keychain;

use std::{
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use bitchord_sideload::{
    device, errors::{self, BcError}, identity, ids,
    isideload::{
        auth::apple_account::{TwoFactorCallbackParams, TwoFactorCallbackResponse},
        dev::certificates::DevelopmentCertificate,
        sideload::builder::MaxCertsBehavior,
    },
    guard::Guard,
    protocol::{CertificateInfo, DeviceInfo, ErrorCode, Event, Input, PhoneNumber, Step, StepState, TwoFactorMethod},
    signer::{self, SignPolicy, TargetDevice},
    storage::JsonFileStorage,
};
use idevice::{
    IdeviceError, IdeviceService,
    amfi::AmfiClient,
    lockdown::LockdownClient,
    provider::{IdeviceProvider, UsbmuxdProvider},
    remote_pairing::{RemotePairingLockdownService, RpPairingFile},
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection, UsbmuxdDevice},
};
use io::{Answers, Expect, emit};
use keychain::Credentials;
use rootcause::prelude::*;

const HOST_NAME: &str = "BitChord Setup";

struct Args {
    cmd: String,
    ipa: Option<PathBuf>,
    ipa_sha256: Option<String>,
    udid: Option<String>,
    revoke_serial: Option<String>,
    json: bool,
}

fn usage() -> ! {
    eprintln!(
        "usage: bitchord-setup <devices|install|refresh-usb|forget> [--ipa PATH] [--ipa-sha256 HEX] [--udid UDID] [--revoke-serial SERIAL] [--json]"
    );
    std::process::exit(2)
}

fn parse_args() -> Args {
    let mut it = std::env::args().skip(1);
    let mut a = Args { cmd: String::new(), ipa: None, ipa_sha256: None, udid: None, revoke_serial: None, json: false };
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--json" => a.json = true,
            "--ipa" => a.ipa = Some(it.next().unwrap_or_else(|| usage()).into()),
            "--ipa-sha256" => a.ipa_sha256 = Some(it.next().unwrap_or_else(|| usage())),
            "--udid" => a.udid = Some(it.next().unwrap_or_else(|| usage())),
            "--revoke-serial" => a.revoke_serial = Some(it.next().unwrap_or_else(|| usage())),
            "-h" | "--help" => usage(),
            c if a.cmd.is_empty() && !c.starts_with('-') => a.cmd = c.to_string(),
            _ => usage(),
        }
    }
    if a.cmd.is_empty() {
        usage()
    }
    a
}

fn step(step: Step, state: StepState, message: impl Into<String>) {
    emit(&Event::Step { step, state, message: message.into() });
}

fn progress(fraction: f64, message: impl Into<String>) {
    emit(&Event::Progress { fraction: (fraction.clamp(0.0, 1.0) * 1000.0).round() / 1000.0, message: message.into() });
}

fn fail(at: Step, code: ErrorCode, message: String) -> i32 {
    step(at, StepState::Error, message.clone());
    emit(&Event::Error { code, message });
    1
}

fn state_dir() -> PathBuf {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| ".".into());
    home.join("Library/Application Support/BitChord iPhone Setup")
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() {
    let args = parse_args();
    io::set_json(args.json);
    let filter = std::env::var("RUST_LOG").unwrap_or_else(|_| "warn".into());
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::new(filter))
        .with_writer(std::io::stderr)
        .try_init();
    signer::init();

    let code = match args.cmd.as_str() {
        "devices" => cmd_devices().await,
        "install" => cmd_install(&args, true).await,
        "refresh-usb" => cmd_install(&args, false).await,
        "forget" => match keychain::forget() {
            Ok(()) => {
                step(Step::Finish, StepState::Done, "Forgot the saved Apple ID");
                0
            }
            Err(e) => fail(Step::Finish, ErrorCode::Other, format!("Could not remove the saved Apple ID from the Keychain: {e}")),
        },
        _ => usage(),
    };
    std::process::exit(code);
}

// ---------------------------------------------------------------- devices

struct Found {
    dev: UsbmuxdDevice,
    provider: UsbmuxdProvider,
}

fn mux_addr() -> UsbmuxdAddr {
    UsbmuxdAddr::from_env_var().unwrap_or_default()
}

async fn list_devices() -> Result<Vec<Found>, Report> {
    let mut mux = UsbmuxdConnection::default()
        .await
        .map_err(|e| report!(BcError::Message(format!("Can't talk to the Mac's iPhone service (usbmuxd): {e}"))))?;
    let mut devs = mux.get_devices().await.map_err(|e| report!("usbmuxd: {e}"))?;
    // One entry per UDID, cable first.
    devs.sort_by_key(|d| !matches!(d.connection_type, Connection::Usb));
    let mut seen = std::collections::HashSet::new();
    Ok(devs
        .into_iter()
        .filter(|d| seen.insert(d.udid.clone()))
        .map(|d| Found { provider: d.to_provider(mux_addr(), "bitchord-setup"), dev: d })
        .collect())
}

fn conn_name(d: &UsbmuxdDevice) -> &'static str {
    match d.connection_type {
        Connection::Usb => "usb",
        Connection::Network(_) => "wifi",
        Connection::Unknown(_) => "unknown",
    }
}

/// Read-only: lockdown values, plus a session only when a pair record exists.
async fn describe(f: &Found) -> DeviceInfo {
    let (paired, facts) = match device::facts(&f.provider).await {
        Ok(facts) => (true, facts),
        Err(_) => (false, device::public_facts(&f.provider).await.unwrap_or_default()),
    };
    DeviceInfo {
        udid: f.dev.udid.clone(),
        name: facts.name,
        ios: facts.ios,
        paired,
        developer_mode: facts.developer_mode.unwrap_or(false),
        connection: conn_name(&f.dev).into(),
    }
}

fn device_event(d: DeviceInfo) -> Event {
    Event::Device {
        udid: d.udid,
        name: d.name,
        ios: d.ios,
        paired: d.paired,
        developer_mode: d.developer_mode,
        connection: d.connection,
    }
}

fn emit_saved_account() {
    emit(&Event::SavedAccount { apple_id: keychain::saved_account().unwrap_or_default() });
}

async fn cmd_devices() -> i32 {
    emit_saved_account();
    step(Step::Device, StepState::Active, "Looking for iPhones");
    match list_devices().await {
        Ok(list) => {
            for f in &list {
                emit(&device_event(describe(f).await));
            }
            if list.is_empty() {
                return fail(Step::Device, ErrorCode::NoDevice, errors::MSG_NO_DEVICE.into());
            }
            step(Step::Device, StepState::Done, format!("{} iPhone(s) found", list.len()));
            0
        }
        Err(e) => {
            let (_, m) = errors::classify(&e);
            fail(Step::Device, ErrorCode::NoDevice, m)
        }
    }
}

// ---------------------------------------------------------------- install

async fn cmd_install(args: &Args, full_setup: bool) -> i32 {
    let Some(ipa) = args.ipa.clone() else { usage() };
    emit_saved_account();
    if !ipa.is_file() {
        return fail(Step::Device, ErrorCode::Other, format!("{} doesn't exist", ipa.display()));
    }
    if let Err(m) = check_ipa_hash(&ipa, args.ipa_sha256.as_deref()) {
        return fail(Step::Device, ErrorCode::Other, m);
    }
    let answers = Answers::spawn();
    let current = Arc::new(std::sync::Mutex::new(Step::Device));
    match install(args, ipa, full_setup, &answers, current.clone()).await {
        Ok(()) => 0,
        Err(e) => {
            let (code, mut message) = errors::classify(&e);
            tracing::debug!("{e:?}");
            // A sign-in refusal gets Apple's own words and code attached: the
            // short sentence above covers several different refusals, and the
            // difference is what decides the fix. Nothing secret is in an error.
            if matches!(
                code,
                ErrorCode::WrongPassword | ErrorCode::Locked | ErrorCode::Other | ErrorCode::Network | ErrorCode::Anisette
            ) {
                let facts = errors::facts(&e);
                let mut detail: String = facts.text.chars().take(400).collect();
                if let Some(c) = facts.auth_code {
                    detail = format!("Apple code {c}. {detail}");
                }
                message = format!("{message}\n\nDetails: {detail}");
            }
            let at = *current.lock().unwrap();
            fail(at, code, message)
        }
    }
}

/// `--ipa-sha256` must match. Without it only debug builds or
/// BITCHORD_ALLOW_UNVERIFIED_IPA=1 proceed.
fn check_ipa_hash(ipa: &std::path::Path, expected: Option<&str>) -> Result<(), String> {
    let Some(expected) = expected else {
        if cfg!(debug_assertions) || std::env::var("BITCHORD_ALLOW_UNVERIFIED_IPA").as_deref() == Ok("1") {
            tracing::warn!("IPA not verified (no --ipa-sha256)");
            return Ok(());
        }
        return Err("The BitChord app file couldn't be verified (missing --ipa-sha256). Update BitChord iPhone Setup.".into());
    };
    let actual = sha256_file(ipa).map_err(|e| format!("Could not read {}: {e}", ipa.display()))?;
    if actual.eq_ignore_ascii_case(expected.trim()) {
        Ok(())
    } else {
        Err("The BitChord app file is damaged or isn't the expected version (SHA-256 mismatch). Download it again.".into())
    }
}

fn sha256_file(path: &std::path::Path) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    use std::io::Read;
    let mut f = std::fs::File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 16];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(hex::encode(h.finalize()))
}

/// Exactly one target: `--udid`, or the only connected iPhone. Several and
/// no `--udid` → `choose_device` event + error (the GUI re-runs with --udid).
async fn pick_device(list: Vec<Found>, udid: Option<&str>) -> Result<Found, Report> {
    if let Some(u) = udid {
        return list
            .into_iter()
            .find(|f| f.dev.udid.eq_ignore_ascii_case(u))
            .ok_or_else(|| report!(BcError::NoDevice).into_dynamic());
    }
    match list.len() {
        0 => bail!(BcError::NoDevice),
        1 => Ok(list.into_iter().next().expect("one")),
        _ => {
            let mut devices = Vec::new();
            for f in &list {
                devices.push(describe(f).await);
            }
            emit(&Event::ChooseDevice { devices });
            bail!(BcError::ChooseDevice)
        }
    }
}

/// Mac-side stage limits (login includes typing the 2FA code).
const T_PAIR_FACTS: Duration = Duration::from_secs(30);
const T_LOGIN: Duration = Duration::from_secs(10 * 60);
const T_CERT: Duration = Duration::from_secs(3 * 60);
const T_INSTALL: Duration = Duration::from_secs(10 * 60);
const T_FINISH: Duration = Duration::from_secs(4 * 60);
const T_OVERALL: Duration = Duration::from_secs(45 * 60);

async fn install(
    args: &Args,
    ipa: PathBuf,
    full_setup: bool,
    answers: &Answers,
    current: Arc<std::sync::Mutex<Step>>,
) -> Result<(), Report> {
    let set = |s: Step| *current.lock().unwrap() = s;

    // 1. Device ----------------------------------------------------------
    set(Step::Device);
    step(Step::Device, StepState::Active, "Looking for your iPhone");
    let guard = Guard::new(answers.cancel.clone(), T_OVERALL);
    let list = list_devices().await?;
    let found = pick_device(list, args.udid.as_deref()).await?;
    // Pairing waits for the Trust prompt itself (3 min), so only cancel bounds it.
    guard.stage("pairing with the iPhone", Duration::from_secs(5 * 60), ensure_paired(&found, true)).await?;
    let facts = guard.stage("reading the iPhone's details", T_PAIR_FACTS, device::facts(&found.provider)).await?;
    emit(&Event::Device {
        udid: found.dev.udid.clone(),
        name: facts.name.clone(),
        ios: facts.ios.clone(),
        paired: true,
        developer_mode: facts.developer_mode.unwrap_or(false),
        connection: conn_name(&found.dev).into(),
    });
    if facts.developer_mode == Some(false) {
        // Makes Settings > Privacy & Security > Developer Mode appear; the
        // user turns it on after the install (the app won't open before).
        if let Ok(mut amfi) = AmfiClient::connect(&found.provider).await {
            let _ = amfi.reveal_developer_mode_option_in_ui().await;
        }
    }
    step(Step::Device, StepState::Done, format!("{} is ready", facts.name));

    // 2. Sign in ---------------------------------------------------------
    set(Step::Signin);
    step(Step::Signin, StepState::Active, "Signing in with your Apple ID");
    emit(&Event::NeedCredentials);
    let (creds, remember, saved) = match answers.next(Expect::Credentials).await {
        Some(Input::Credentials { apple_id, password, remember }) => {
            let apple_id = apple_id.trim().to_string();
            if password.is_empty() {
                // Only the password saved for this very Apple ID.
                match keychain::load(&apple_id) {
                    Some(c) => (Credentials { apple_id, password: c.password }, false, true),
                    None => bail!(BcError::NeedCredentials),
                }
            } else {
                (Credentials { apple_id, password }, remember, false)
            }
        }
        _ => bail!(BcError::Cancelled),
    };
    let storage = signer::shared(JsonFileStorage::open(state_dir().join("state.json"))?);
    let anisette = signer::anisette_url(None);
    let a2 = answers.clone();
    let two_factor = move |p: TwoFactorCallbackParams| {
        let a = a2.clone();
        async move { two_factor_prompt(&a, p).await }
    };
    let login = guard.stage(
        "signing in to Apple",
        T_LOGIN,
        signer::login(&creds.apple_id, &creds.password, &anisette, storage.clone(), two_factor),
    );
    let mut dev = match login.await {
        Ok(d) => d,
        Err(e) => {
            if saved && errors::classify(&e).0 == ErrorCode::WrongPassword {
                // The saved password is stale; failing to delete it isn't fatal here.
                if let Err(k) = keychain::forget() {
                    tracing::warn!("could not forget the saved password: {k}");
                }
            }
            return Err(e);
        }
    };
    if remember {
        keychain::save(&creds).map_err(|e| {
            report!(BcError::Message(format!("Signed in, but saving the Apple ID in the Keychain failed: {e}")))
        })?;
    }
    let team = guard.stage("loading your developer team", signer::T_API, signer::team(&mut dev, None)).await?;
    step(Step::Signin, StepState::Done, "Signed in");

    // 3. Install ---------------------------------------------------------
    set(Step::Install);
    step(Step::Install, StepState::Active, "Getting a signing certificate");
    let declined = Arc::new(AtomicBool::new(false));
    let preset = Arc::new(std::sync::Mutex::new(args.revoke_serial.clone()));
    let (a3, d3, p3) = (answers.clone(), declined.clone(), preset.clone());
    let prompt = move |certs: Vec<DevelopmentCertificate>| {
        let (a, d, p) = (a3.clone(), d3.clone(), p3.clone());
        async move { revoke_prompt(&a, &d, &p, certs).await }
    };
    let behavior = MaxCertsBehavior::Prompt(prompt);
    let cert_fut = signer::certificate(&mut dev, &team, &creds.apple_id, &storage, &behavior);
    // Includes waiting for the user's revoke choice.
    let cert = match guard.stage("getting a signing certificate", T_CERT + T_LOGIN, cert_fut).await {
        Ok(c) => c,
        Err(e) if declined.load(Ordering::SeqCst) => return Err(e.context(BcError::NothingRevoked).into_dynamic()),
        Err(e) => return Err(e),
    };

    let target = TargetDevice { udid: found.dev.udid.clone(), name: facts.name.clone() };
    // Refuses anything but BitChord + widget, and profiles without the App Group.
    let signed = signer::prepare_and_sign(
        &mut dev,
        &team,
        &cert,
        ipa,
        &target,
        &SignPolicy::ipa(),
        &guard,
        |f, m| progress(f, m),
    )
    .await?;
    progress(0.5, "Sending BitChord to the iPhone");
    guard
        .stage_uncancellable(
            "installing BitChord",
            T_INSTALL,
            bitchord_sideload::isideload::sideload::install::install_app(&found.provider, &signed.bundle_dir, |pct| {
                progress(0.5 + pct as f64 / 200.0, "Installing");
            }),
        )
        .await?;
    // isideload extracted the IPA to <tmp>/<name>_extracted/Payload/<App>.app.
    if let Some(extracted) = signed
        .bundle_dir
        .parent()
        .filter(|p| p.file_name().is_some_and(|n| n == "Payload"))
        .and_then(|p| p.parent())
        .filter(|p| p.to_string_lossy().ends_with("_extracted"))
    {
        let _ = std::fs::remove_dir_all(extracted);
    }
    step(Step::Install, StepState::Done, "BitChord is on your iPhone");

    // 4. Finish ----------------------------------------------------------
    set(Step::Finish);
    step(Step::Finish, StepState::Active, "Copying what BitChord needs to refresh itself");
    guard.check()?;
    let mut files: Vec<(String, Vec<u8>)> = Vec::new();
    let (p12, ident) = identity::export(&cert, &team.team_id).await?;
    files.push((format!("{}/identity.p12", ids::SELF_SIGN_DIR), p12));
    files.push((format!("{}/identity.json", ids::SELF_SIGN_DIR), serde_json::to_vec_pretty(&ident)?));
    if full_setup {
        step(Step::Finish, StepState::Active, "Allowing BitChord to reach the iPhone over the network");
        guard.stage("allowing Wi-Fi access", T_PAIR_FACTS, device::enable_wifi(&found.provider)).await?;
        let pairing = found.provider.get_pairing_file().await.map_err(|e| report!("{e}"))?;
        files.push((format!("{}/pairing.plist", ids::SELF_SIGN_DIR), device::pairing_bytes(pairing, &found.dev.udid)?));
        if let Some(rp) = remote_pairing(&found).await {
            files.push((format!("{}/rppairing.plist", ids::SELF_SIGN_DIR), rp));
        }
        files.push((
            format!("{}/credentials.json", ids::SELF_SIGN_DIR),
            serde_json::to_vec(&serde_json::json!({"apple_id": creds.apple_id, "password": creds.password}))?,
        ));
    }
    // Only to the one device chosen above (never "the first one found").
    guard
        .stage("copying files to BitChord", T_FINISH, device::write_documents(&found.provider, &signed.bundle_id, &files))
        .await?;
    step(
        Step::Finish,
        StepState::Done,
        if full_setup {
            "Done! On your iPhone: turn on Developer Mode if asked, open BitChord and add it to WireGuard (or switch on LocalDevVPN). It keeps itself signed from then on."
        } else {
            "BitChord was re-signed from this Mac."
        },
    );
    emit(&Event::Done { bundle_id: signed.bundle_id, expires: signer::iso8601(signed.expires_unix) });
    Ok(())
}

/// Uses usbmuxd's pair record when it works; otherwise pairs over the cable
/// (Trust prompt) and saves the record to usbmuxd.
async fn ensure_paired(f: &Found, allow_pairing: bool) -> Result<(), Report> {
    if device::facts(&f.provider).await.is_ok() {
        return Ok(());
    }
    if !allow_pairing || !matches!(f.dev.connection_type, Connection::Usb) {
        bail!(BcError::Untrusted);
    }
    step(
        Step::Device,
        StepState::Active,
        "Pairing with your iPhone: if it asks \"Trust This Computer?\", tap Trust and enter your passcode",
    );
    let mut mux = UsbmuxdConnection::default().await.map_err(|e| report!("usbmuxd: {e}"))?;
    let buid = mux.get_buid().await.map_err(|e| report!("usbmuxd: {e}"))?;
    let host_id = uuid_upper();
    let deadline = Instant::now() + Duration::from_secs(180);
    loop {
        if Instant::now() > deadline {
            bail!(BcError::Message("The iPhone didn't answer the Trust prompt. Unlock it, tap Trust, then try again.".into()));
        }
        let mut l = LockdownClient::connect(&f.provider).await.map_err(|e| report!("{e}"))?;
        match l.pair_once(host_id.clone(), buid.clone(), Some(HOST_NAME)).await {
            Ok(pf) => {
                let bytes = device::pairing_bytes(pf, &f.dev.udid)?;
                mux.save_pair_record(&f.dev.udid, bytes)
                    .await
                    .map_err(|e| report!("Could not save the pairing: {e}"))?;
                break;
            }
            Err(IdeviceError::PairingDialogResponsePending) => {}
            Err(IdeviceError::PasswordProtected) => {
                step(Step::Device, StepState::Active, "Unlock your iPhone, then tap Trust");
            }
            Err(IdeviceError::UserDeniedPairing) => bail!(BcError::Untrusted),
            Err(e) => return Err(report!("Could not pair with the iPhone: {e}").into_dynamic()),
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
    // Give lockdownd a moment to accept the new record.
    for _ in 0..10 {
        if device::facts(&f.provider).await.is_ok() {
            return Ok(());
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    bail!(BcError::Untrusted)
}

/// Remote Pairing file for iOS 17.4+ (RSD). Best effort: older iPhones or a
/// refused prompt just keep the classic pairing.
async fn remote_pairing(f: &Found) -> Option<Vec<u8>> {
    let svc = match RemotePairingLockdownService::connect(&f.provider).await {
        Ok(s) => s,
        Err(_) => {
            step(Step::Finish, StepState::Active, "This iPhone doesn't use Remote Pairing; using the classic pairing");
            return None;
        }
    };
    step(
        Step::Finish,
        StepState::Active,
        "Setting up Remote Pairing: if the iPhone asks \"Trust This Computer?\", tap Trust and enter your passcode",
    );
    let mut client = svc.into_client(HOST_NAME).ok()?;
    let mut rp = RpPairingFile::generate(HOST_NAME);
    let r = tokio::time::timeout(
        Duration::from_secs(120),
        client.connect(&mut rp, || async { "000000".to_string() }),
    )
    .await;
    match r {
        Ok(Ok(())) => Some(rp.to_bytes()),
        _ => {
            tracing::warn!("Remote Pairing setup failed; classic pairing only");
            None
        }
    }
}

fn uuid_upper() -> String {
    use rand::RngCore;
    let mut b = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut b);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02X}")).collect();
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

async fn two_factor_prompt(a: &Answers, p: TwoFactorCallbackParams) -> Result<TwoFactorCallbackResponse, Report> {
    emit(&Event::NeedTwoFactor {
        method: if p.sms { TwoFactorMethod::Sms } else { TwoFactorMethod::Device },
        numbers: p
            .numbers
            .iter()
            .map(|n| PhoneNumber { id: n.id, number: n.number_with_dial_code.clone() })
            .collect(),
        last_error: p.last_error.clone(),
    });
    Ok(match a.next(Expect::TwoFactor).await {
        Some(Input::TwoFactor(c)) if !p.unknown => TwoFactorCallbackResponse::SubmitCode(c),
        Some(Input::TwoFactor(_)) | Some(Input::SendToDevices) => TwoFactorCallbackResponse::SendToDevices,
        Some(Input::Sms(id)) => TwoFactorCallbackResponse::SendSms(id),
        Some(Input::Resend) if !p.unknown => TwoFactorCallbackResponse::ResendCode,
        Some(Input::Resend) => TwoFactorCallbackResponse::SendToDevices,
        _ => TwoFactorCallbackResponse::Abort,
    })
}

async fn revoke_prompt(
    a: &Answers,
    declined: &AtomicBool,
    preset: &std::sync::Mutex<Option<String>>,
    certs: Vec<DevelopmentCertificate>,
) -> Result<Option<Vec<String>>, Report> {
    if let Some(s) = preset.lock().unwrap().take() {
        return Ok(Some(vec![s]));
    }
    emit(&Event::TooManyCertificates {
        certificates: certs
            .iter()
            .map(|c| CertificateInfo {
                serial: c.serial_number.clone().unwrap_or_default(),
                name: c
                    .machine_name
                    .clone()
                    .filter(|s| !s.is_empty())
                    .or_else(|| c.name.clone())
                    .unwrap_or_default(),
                created: c
                    .expiration_date
                    .map(|d| {
                        // Free development certificates last one year.
                        let t: std::time::SystemTime = d.into();
                        let created = t.checked_sub(Duration::from_secs(365 * 86_400)).unwrap_or(t);
                        plist::Date::from(created).to_xml_format()
                    })
                    .unwrap_or_default(),
            })
            .collect(),
    });
    match a.next(Expect::Revoke).await {
        Some(Input::Revoke(s)) if !s.is_empty() => Ok(Some(s)),
        _ => {
            declined.store(true, Ordering::SeqCst);
            Ok(None)
        }
    }
}
