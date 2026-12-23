//! UniFFI surface for the iOS app (CONTRACT.md "iOS FFI"). Every function is
//! synchronous and may block: call from a background thread/Task.

use std::{
    sync::{Arc, Mutex, OnceLock},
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

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("bitchord-sideload")
            .build()
            .expect("tokio runtime")
    })
}

static PROXY: Mutex<Option<wg::LoopbackProxy>> = Mutex::new(None);

/// Starts the loopback WireGuard peer (default bind "127.0.0.1:51820").
/// Calling it while running is a no-op.
#[uniffi::export]
pub fn start_loopback_proxy(bind: String) -> Result<(), SideloadError> {
    let mut g = PROXY.lock().unwrap_or_else(|p| p.into_inner());
    if g.is_some() {
        return Ok(());
    }
    let p = wg::LoopbackProxy::start(&bind)
        .map_err(|e| SideloadError::Other { message: format!("Could not start the loopback tunnel: {e}") })?;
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
    let Ok(pairing) = crate::device::load_pairing(&pairing_plist_path) else { return false };
    let Ok(host) = refresh::parse_host(&host) else { return false };
    let t = Duration::from_millis(timeout_ms.max(100) as u64);
    runtime().block_on(crate::device::reachable(host, pairing, t))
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
    };
    let listener: Arc<dyn refresh::Listener> = Arc::new(ListenerAdapter(listener));
    match runtime().block_on(refresh::refresh_self(input, listener)) {
        Ok(expires_unix) => Ok(RefreshResult { expires_unix }),
        Err(report) => Err(map_error(&report)),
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
