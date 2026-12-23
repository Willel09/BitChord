//! UniFFI surface for the iOS app (CONTRACT.md "iOS FFI"). Every function is
//! synchronous and may block: call from a background thread/Task.

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use crate::{errors, protocol::ErrorCode, refresh, wg};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum SideloadError {
    #[error("Couldn't reach the iPhone. Make sure WireGuard (or LocalDevVPN) is switched on.")]
    NotReachable,
    #[error("Wrong Apple ID email or password.")]
    WrongPassword,
    #[error("Apple wants a two-factor code.")]
    TwoFactorRequired,
    #[error("Free Apple IDs can only have 3 sideloaded apps on a phone at once.")]
    AppLimit,
    #[error("Couldn't reach Apple. Check your internet connection.")]
    Network,
    #[error("{message}")]
    Other { message: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct RefreshRequest {
    /// `Bundle.main.bundlePath`
    pub app_bundle_path: String,
    /// The app's Documents folder; `SelfSign/…` is read under it.
    pub documents_dir: String,
    pub apple_id: String,
    pub password: String,
    /// "10.7.0.1"
    pub host: String,
    /// None = `https://ani.iloader.app`
    pub anisette_url: Option<String>,
    /// Self-update: a downloaded release IPA to sign and install instead of
    /// the running bundle (same team, bundle IDs and App Group). Must be a
    /// BitChord IPA with the widget and newer than the running build.
    #[uniffi(default = None)]
    pub ipa_path: Option<String>,
    /// Hex SHA-256 of `ipa_path` (the release's `.sha256` asset); required with it.
    #[uniffi(default = None)]
    pub ipa_sha256: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct RefreshResult {
    /// When the new provisioning profile expires (unix seconds).
    pub expires_unix: i64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct WireguardKeys {
    /// `[Interface] PrivateKey` for the WireGuard app.
    pub private_key: String,
    /// `[Peer] PublicKey` (the loopback proxy).
    pub peer_public_key: String,
}

#[uniffi::export(callback_interface)]
pub trait RefreshListener: Send + Sync {
    fn progress(&self, fraction: f64, message: String);
    /// May block (for minutes) until the user typed the code; None = give up.
    fn two_factor_code(&self) -> Option<String>;
}

fn runtime() -> Option<&'static tokio::runtime::Runtime> {
    static RT: OnceLock<Option<tokio::runtime::Runtime>> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("bitchord-sideload")
            .build()
            .ok()
    })
    .as_ref()
}

/// Set by `cancel_refresh`, cleared when a refresh starts.
static CANCEL: OnceLock<Arc<AtomicBool>> = OnceLock::new();

fn cancel_flag() -> Arc<AtomicBool> {
    CANCEL.get_or_init(|| Arc::new(AtomicBool::new(false))).clone()
}

/// Asks a running `refresh_self` to stop at the next stage boundary (it then
/// fails with `Other { message: "Refresh cancelled." }`). Once the install
/// itself has started it runs to completion. No-op when nothing runs.
#[uniffi::export]
pub fn cancel_refresh() {
    cancel_flag().store(true, Ordering::SeqCst);
}

static PROXY: Mutex<Option<wg::LoopbackProxy>> = Mutex::new(None);

/// Starts the loopback WireGuard peer (default bind "127.0.0.1:51820").
/// Idempotent, and self-healing: a proxy whose thread died or whose socket
/// no longer answers a probe (iOS may defunct sockets of a suspended app) is
/// replaced. Call it on every return to the foreground.
#[uniffi::export]
pub fn start_loopback_proxy(bind: String) -> Result<(), SideloadError> {
    let mut g = PROXY.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(p) = g.as_ref() {
        if p.is_alive(Duration::from_millis(300)) {
            return Ok(());
        }
        tracing::warn!("selfsign: loopback WireGuard peer stopped answering; restarting it");
    }
    if let Some(old) = g.take() {
        old.stop();
    }
    let p = wg::LoopbackProxy::start(&bind)
        .map_err(|e| SideloadError::Other { message: format!("Could not start the loopback tunnel on {bind}: {e}") })?;
    *g = Some(p);
    Ok(())
}

#[uniffi::export]
pub fn stop_loopback_proxy() {
    let p = PROXY.lock().unwrap_or_else(|p| p.into_inner()).take();
    if let Some(p) = p {
        p.stop();
    }
}

/// What the loopback WireGuard peer has seen (for the tunnel diagnosis).
#[derive(Debug, Clone, uniffi::Record)]
pub struct ProxyStatus {
    /// Started and answering a probe right now.
    pub running: bool,
    /// "127.0.0.1:51820" ("" when not running).
    pub listening: String,
    /// WireGuard datagrams received (any kind).
    pub datagrams: u64,
    /// Sessions established with the WireGuard app.
    pub handshakes: u64,
    /// Handshake initiations rejected (other keys).
    pub handshake_failures: u64,
    /// Handshakes this peer started after a restart (stale app session).
    pub initiations_sent: u64,
    /// Decrypted IP packets from the tunnel.
    pub tunnel_packets: u64,
    /// Packets sent back to the iPhone (10.7.0.0 ↔ 10.7.0.1).
    pub swapped: u64,
    /// Packets not from 10.7.0.0 to 10.7.0.1 (wrong profile Address).
    pub dropped: u64,
    /// Socket rebinds after errors.
    pub rebinds: u64,
    pub seconds_since_handshake: Option<u64>,
    pub seconds_since_datagram: Option<u64>,
    pub last_error: Option<String>,
    /// "src -> dst (proto n)" of the last dropped packet.
    pub last_dropped: Option<String>,
}

#[uniffi::export]
pub fn take_loopback_wakeups() -> u64 {
    crate::wg::WAKEUPS.swap(0, std::sync::atomic::Ordering::Relaxed)
}

#[uniffi::export]
pub fn loopback_proxy_status() -> ProxyStatus {
    let g = PROXY.lock().unwrap_or_else(|p| p.into_inner());
    let Some(p) = g.as_ref() else {
        return ProxyStatus {
            running: false,
            listening: String::new(),
            datagrams: 0,
            handshakes: 0,
            handshake_failures: 0,
            initiations_sent: 0,
            tunnel_packets: 0,
            swapped: 0,
            dropped: 0,
            rebinds: 0,
            seconds_since_handshake: None,
            seconds_since_datagram: None,
            last_error: None,
            last_dropped: None,
        };
    };
    let s = p.status();
    ProxyStatus {
        running: p.is_alive(Duration::from_millis(300)),
        listening: s.listening,
        datagrams: s.datagrams,
        handshakes: s.handshakes,
        handshake_failures: s.handshake_failures,
        initiations_sent: s.initiations_sent,
        tunnel_packets: s.tunnel_packets,
        swapped: s.swapped,
        dropped: s.dropped,
        rebinds: s.rebinds,
        seconds_since_handshake: s.seconds_since_handshake,
        seconds_since_datagram: s.seconds_since_datagram,
        last_error: s.last_error,
        last_dropped: s.last_dropped,
    }
}

/// Where a connection to lockdownd through the tunnel stopped.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TunnelStage {
    Ok,
    PairingFile,
    Connect,
    Lockdown,
    Session,
    WrongDevice,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TunnelDiagnosis {
    pub stage: TunnelStage,
    /// English detail for logs ("no answer from 10.7.0.1:62078 within 3000 ms").
    pub detail: String,
    pub elapsed_ms: u64,
}

/// `device_reachable` with the reason. Never panics.
#[uniffi::export]
pub fn diagnose_tunnel(pairing_plist_path: String, host: String, timeout_ms: u32) -> TunnelDiagnosis {
    let fail = |stage, detail: String| TunnelDiagnosis { stage, detail, elapsed_ms: 0 };
    catch_unwind(AssertUnwindSafe(|| {
        let pairing = crate::device::load_pairing(&pairing_plist_path).map_err(|e| format!("{e}"));
        let host = match refresh::parse_host(&host) {
            Ok(h) => h,
            Err(e) => return fail(TunnelStage::Connect, format!("{e}")),
        };
        let Some(rt) = runtime() else { return fail(TunnelStage::Connect, "no runtime".into()) };
        let t = Duration::from_millis(timeout_ms.clamp(100, 60_000) as u64);
        let d = rt.block_on(crate::device::diagnose(host, pairing, t));
        use crate::device::Stage as S;
        let stage = match d.stage {
            S::Ok => TunnelStage::Ok,
            S::PairingFile => TunnelStage::PairingFile,
            S::Connect => TunnelStage::Connect,
            S::Lockdown => TunnelStage::Lockdown,
            S::Session => TunnelStage::Session,
            S::WrongDevice => TunnelStage::WrongDevice,
        };
        if stage != TunnelStage::Ok {
            tracing::warn!("selfsign: tunnel check {stage:?} after {} ms: {}", d.elapsed_ms, d.detail);
        }
        TunnelDiagnosis { stage, detail: d.detail, elapsed_ms: d.elapsed_ms }
    }))
    .unwrap_or_else(|_| fail(TunnelStage::Connect, "the tunnel check crashed".into()))
}

/// Fixed key pair the WireGuard tunnel config must use with this proxy.
#[uniffi::export]
pub fn wireguard_keys() -> WireguardKeys {
    let k = wg::keys();
    WireguardKeys { private_key: k.private_key, peer_public_key: k.peer_public_key }
}

/// Complete `.conf` text for "Add BitChord to WireGuard".
#[uniffi::export]
pub fn wireguard_config() -> String {
    wg::config_text(Some("BitChord self-refresh tunnel"))
}

/// True when lockdownd at `host` (normally "10.7.0.1") accepts the pairing file.
#[uniffi::export]
pub fn device_reachable(pairing_plist_path: String, host: String, timeout_ms: u32) -> bool {
    diagnose_tunnel(pairing_plist_path, host, timeout_ms).stage == TunnelStage::Ok
}

struct ListenerAdapter(Box<dyn RefreshListener>);

impl refresh::Listener for ListenerAdapter {
    fn progress(&self, fraction: f64, message: &str) {
        self.0.progress(fraction.clamp(0.0, 1.0), message.to_string());
    }
    fn two_factor_code(&self) -> Option<String> {
        self.0.two_factor_code()
    }
}

/// Re-signs the running app and reinstalls it on this iPhone. The OS kills
/// the app when the install replaces it, so this may never return.
#[uniffi::export]
pub fn refresh_self(req: RefreshRequest, listener: Box<dyn RefreshListener>) -> Result<RefreshResult, SideloadError> {
    let input = refresh::RefreshInput {
        app_bundle_path: req.app_bundle_path,
        documents_dir: req.documents_dir,
        apple_id: req.apple_id,
        password: req.password,
        host: req.host,
        anisette_url: req.anisette_url,
        ipa_path: req.ipa_path,
        ipa_sha256: req.ipa_sha256,
    };
    let listener: Arc<dyn refresh::Listener> = Arc::new(ListenerAdapter(listener));
    let Some(rt) = runtime() else {
        return Err(SideloadError::Other { message: "Could not start the background runtime.".into() });
    };
    let cancel = cancel_flag();
    cancel.store(false, Ordering::SeqCst);
    let r = catch_unwind(AssertUnwindSafe(|| rt.block_on(refresh::refresh_self(input, listener, cancel))));
    match r {
        Ok(Ok(expires_unix)) => Ok(RefreshResult { expires_unix }),
        Ok(Err(report)) => Err(map_error(&report)),
        Err(_) => Err(SideloadError::Other { message: "The refresh crashed; try again.".into() }),
    }
}

fn map_error(report: &rootcause::Report) -> SideloadError {
    let f = errors::facts(report);
    if matches!(f.own, Some(errors::BcError::NotReachable)) {
        return SideloadError::NotReachable;
    }
    if matches!(f.own, Some(errors::BcError::TwoFactorRequired)) {
        return SideloadError::TwoFactorRequired;
    }
    if matches!(f.own, Some(errors::BcError::Cancelled)) {
        return SideloadError::Other { message: "Refresh cancelled.".into() };
    }
    let (code, message) = errors::classify_facts(&f);
    tracing::warn!("refresh failed: {code:?}");
    match code {
        ErrorCode::WrongPassword => SideloadError::WrongPassword,
        ErrorCode::AppLimit => SideloadError::AppLimit,
        ErrorCode::Network | ErrorCode::Anisette => SideloadError::Network,
        ErrorCode::NoDevice | ErrorCode::Untrusted => SideloadError::NotReachable,
        _ => SideloadError::Other { message },
    }
}
