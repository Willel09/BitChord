//! Lockdown helpers shared by the Mac CLI (usbmuxd) and the iOS refresh
//! (pairing file over TCP to 10.7.0.1).

use std::{net::IpAddr, path::Path, time::Duration};

use idevice::{
    IdeviceService,
    afc::opcode::AfcFopenMode,
    house_arrest::HouseArrestClient,
    lockdown::LockdownClient,
    pairing_file::PairingFile,
    provider::{IdeviceProvider, TcpProvider},
};
use rootcause::prelude::*;

use crate::errors::BcError;

pub const WIRELESS_DOMAIN: &str = "com.apple.mobile.wireless_lockdown";
pub const AMFI_DOMAIN: &str = "com.apple.security.mac.amfi";
pub const LABEL: &str = "bitchord";

/// Lockdown connection with a started (TLS) session.
pub async fn session(provider: &impl IdeviceProvider) -> Result<LockdownClient, Report> {
    let mut l = LockdownClient::connect(provider)
        .await
        .context("Failed to connect to the iPhone's lockdown service")?;
    let pairing = provider
        .get_pairing_file()
        .await
        .context("Failed to get the pairing file")?;
    // The patched idevice (vendor/PATCHES.md) pins TLS to the pairing
    // record's DeviceCertificate; then make sure it's the same iPhone.
    l.start_session(&pairing)
        .await
        .context("Failed to start a lockdown session")?;
    if let Some(expected) = pairing.udid.as_deref().filter(|u| !u.is_empty()) {
        let actual = s(l.get_value(Some("UniqueDeviceID"), None).await);
        if !actual.eq_ignore_ascii_case(expected) {
            bail!(BcError::Message(format!(
                "Connected to a different iPhone ({actual}) than the pairing file's ({expected})"
            )));
        }
    }
    Ok(l)
}

#[derive(Debug, Clone, Default)]
pub struct DeviceFacts {
    pub udid: String,
    pub name: String,
    pub ios: String,
    pub developer_mode: Option<bool>,
}

fn s(v: Result<plist::Value, idevice::IdeviceError>) -> String {
    v.ok().and_then(|v| v.as_string().map(str::to_owned)).unwrap_or_default()
}

/// Values readable without a session (ProductVersion, DeviceName, UDID).
pub async fn public_facts(provider: &impl IdeviceProvider) -> Result<DeviceFacts, Report> {
    let mut l = LockdownClient::connect(provider)
        .await
        .context("Failed to connect to the iPhone's lockdown service")?;
    Ok(DeviceFacts {
        udid: s(l.get_value(Some("UniqueDeviceID"), None).await),
        name: s(l.get_value(Some("DeviceName"), None).await),
        ios: s(l.get_value(Some("ProductVersion"), None).await),
        developer_mode: None,
    })
}

/// Everything, through a paired session.
pub async fn facts(provider: &impl IdeviceProvider) -> Result<DeviceFacts, Report> {
    let mut l = session(provider).await?;
    let developer_mode = l
        .get_value(Some("DeveloperModeStatus"), Some(AMFI_DOMAIN))
        .await
        .ok()
        .and_then(|v| v.as_boolean());
    Ok(DeviceFacts {
        udid: s(l.get_value(Some("UniqueDeviceID"), None).await),
        name: s(l.get_value(Some("DeviceName"), None).await),
        ios: s(l.get_value(Some("ProductVersion"), None).await),
        developer_mode,
    })
}

/// `EnableWifiDebugging` + `EnableWifiConnections`, so lockdownd accepts the
/// pairing file over a network interface (Wi-Fi sync / the WireGuard loopback).
pub async fn enable_wifi(provider: &impl IdeviceProvider) -> Result<(), Report> {
    let mut l = session(provider).await?;
    l.set_value("EnableWifiDebugging", plist::Value::Boolean(true), Some(WIRELESS_DOMAIN))
        .await
        .context("Could not enable wireless debugging on the iPhone")?;
    l.set_value("EnableWifiConnections", plist::Value::Boolean(true), Some(WIRELESS_DOMAIN))
        .await
        .context("Could not allow network connections on the iPhone")?;
    Ok(())
}

/// Writes files under the app's Documents (house_arrest VendDocuments).
/// `rel` paths are relative to Documents, e.g. `SelfSign/pairing.plist`.
pub async fn write_documents(
    provider: &impl IdeviceProvider,
    bundle_id: &str,
    files: &[(String, Vec<u8>)],
) -> Result<(), Report> {
    // VendContainer works for any developer-signed (get-task-allow) app and
    // keeps the secrets out of the Files app; VendDocuments only works for
    // apps with UIFileSharingEnabled, so it is just the fallback.
    let ha = HouseArrestClient::connect(provider)
        .await
        .context("Could not open BitChord's Documents folder on the iPhone")?;
    let mut afc = match ha.vend_container(bundle_id).await {
        Ok(afc) => afc,
        Err(_) => HouseArrestClient::connect(provider)
            .await
            .context("Could not open BitChord's Documents folder on the iPhone")?
            .vend_documents(bundle_id)
            .await
            .context("Could not open BitChord's Documents folder on the iPhone")?,
    };
    for (rel, bytes) in files {
        let path = format!("/Documents/{}", rel.trim_start_matches('/'));
        if let Some(parent) = Path::new(&path).parent() {
            let _ = afc.mk_dir(parent.to_string_lossy().to_string()).await;
        }
        let mut f = afc
            .open(path.clone(), AfcFopenMode::WrOnly)
            .await
            .context(format!("Could not write {rel} on the iPhone"))?;
        for chunk in bytes.chunks(256 * 1024) {
            f.write_entire(chunk).await.context(format!("Could not write {rel} on the iPhone"))?;
        }
        f.close().await.context(format!("Could not write {rel} on the iPhone"))?;
    }
    Ok(())
}

pub fn tcp_provider(host: IpAddr, pairing: PairingFile) -> TcpProvider {
    TcpProvider { addr: host, scope_id: None, pairing_file: pairing, label: LABEL.into() }
}

pub fn load_pairing(path: impl AsRef<Path>) -> Result<PairingFile, Report> {
    PairingFile::read_from_file(path.as_ref())
        .map_err(|e| report!("Could not read the pairing file: {e}").into_dynamic())
}

/// True when lockdownd at `host` answers and accepts the pairing file.
pub async fn reachable(host: IpAddr, pairing: PairingFile, timeout: Duration) -> bool {
    let p = tcp_provider(host, pairing);
    matches!(tokio::time::timeout(timeout, session(&p)).await, Ok(Ok(_)))
}

/// Serializes a pairing file and stamps the device UDID into it (the phone
/// needs it to know who it is talking to).
pub fn pairing_bytes(mut p: PairingFile, udid: &str) -> Result<Vec<u8>, Report> {
    if p.udid.is_none() {
        p.udid = Some(udid.to_string());
    }
    p.serialize().map_err(|e| report!("Could not save the pairing file: {e}").into_dynamic())
}
