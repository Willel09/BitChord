//! iOS self refresh (CONTRACT.md "iOS FFI" -> refresh_self): log in, reuse
//! the identity from `SelfSign/identity.p12`, re-sign a copy of the running
//! bundle and install it over the pairing file at `host` (10.7.0.1).

use std::{
    net::IpAddr,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use isideload::{
    auth::apple_account::{TwoFactorCallbackParams, TwoFactorCallbackResponse},
    sideload::builder::MaxCertsBehavior,
    util::{callbacks::MaxCertsCallbackBox, storage::SideloadingStorage},
};
use rootcause::prelude::*;

use crate::{
    device,
    errors::BcError,
    identity::{self, IdentityJson},
    ids::SELF_SIGN_DIR,
    signer::{self, TargetDevice},
    storage::{JsonFileStorage, private_key_storage_key},
};

pub trait Listener: Send + Sync {
    fn progress(&self, fraction: f64, message: &str);
    /// Blocks until the user typed the code; `None` = not now.
    fn two_factor_code(&self) -> Option<String>;
}

#[derive(Debug, Clone)]
pub struct RefreshInput {
    pub app_bundle_path: String,
    pub documents_dir: String,
    pub apple_id: String,
    pub password: String,
    pub host: String,
    pub anisette_url: Option<String>,
}

pub struct SelfSignPaths {
    pub dir: PathBuf,
}

impl SelfSignPaths {
    pub fn new(documents_dir: impl AsRef<Path>) -> Self {
        Self { dir: documents_dir.as_ref().join(SELF_SIGN_DIR) }
    }
    pub fn pairing(&self) -> PathBuf {
        self.dir.join("pairing.plist")
    }
    pub fn identity_p12(&self) -> PathBuf {
        self.dir.join("identity.p12")
    }
    pub fn identity_json(&self) -> PathBuf {
        self.dir.join("identity.json")
    }
    /// isideload storage (anisette state, signing key) for the phone.
    pub fn state(&self) -> PathBuf {
        self.dir.join("state.json")
    }
}

pub fn parse_host(host: &str) -> Result<IpAddr, Report> {
    let h = if host.trim().is_empty() { crate::TUNNEL_HOST } else { host.trim() };
    h.parse::<IpAddr>()
        .map_err(|_| report!(BcError::Message(format!("Invalid iPhone address {h}"))).into_dynamic())
}

/// Seeds the storage with identity.p12's key so isideload finds the Mac's
/// certificate instead of making a new one. Returns the identity metadata.
pub fn seed_identity(paths: &SelfSignPaths, apple_id: &str, storage: &dyn SideloadingStorage) -> Option<IdentityJson> {
    let json: IdentityJson = serde_json::from_slice(&std::fs::read(paths.identity_json()).ok()?).ok()?;
    let p12 = std::fs::read(paths.identity_p12()).ok()?;
    match identity::private_key_der_from_p12(&p12, &json.p12_password) {
        Ok(der) => {
            let _ = storage.store_data(&private_key_storage_key(apple_id), &der);
            Some(json)
        }
        Err(e) => {
            tracing::warn!("identity.p12 unusable: {e}");
            Some(json)
        }
    }
}

pub async fn refresh_self(input: RefreshInput, listener: Arc<dyn Listener>) -> Result<i64, Report> {
    signer::init();
    let paths = SelfSignPaths::new(&input.documents_dir);
    let host = parse_host(&input.host)?;

    listener.progress(0.02, "Connecting to the iPhone");
    let pairing = device::load_pairing(paths.pairing())?;
    let provider = device::tcp_provider(host, pairing.clone());
    let facts = match tokio::time::timeout(Duration::from_secs(8), device::facts(&provider)).await {
        Ok(Ok(f)) => f,
        _ => bail!(BcError::NotReachable),
    };
    let udid = if facts.udid.is_empty() { pairing.udid.clone().unwrap_or_default() } else { facts.udid.clone() };

    let storage = signer::shared(JsonFileStorage::open(paths.state()));
    let ident = seed_identity(&paths, &input.apple_id, storage.0.as_ref());

    listener.progress(0.05, "Signing in to Apple");
    let l2 = listener.clone();
    let asked = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let two_factor = move |params: TwoFactorCallbackParams| {
        let l = l2.clone();
        let asked = asked.clone();
        async move {
            if params.unknown {
                // Apple lost track of the method; ask for a push to trusted devices once.
                if !asked.swap(true, std::sync::atomic::Ordering::SeqCst) {
                    return Ok(TwoFactorCallbackResponse::SendToDevices);
                }
                bail!(BcError::TwoFactorRequired);
            }
            let code = tokio::task::spawn_blocking(move || l.two_factor_code())
                .await
                .map_err(|e| report!("{e}"))?;
            match code.map(|c| c.trim().to_string()).filter(|c| !c.is_empty()) {
                Some(c) => Ok(TwoFactorCallbackResponse::SubmitCode(c)),
                None => bail!(BcError::TwoFactorRequired),
            }
        }
    };
    let anisette = signer::anisette_url(input.anisette_url.as_deref());
    let mut dev = signer::login(&input.apple_id, &input.password, &anisette, storage.clone(), two_factor).await?;

    listener.progress(0.15, "Checking your signing certificate");
    let team = signer::team(&mut dev, ident.as_ref().map(|i| i.team_id.as_str())).await?;
    let cert = signer::certificate(
        &mut dev,
        &team,
        &input.apple_id,
        &storage,
        &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
    )
    .await?;
    if ident.as_ref().map(|i| i.cert_serial.as_str()) != Some(cert.get_serial_number().as_str()) {
        // New certificate (the old one expired or was revoked): keep the phone's copy current.
        if let Ok((p12, json)) = identity::export(&cert, &team.team_id).await {
            let _ = std::fs::create_dir_all(&paths.dir);
            let _ = std::fs::write(paths.identity_p12(), p12);
            let _ = std::fs::write(paths.identity_json(), serde_json::to_vec_pretty(&json).unwrap_or_default());
        }
    }

    listener.progress(0.2, "Copying BitChord");
    let work = std::env::temp_dir().join("bitchord-refresh");
    let _ = std::fs::remove_dir_all(&work);
    let src = PathBuf::from(&input.app_bundle_path);
    let dst = work.join(src.file_name().unwrap_or_else(|| "BitChord.app".as_ref()));
    copy_dir(&src, &dst).context("Could not copy BitChord's app bundle")?;

    let l3 = listener.clone();
    let signed = signer::prepare_and_sign(
        &mut dev,
        &team,
        &cert,
        dst,
        &TargetDevice { udid, name: facts.name.clone() },
        move |f, m| l3.progress(0.2 + f * 0.6, m),
    )
    .await?;

    listener.progress(0.6, "Installing (BitChord closes once; open it again)");
    let l4 = listener.clone();
    isideload::sideload::install::install_app(&provider, &signed.bundle_dir, move |pct| {
        l4.progress(0.6 + pct as f64 / 100.0 * 0.4, "Installing");
    })
    .await
    .context("Failed to install the refreshed BitChord")?;
    let _ = std::fs::remove_dir_all(&work);
    listener.progress(1.0, "Done");
    Ok(signed.expires_unix)
}

/// Recursive copy that keeps symlinks as symlinks.
pub fn copy_dir(src: &Path, dst: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dst)?;
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let ty = entry.file_type()?;
        let to = dst.join(entry.file_name());
        if ty.is_symlink() {
            #[cfg(unix)]
            std::os::unix::fs::symlink(std::fs::read_link(entry.path())?, &to)?;
        } else if ty.is_dir() {
            copy_dir(&entry.path(), &to)?;
        } else {
            std::fs::copy(entry.path(), &to)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn host_parsing() {
        assert_eq!(parse_host("").unwrap().to_string(), "10.7.0.1");
        assert_eq!(parse_host(" 10.7.0.1 ").unwrap().to_string(), "10.7.0.1");
        assert!(parse_host("iphone.local").is_err());
    }

    #[test]
    fn copies_bundle() {
        let d = tempfile::tempdir().unwrap();
        let src = d.path().join("A.app");
        std::fs::create_dir_all(src.join("PlugIns/W.appex")).unwrap();
        std::fs::write(src.join("Info.plist"), b"x").unwrap();
        std::fs::write(src.join("PlugIns/W.appex/Info.plist"), b"y").unwrap();
        std::os::unix::fs::symlink("Info.plist", src.join("link")).unwrap();
        let dst = d.path().join("out/A.app");
        copy_dir(&src, &dst).unwrap();
        assert_eq!(std::fs::read(dst.join("PlugIns/W.appex/Info.plist")).unwrap(), b"y");
        assert!(std::fs::symlink_metadata(dst.join("link")).unwrap().file_type().is_symlink());
    }

    #[test]
    fn missing_identity_is_none() {
        let d = tempfile::tempdir().unwrap();
        let s = JsonFileStorage::open(d.path().join("s.json"));
        assert!(seed_identity(&SelfSignPaths::new(d.path()), "a@b.c", &s).is_none());
    }
}
