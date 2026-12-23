//! Login, team, certificate, App IDs + App Group, profiles and signing.
//! Shared by the Mac CLI and the iOS self refresh.
//!
//! We don't use isideload's `Sideloader::sign_app` because it derives
//! `<bundle id>.<TEAMID>` / `group.<that>` and only injects `ALTAppGroups`
//! for AltStore-family apps; BitChord needs the contract's IDs and plist keys.

use std::{collections::BTreeMap, path::PathBuf, sync::Arc, time::UNIX_EPOCH};

use apple_codesign_quick::{BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle};
use isideload::{
    anisette::remote_v3::{DEFAULT_ANISETTE_V3_URL, RemoteV3AnisetteProvider},
    auth::apple_account::AppleAccount,
    dev::{
        app_groups::AppGroupsApi,
        app_ids::{AppId, AppIdsApi, Profile},
        developer_session::DeveloperSession,
        devices::DevicesApi,
        teams::{DeveloperTeam, TeamsApi},
    },
    sideload::{application::Application, builder::MaxCertsBehavior, cert_identity::CertificateIdentity},
    util::{
        callbacks::{MaxCertsCallback, TwoFactorCallback},
        storage::SideloadingStorage,
    },
};
use plist::Dictionary;
use rootcause::prelude::*;
use tracing::{info, warn};

use crate::{
    errors::BcError,
    ids,
    plistedit::{self, MainAppExtras},
    storage::SharedStorage,
};

static INIT: std::sync::Once = std::sync::Once::new();

/// Installs the rustls crypto provider and isideload's error hooks once.
pub fn init() {
    INIT.call_once(|| {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();
    });
}

pub fn anisette_url(override_url: Option<&str>) -> String {
    override_url
        .map(str::to_owned)
        .filter(|s| !s.trim().is_empty())
        .or_else(|| std::env::var("BITCHORD_ANISETTE_URL").ok().filter(|s| !s.trim().is_empty()))
        .unwrap_or_else(|| DEFAULT_ANISETTE_V3_URL.to_string())
}

/// Logs in and opens a developer (Xcode) session.
pub async fn login<C: TwoFactorCallback>(
    apple_id: &str,
    password: &str,
    anisette: &str,
    storage: SharedStorage,
    two_factor: C,
) -> Result<DeveloperSession, Report> {
    init();
    let provider = RemoteV3AnisetteProvider::new(anisette, Box::new(storage), "0".to_string())?;
    let mut account = AppleAccount::builder(apple_id)
        .anisette_provider(provider)
        .login(password, two_factor)
        .await?;
    DeveloperSession::from_account(&mut account).await
}

/// Picks the team: `preferred` if listed, else a personal/free team, else the first.
pub fn pick_team(teams: &[DeveloperTeam], preferred: Option<&str>) -> Option<DeveloperTeam> {
    if let Some(p) = preferred
        && let Some(t) = teams.iter().find(|t| t.team_id.eq_ignore_ascii_case(p))
    {
        return Some(t.clone());
    }
    let personal = |t: &&DeveloperTeam| {
        let ty = t.r#type.as_deref().unwrap_or("").to_lowercase();
        let name = t.name.as_deref().unwrap_or("").to_lowercase();
        ty.contains("individual") || ty.contains("free") || name.contains("personal team")
    };
    teams.iter().find(personal).or(teams.first()).cloned()
}

pub async fn team(dev: &mut DeveloperSession, preferred: Option<&str>) -> Result<DeveloperTeam, Report> {
    let teams = dev.list_teams().await?;
    pick_team(&teams, preferred).ok_or_else(|| report!("This Apple ID has no developer team").into_dynamic())
}

pub async fn certificate<C: MaxCertsCallback>(
    dev: &mut DeveloperSession,
    team: &DeveloperTeam,
    apple_id: &str,
    storage: &SharedStorage,
    max_certs: &MaxCertsBehavior<C>,
) -> Result<CertificateIdentity, Report> {
    CertificateIdentity::retrieve(ids::CERT_MACHINE_NAME, apple_id, dev, team, storage, max_certs).await
}

#[derive(Debug, Clone)]
pub struct TargetDevice {
    pub udid: String,
    pub name: String,
}

#[derive(Debug, Clone)]
pub struct SignedApp {
    pub bundle_dir: PathBuf,
    pub bundle_id: String,
    pub group_id: String,
    /// Earliest provisioning profile expiry (unix seconds).
    pub expires_unix: i64,
    /// False if a profile lacked the App Group (widgets won't share data).
    pub group_ok: bool,
}

/// Prepares and signs `app_path` (an .ipa or an .app directory; an .app is
/// modified in place, so pass a copy) for `team` and `device`.
pub async fn prepare_and_sign<P>(
    dev: &mut DeveloperSession,
    team: &DeveloperTeam,
    cert: &CertificateIdentity,
    app_path: PathBuf,
    device: &TargetDevice,
    progress: P,
) -> Result<SignedApp, Report>
where
    P: Fn(f64, &str),
{
    progress(0.0, "Registering this iPhone with your Apple ID");
    dev.ensure_device_registered(team, &device.name, &device.udid, None).await?;

    let mut app = Application::new(app_path)?;
    let old_main = app.main_bundle_id()?;
    let new_main = ids::app_bundle_id(&team.team_id);
    let group = ids::app_group_id(&team.team_id);

    // (bundle id, display name) for the main app and every extension.
    let mut targets: Vec<(String, String)> = vec![(new_main.clone(), "BitChord".to_string())];
    for ext in app.bundle.app_extensions() {
        let old = ext.bundle_identifier().unwrap_or_default().to_string();
        let new = ids::map_nested_bundle_id(&old_main, &old, &new_main).ok_or_else(|| {
            report!(BcError::Message(format!("Extension {old} is not part of {old_main}")))
        })?;
        let name = format!("BitChord {}", ext.bundle_name().unwrap_or("Extension"));
        targets.push((new, name));
    }

    progress(0.1, "Creating App IDs");
    let app_ids = ensure_app_ids(dev, team, &targets).await?;

    progress(0.2, "Registering the App Group (for widgets)");
    let app_group = dev.ensure_app_group(team, "BitChord", &group, None).await?;
    let mut by_id: BTreeMap<String, AppId> = BTreeMap::new();
    for mut id in app_ids {
        id.ensure_group_feature(dev, team).await?;
        dev.assign_app_group(team, &app_group, &id, None).await?;
        by_id.insert(id.identifier.clone(), id);
    }

    progress(0.3, "Downloading provisioning profiles");
    let mut profiles: BTreeMap<String, Profile> = BTreeMap::new();
    for (bundle_id, _) in &targets {
        let id = by_id
            .get(bundle_id)
            .ok_or_else(|| report!("App ID {bundle_id} was not registered"))?;
        let p = dev.download_team_provisioning_profile(team, id, None).await?;
        profiles.insert(bundle_id.clone(), p);
    }

    // Info.plists.
    plistedit::rewrite_info_plist(
        &mut app.bundle.app_info,
        &new_main,
        &group,
        Some(&MainAppExtras { device_udid: Some(&device.udid) }),
    );
    for ext in app.bundle.app_extensions_mut() {
        let old = ext.bundle_identifier().unwrap_or_default().to_string();
        let new = ids::map_nested_bundle_id(&old_main, &old, &new_main).unwrap_or(old);
        plistedit::rewrite_info_plist(&mut ext.app_info, &new, &group, None);
    }
    app.bundle.write_info()?;
    for ext in app.bundle.app_extensions() {
        ext.write_info()?;
    }

    // Entitlements per bundle.
    let mut group_ok = true;
    let mut entitlements: BTreeMap<String, Dictionary> = BTreeMap::new();
    let mut expires_unix = i64::MAX;
    for (bundle_id, profile) in &profiles {
        let parsed = ProvisioningProfile::parse(profile.encoded_profile.as_ref())?;
        let e = plistedit::build_entitlements(parsed.entitlements(), &group);
        if !e.has_group {
            warn!("Provisioning profile for {bundle_id} has no App Group");
            group_ok = false;
        }
        entitlements.insert(bundle_id.clone(), e.dict);
        let exp: std::time::SystemTime = profile.date_expire.into();
        if let Ok(d) = exp.duration_since(UNIX_EPOCH) {
            expires_unix = expires_unix.min(d.as_secs() as i64);
        }
    }

    progress(0.4, "Signing BitChord");
    let main_profile = &profiles[&new_main];
    let parsed_main = ProvisioningProfile::parse(main_profile.encoded_profile.as_ref())?;
    let chain = cert.profile_to_certificate_chain(&parsed_main)?;
    let signer = RustCryptoCmsSigner::new(cert.private_key.clone(), cert.certificate.clone(), chain);
    let mut settings =
        BundleSigningSettings::new(&team.team_id, entitlements[&new_main].clone(), Some(&signer));
    settings.embedded_mobileprovision = Some(main_profile.encoded_profile.as_ref());
    settings.embedded_mobileprovisions_by_bundle_id = profiles
        .iter()
        .filter(|(id, _)| **id != new_main)
        .map(|(id, p)| (id.clone(), p.encoded_profile.as_ref()))
        .collect();
    settings.entitlements_by_bundle_id = entitlements
        .iter()
        .filter(|(id, _)| **id != new_main)
        .map(|(id, e)| (id.clone(), e.clone()))
        .collect();
    sign_bundle(&app.bundle.bundle_dir, &settings).context("Failed to sign BitChord")?;
    info!("Signed");
    progress(0.5, "Signed");

    Ok(SignedApp {
        bundle_dir: app.bundle.bundle_dir.clone(),
        bundle_id: new_main,
        group_id: group,
        expires_unix: if expires_unix == i64::MAX { 0 } else { expires_unix },
        group_ok,
    })
}

async fn ensure_app_ids(
    dev: &mut DeveloperSession,
    team: &DeveloperTeam,
    targets: &[(String, String)],
) -> Result<Vec<AppId>, Report> {
    let existing = dev.list_app_ids(team, None).await?;
    let missing: Vec<_> = targets
        .iter()
        .filter(|(id, _)| !existing.app_ids.iter().any(|a| &a.identifier == id))
        .collect();
    if let Some(avail) = existing.available_quantity
        && avail >= 0
        && missing.len() as i64 > avail
    {
        bail!(BcError::AppIdLimit);
    }
    for (id, name) in missing {
        if let Err(e) = dev.add_app_id(team, name, id, None).await {
            let text = format!("{e}").to_lowercase();
            if text.contains("maximum") || text.contains("limit") {
                return Err(e.context(BcError::AppIdLimit).into_dynamic());
            }
            return Err(e);
        }
    }
    let all = dev.list_app_ids(team, None).await?;
    Ok(all
        .app_ids
        .into_iter()
        .filter(|a| targets.iter().any(|(id, _)| &a.identifier == id))
        .collect())
}

/// Expiry as ISO 8601 (UTC).
pub fn iso8601(unix: i64) -> String {
    let t = UNIX_EPOCH + std::time::Duration::from_secs(unix.max(0) as u64);
    plist::Date::from(t).to_xml_format()
}

/// A storage handle usable as `Arc<dyn SideloadingStorage>`.
pub fn shared(s: impl SideloadingStorage + 'static) -> SharedStorage {
    SharedStorage(Arc::new(s))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(id: &str, ty: Option<&str>, name: Option<&str>) -> DeveloperTeam {
        DeveloperTeam {
            name: name.map(Into::into),
            team_id: id.into(),
            r#type: ty.map(Into::into),
            status: None,
        }
    }

    #[test]
    fn team_choice() {
        let teams = vec![t("PAID000001", Some("Company/Organization"), Some("Acme")), t("FREE000001", Some("Individual"), Some("Jo (Personal Team)"))];
        assert_eq!(pick_team(&teams, None).unwrap().team_id, "FREE000001");
        assert_eq!(pick_team(&teams, Some("paid000001")).unwrap().team_id, "PAID000001");
        assert_eq!(pick_team(&teams[..1], None).unwrap().team_id, "PAID000001");
        assert!(pick_team(&[], None).is_none());
    }

    #[test]
    fn iso_dates() {
        assert_eq!(iso8601(0), "1970-01-01T00:00:00Z");
        assert_eq!(iso8601(1_798_675_200), "2026-12-31T00:00:00Z");
    }

    #[test]
    fn anisette_default() {
        assert_eq!(anisette_url(Some("https://x.example")), "https://x.example");
        if std::env::var("BITCHORD_ANISETTE_URL").is_err() {
            assert_eq!(anisette_url(None), "https://ani.iloader.app");
            assert_eq!(anisette_url(Some("  ")), "https://ani.iloader.app");
        }
    }
}
