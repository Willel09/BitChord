//! Login, team, certificate, App IDs + App Group, profiles and signing.
//! Shared by the Mac CLI and the iOS self refresh.
//!
//! We don't use isideload's `Sideloader::sign_app` because it derives
//! `<bundle id>.<TEAMID>` / `group.<that>` and only injects `ALTAppGroups`
//! for AltStore-family apps; BitChord needs the contract's IDs and plist keys.

use std::{collections::BTreeMap, path::PathBuf, sync::Arc, time::UNIX_EPOCH};

use apple_codesign_quick::{BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle};
use isideload::{
    anisette::remote_v3::{ANISETTE_STATE_KEY, DEFAULT_ANISETTE_V3_URL, RemoteV3AnisetteProvider},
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

use std::time::Duration;

use crate::{
    errors::BcError,
    guard::Guard,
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

/// How many fresh anisette identities to try when Apple answers -29004.
/// Since 2026-12-25 Apple refuses roughly 11 in 12 new identities with
/// "possible environment mismatch" at the init step, before the password is
/// checked (nab138/iloader#1648), so trying another one is safe for the account.
const MAX_IDENTITY_TRIES: usize = 20;

/// Logs in and opens a developer (Xcode) session.
pub async fn login<C: TwoFactorCallback + Clone>(
    apple_id: &str,
    password: &str,
    anisette: &str,
    storage: SharedStorage,
    two_factor: C,
) -> Result<DeveloperSession, Report> {
    init();
    let mut attempt = 0;
    loop {
        attempt += 1;
        let provider = RemoteV3AnisetteProvider::new(anisette, Box::new(storage.clone()), "0".to_string())?;
        let result = AppleAccount::builder(apple_id)
            .anisette_provider(provider)
            .login(password, two_factor.clone())
            .await;
        match result {
            Ok(mut account) => return DeveloperSession::from_account(&mut account).await,
            Err(e) => {
                let refused_identity = crate::errors::facts(&e).auth_code == Some(-29004);
                if !refused_identity || attempt >= MAX_IDENTITY_TRIES {
                    return Err(e);
                }
                tracing::info!("Apple refused this anisette identity (-29004), trying a fresh one ({attempt})");
                let _ = storage.delete(ANISETTE_STATE_KEY);
            }
        }
    }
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

/// Exactly `team_id` (case-insensitive) or an error: the on-device refresh
/// must never move BitChord to another team.
pub async fn team_strict(dev: &mut DeveloperSession, team_id: &str) -> Result<DeveloperTeam, Report> {
    let teams = dev.list_teams().await?;
    teams
        .into_iter()
        .find(|t| t.team_id.eq_ignore_ascii_case(team_id))
        .ok_or_else(|| {
            report!(BcError::Message(format!(
                "This BitChord was signed with team {} which this Apple ID can't use. Sign in with the Apple ID you used on the Mac, or set BitChord up again from the Mac.",
                team_id.to_uppercase()
            )))
            .into_dynamic()
        })
}

/// What a bundle must look like before we sign it and hand it secrets.
#[derive(Debug, Clone)]
pub struct SignPolicy {
    /// Accepted CFBundleIdentifier of the bundle as given (before rewriting).
    pub allowed_source_ids: Vec<String>,
}

impl SignPolicy {
    /// A fresh BitChord IPA (Mac setup / refresh-usb).
    pub fn ipa() -> Self {
        Self { allowed_source_ids: vec![ids::BASE_BUNDLE_ID.to_string()] }
    }
    /// The running, already re-signed app (on-device refresh).
    pub fn running(bundle_id: &str) -> Self {
        Self { allowed_source_ids: vec![bundle_id.to_string()] }
    }
}

pub const WIDGET_DIR: &str = "PlugIns/BitChordWidget.appex";

/// Refuses anything that isn't BitChord with its widget extension.
pub fn validate_bundle(app: &Application, policy: &SignPolicy) -> Result<(), Report> {
    let id = app.bundle.bundle_identifier().unwrap_or_default();
    if !policy.allowed_source_ids.iter().any(|a| a == id) {
        bail!(BcError::WrongIpa(format!("bundle ID {id}")));
    }
    if !app.bundle.bundle_dir.join(WIDGET_DIR).join("Info.plist").is_file() {
        bail!(BcError::WrongIpa("no BitChordWidget extension".into()));
    }
    Ok(())
}

pub const T_API: Duration = Duration::from_secs(90);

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

}

/// Prepares and signs `app_path` (an .ipa or an .app directory; an .app is
/// modified in place, so pass a copy) for `team` and `device`.
#[allow(clippy::too_many_arguments)]
pub async fn prepare_and_sign<P>(
    dev: &mut DeveloperSession,
    team: &DeveloperTeam,
    cert: &CertificateIdentity,
    app_path: PathBuf,
    device: &TargetDevice,
    policy: &SignPolicy,
    guard: &Guard,
    progress: P,
) -> Result<SignedApp, Report>
where
    P: Fn(f64, &str),
{
    let mut app = Application::new(app_path)?;
    validate_bundle(&app, policy)?;

    progress(0.0, "Registering this iPhone with your Apple ID");
    guard
        .stage("registering the iPhone", T_API, dev.ensure_device_registered(team, &device.name, &device.udid, None))
        .await?;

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
    let app_ids = guard.stage("creating App IDs", T_API, ensure_app_ids(dev, team, &targets)).await?;

    progress(0.2, "Registering the App Group (for widgets)");
    let by_id = guard
        .stage("registering the App Group", T_API, async {
            let app_group = dev.ensure_app_group(team, "BitChord", &group, None).await?;
            let mut by_id: BTreeMap<String, AppId> = BTreeMap::new();
            for mut id in app_ids {
                id.ensure_group_feature(dev, team).await?;
                dev.assign_app_group(team, &app_group, &id, None).await?;
                by_id.insert(id.identifier.clone(), id);
            }
            Ok::<_, Report>(by_id)
        })
        .await?;

    progress(0.3, "Downloading provisioning profiles");
    let profiles = guard
        .stage("downloading provisioning profiles", T_API, async {
            let mut profiles: BTreeMap<String, Profile> = BTreeMap::new();
            for (bundle_id, _) in &targets {
                let id = by_id
                    .get(bundle_id)
                    .ok_or_else(|| report!("App ID {bundle_id} was not registered"))?;
                let p = dev.download_team_provisioning_profile(team, id, None).await?;
                profiles.insert(bundle_id.clone(), p);
            }
            Ok::<_, Report>(profiles)
        })
        .await?;

    // Entitlements per bundle. A profile without our App Group means
    // widgets would silently break: refuse rather than replace a working app.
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
    if !group_ok {
        bail!(BcError::MissingAppGroup);
    }
    guard.check()?;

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

    fn bundle(dir: &std::path::Path, id: &str, widget: bool) -> PathBuf {
        let app = dir.join("BitChord.app");
        std::fs::create_dir_all(&app).unwrap();
        let mut d = Dictionary::new();
        d.insert("CFBundleIdentifier".into(), id.into());
        d.insert("CFBundleName".into(), "BitChord".into());
        plist::to_file_xml(app.join("Info.plist"), &d).unwrap();
        if widget {
            let w = app.join(WIDGET_DIR);
            std::fs::create_dir_all(&w).unwrap();
            let mut d = Dictionary::new();
            d.insert("CFBundleIdentifier".into(), format!("{id}.widget").into());
            plist::to_file_xml(w.join("Info.plist"), &d).unwrap();
        }
        app
    }

    #[test]
    fn bundle_policy() {
        let d = tempfile::tempdir().unwrap();
        let ok = Application::new(bundle(&d.path().join("a"), "app.bitchord.BitChord", true)).unwrap();
        assert!(validate_bundle(&ok, &SignPolicy::ipa()).is_ok());
        assert!(validate_bundle(&ok, &SignPolicy::running("app.bitchord.BitChord.team")).is_err());
        let other = Application::new(bundle(&d.path().join("b"), "com.evil.App", true)).unwrap();
        assert!(validate_bundle(&other, &SignPolicy::ipa()).is_err());
        let no_widget = Application::new(bundle(&d.path().join("c"), "app.bitchord.BitChord", false)).unwrap();
        let e = validate_bundle(&no_widget, &SignPolicy::ipa()).unwrap_err();
        assert!(matches!(crate::errors::facts(&e).own, Some(BcError::WrongIpa(_))));
        let resigned = Application::new(bundle(&d.path().join("e"), "app.bitchord.BitChord.team", true)).unwrap();
        assert!(validate_bundle(&resigned, &SignPolicy::running("app.bitchord.BitChord.team")).is_ok());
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
