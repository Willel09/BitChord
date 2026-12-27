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
    diagnose(host, Ok(pairing), timeout).await.stage == Stage::Ok
}

/// How far a connection to lockdownd through the tunnel got.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    Ok,
    /// pairing.plist missing or unreadable.
    PairingFile,
    /// No TCP connection to host:62078 (timeout: packets go nowhere;
    /// refused: lockdownd isn't listening on the network).
    Connect,
    /// TCP connected, but lockdownd didn't answer a plain query.
    Lockdown,
    /// lockdownd refused the pairing record or the TLS session failed.
    Session,
    /// A different iPhone than the pairing file's answered.
    WrongDevice,
}

#[derive(Debug, Clone)]
pub struct Diagnosis {
    pub stage: Stage,
    pub detail: String,
    pub elapsed_ms: u64,
}

pub const LOCKDOWN_PORT: u16 = 62078;

/// Walks connect → lockdown query → TLS session → UDID, stopping at the
/// first stage that fails, all within `timeout`.
pub async fn diagnose(host: IpAddr, pairing: Result<PairingFile, String>, timeout: Duration) -> Diagnosis {
    diagnose_at(host, LOCKDOWN_PORT, pairing, timeout).await
}

pub async fn diagnose_at(host: IpAddr, port: u16, pairing: Result<PairingFile, String>, timeout: Duration) -> Diagnosis {
    let started = std::time::Instant::now();
    let deadline = tokio::time::Instant::now() + timeout;
    let done = |stage: Stage, detail: String| Diagnosis { stage, detail, elapsed_ms: started.elapsed().as_millis() as u64 };
    let pairing = match pairing {
        Ok(p) => p,
        Err(e) => return done(Stage::PairingFile, e),
    };
    let left = || deadline.saturating_duration_since(tokio::time::Instant::now());

    // A lockdown query over the WireGuard tunnel can lose its socket mid-read
    // (packets dropped while the tunnel re-keys). That is transient, so the
    // query is retried on a fresh connection while time remains. Only a failed
    // read is retried; a refusal or a wrong device is reported at once.
    let mut attempt = 0;
    let (mut l, public_udid) = loop {
        attempt += 1;
        let stream = match tokio::time::timeout(left(), tokio::net::TcpStream::connect((host, port))).await {
            Err(_) => {
                return done(Stage::Connect, format!("no answer from {host}:{port} within {} ms", timeout.as_millis()));
            }
            Ok(Err(e)) => {
                let hint = match e.kind() {
                    std::io::ErrorKind::ConnectionRefused => " (lockdownd isn't accepting network connections; run BitChord iPhone Setup on the Mac again)",
                    std::io::ErrorKind::PermissionDenied => " (blocked: check Settings › Privacy & Security › Local Network › BitChord)",
                    _ => "",
                };
                return done(Stage::Connect, format!("{host}:{port}: {e}{hint}"));
            }
            Ok(Ok(s)) => s,
        };
        let _ = stream.set_nodelay(true);
        let mut l = LockdownClient::new(idevice::Idevice::new(Box::new(stream), LABEL));
        match tokio::time::timeout(left(), l.get_value(Some("UniqueDeviceID"), None)).await {
            Ok(Ok(v)) => break (l, v.as_string().unwrap_or_default().to_string()),
            Err(_) => return done(Stage::Lockdown, "lockdownd didn't answer a query in time".into()),
            Ok(Err(e)) if attempt < 2 && !left().is_zero() && e.to_string().contains("socket io") => {
                tracing::debug!("lockdownd query lost its socket (attempt {attempt}), retrying");
                continue;
            }
            Ok(Err(e)) => {
                // The device hangs up on the unauthenticated query (seen on
                // iOS 27 through the loopback tunnel, every time). The real
                // install never makes that query: it starts the session with
                // the pairing file. So try that on a fresh connection, and
                // only report the original failure if it fails too.
                if e.to_string().contains("socket io") && !left().is_zero() {
                    if let Ok(Ok(s)) = tokio::time::timeout(left(), tokio::net::TcpStream::connect((host, port))).await {
                        let _ = s.set_nodelay(true);
                        let mut l2 = LockdownClient::new(idevice::Idevice::new(Box::new(s), LABEL));
                        if let Ok(Ok(_)) = tokio::time::timeout(left(), l2.start_session(&pairing)).await {
                            return done(Stage::Ok, format!("lockdownd at {host} accepted the pairing file (plain query refused: {e})"));
                        }
                    }
                }
                return done(Stage::Lockdown, format!("lockdownd query failed: {e}"));
            }
        }
    };
    if let Some(expected) = pairing.udid.as_deref().filter(|u| !u.is_empty())
        && !public_udid.is_empty()
        && !public_udid.eq_ignore_ascii_case(expected)
    {
        return done(Stage::WrongDevice, format!("{public_udid} answered, the pairing file is for {expected}"));
    }
    match tokio::time::timeout(left(), l.start_session(&pairing)).await {
        Err(_) => return done(Stage::Session, "the TLS session didn't complete in time".into()),
        Ok(Err(e)) => {
            let hint = match &e {
                idevice::IdeviceError::InvalidHostID => " (the iPhone no longer trusts this pairing: Trust settings were reset or the Mac re-paired; run BitChord iPhone Setup again)",
                _ if e.to_string().to_lowercase().contains("certificate") => " (the iPhone's TLS certificate doesn't match the pairing file)",
                _ => "",
            };
            return done(Stage::Session, format!("lockdownd refused the pairing/TLS session: {e}{hint}"));
        }
        Ok(Ok(_)) => {}
    }
    done(Stage::Ok, format!("lockdownd at {host} accepted the pairing file ({public_udid})"))
}

/// Serializes a pairing file and stamps the device UDID into it (the phone
/// needs it to know who it is talking to).
pub fn pairing_bytes(mut p: PairingFile, udid: &str) -> Result<Vec<u8>, Report> {
    if p.udid.is_none() {
        p.udid = Some(udid.to_string());
    }
    p.serialize().map_err(|e| report!("Could not save the pairing file: {e}").into_dynamic())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn pairing() -> PairingFile {
        let cert = rcgen::generate_simple_self_signed(vec!["Device".into()]).unwrap();
        let der = cert.cert.der().clone();
        PairingFile {
            device_certificate: der.clone(),
            host_private_key: cert.signing_key.serialize_pem().into_bytes(),
            host_certificate: der.clone(),
            root_private_key: cert.signing_key.serialize_pem().into_bytes(),
            root_certificate: der,
            system_buid: "BUID".into(),
            host_id: "HOST".into(),
            escrow_bag: None,
            wifi_mac_address: "00:00:00:00:00:00".into(),
            udid: Some("00008110-TEST".into()),
        }
    }

    async fn read_plist(s: &mut tokio::net::TcpStream) -> Option<plist::Dictionary> {
        let mut len = [0u8; 4];
        s.read_exact(&mut len).await.ok()?;
        let mut b = vec![0u8; u32::from_be_bytes(len) as usize];
        s.read_exact(&mut b).await.ok()?;
        plist::from_bytes(&b).ok()
    }

    async fn write_plist(s: &mut tokio::net::TcpStream, d: plist::Dictionary) {
        let mut b = Vec::new();
        plist::to_writer_xml(&mut b, &d).unwrap();
        s.write_all(&(b.len() as u32).to_be_bytes()).await.unwrap();
        s.write_all(&b).await.unwrap();
    }

    /// A fake lockdownd: answers GetValue with `udid`, StartSession with `session_error`.
    async fn fake_lockdownd(udid: &'static str, session_error: &'static str) -> u16 {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (mut s, _) = l.accept().await.unwrap();
            while let Some(req) = read_plist(&mut s).await {
                let mut d = plist::Dictionary::new();
                match req.get("Request").and_then(|v| v.as_string()) {
                    Some("GetValue") => {
                        let key = req.get("Key").and_then(|v| v.as_string()).unwrap_or("");
                        d.insert("Request".into(), "GetValue".into());
                        d.insert("Value".into(), if key == "ProductVersion" { "27.2.1" } else { udid }.into());
                    }
                    Some("StartSession") => {
                        assert_eq!(req.get("HostID").and_then(|v| v.as_string()), Some("HOST"));
                        d.insert("Request".into(), "StartSession".into());
                        d.insert("Error".into(), session_error.into());
                    }
                    _ => break,
                }
                write_plist(&mut s, d).await;
            }
        });
        port
    }

    const LO: IpAddr = IpAddr::V4(std::net::Ipv4Addr::LOCALHOST);
    const T: Duration = Duration::from_secs(3);

    #[tokio::test]
    async fn stages() {
        let d = diagnose_at(LO, 1, Err("missing".into()), T).await;
        assert_eq!(d.stage, Stage::PairingFile);

        // Nothing listening: refused.
        let free = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let d = diagnose_at(LO, free, Ok(pairing()), T).await;
        assert_eq!(d.stage, Stage::Connect);
        assert!(d.detail.contains("refused") || d.detail.contains("Connection refused"), "{}", d.detail);

        // Accepts, then hangs up: lockdown stage.
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        // Every connection is hung up on, including the retries.
        tokio::spawn(async move {
            loop {
                let Ok((s, _)) = l.accept().await else { break };
                drop(s);
            }
        });
        let d = diagnose_at(LO, port, Ok(pairing()), T).await;
        assert_eq!(d.stage, Stage::Lockdown, "{}", d.detail);

        // Accepts, never answers: lockdown timeout within the budget.
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = l.local_addr().unwrap().port();
        tokio::spawn(async move {
            let (_s, _) = l.accept().await.unwrap();
            tokio::time::sleep(Duration::from_secs(10)).await;
        });
        let d = diagnose_at(LO, port, Ok(pairing()), Duration::from_millis(500)).await;
        assert_eq!(d.stage, Stage::Lockdown);
        assert!(d.elapsed_ms < 1500);

        let port = fake_lockdownd("00008110-OTHER", "InvalidHostID").await;
        let d = diagnose_at(LO, port, Ok(pairing()), T).await;
        assert_eq!(d.stage, Stage::WrongDevice, "{}", d.detail);

        let port = fake_lockdownd("00008110-TEST", "InvalidHostID").await;
        let d = diagnose_at(LO, port, Ok(pairing()), T).await;
        assert_eq!(d.stage, Stage::Session, "{}", d.detail);
        assert!(d.detail.contains("no longer trusts"), "{}", d.detail);
    }
}
