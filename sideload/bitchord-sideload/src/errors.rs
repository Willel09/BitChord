//! Maps isideload / idevice / GrandSlam failures to the contract's error
//! codes plus a human sentence (wording modelled on kernl's setup).

use rootcause::prelude::*;

use crate::protocol::ErrorCode;

/// BitChord's own failure contexts (attached with `bail!`).
#[derive(Debug, Clone, thiserror::Error)]
pub enum BcError {
    #[error("No iPhone found")]
    NoDevice,
    #[error("The iPhone doesn't trust this computer")]
    Untrusted,
    #[error("Not enough available App IDs")]
    AppIdLimit,
    #[error("Apple ID sign-in was cancelled")]
    Cancelled,
    #[error("Two-factor code required")]
    TwoFactorRequired,
    #[error("Too many certificates; nothing was revoked")]
    NothingRevoked,
    #[error("iPhone not reachable")]
    NotReachable,
    #[error("Timed out while {0}")]
    Timeout(String),
    #[error("Several iPhones are connected")]
    ChooseDevice,
    #[error("No saved password for this Apple ID")]
    NeedCredentials,
    #[error("No App Group in the provisioning profile")]
    MissingAppGroup,
    #[error("Not a BitChord IPA: {0}")]
    WrongIpa(String),
    #[error("{0}")]
    Message(String),
}

pub const MSG_WRONG_PASSWORD: &str = "Wrong Apple ID email or password. Check both and try again.";
pub const MSG_LOCKED: &str = "Your Apple ID is locked. Unlock it at iforgot.apple.com, then try again.";
pub const MSG_2FA_WRONG: &str = "That two-factor code was wrong or expired. Try again.";
pub const MSG_APP_LIMIT: &str = "Free Apple IDs can only have 3 sideloaded apps on a phone at once, and this iPhone already has 3. Delete one you don't need (long-press its icon, then Remove App), then try again.";
pub const MSG_APP_ID_LIMIT: &str = "Your Apple ID hit Apple's limit of 10 new App IDs per 7 days. Wait a few days (or use another Apple ID), then try again.";
pub const MSG_NO_DEVICE: &str = "No iPhone found. Plug it into this Mac with a cable and unlock it.";
pub const MSG_UNTRUSTED: &str = "Unlock your iPhone and tap Trust when asked whether to trust this computer, enter your passcode, then try again.";
pub const MSG_DEV_MODE: &str = "Developer Mode is off. On the iPhone: Settings, Privacy & Security, Developer Mode, On (the iPhone restarts), then try again.";
pub const MSG_ANISETTE: &str = "Couldn't reach the sign-in helper server. Check your internet, turn off any VPN or ad blocker (like NextDNS or AdGuard), or switch between Wi-Fi and mobile data, then try again.";
pub const MSG_NETWORK: &str = "Couldn't reach Apple. Check your internet connection and try again.";
pub const MSG_APPLE_BUSY: &str = "Apple's sign-in server is busy or has paused sign-ins for this Apple ID for a while. Wait 30-60 minutes, then try once more. Also check you can sign in at account.apple.com.";
pub const MSG_CERT_INVALID: &str = "The iPhone says the signing certificate isn't valid. On the iPhone, turn on Settings, General, Date & Time, Set Automatically, make sure it's online, then try again.";
pub const MSG_CANCELLED: &str = "Apple ID sign-in was cancelled.";
pub const MSG_NOTHING_REVOKED: &str = "Nothing was revoked, so BitChord wasn't installed. Your Apple ID still has the maximum number of development certificates.";
pub const MSG_NOT_REACHABLE: &str = "Couldn't reach the iPhone. Make sure WireGuard (or LocalDevVPN) is switched on.";
pub const MSG_CHOOSE_DEVICE: &str = "Several iPhones are connected. Choose the one to set up.";
pub const MSG_MISSING_GROUP: &str = "Apple didn't add the App Group to BitChord's provisioning profile, so widgets wouldn't work. Nothing was installed; try again in a few minutes.";
pub const MSG_2FA_REQUIRED: &str = "Apple wants a two-factor code. Open BitChord to enter it.";

/// Facts pulled out of a report chain.
#[derive(Debug, Default, Clone)]
pub struct ErrorFacts {
    pub auth_code: Option<i64>,
    pub dev_code: Option<i64>,
    pub own: Option<BcError>,
    pub text: String,
}

pub fn facts(report: &Report) -> ErrorFacts {
    let mut f = ErrorFacts {
        text: format!("{report}"),
        ..Default::default()
    };
    for node in report.iter_reports() {
        if let Some(e) = node.downcast_current_context::<isideload::SideloadError>() {
            match e {
                isideload::SideloadError::AuthWithMessage(c, _) => f.auth_code = f.auth_code.or(Some(*c)),
                isideload::SideloadError::DeveloperError(c, _) => f.dev_code = f.dev_code.or(Some(*c)),
                _ => {}
            }
        }
        if let Some(e) = node.downcast_current_context::<BcError>() {
            f.own = f.own.clone().or(Some(e.clone()));
        }
    }
    f
}

pub fn classify(report: &Report) -> (ErrorCode, String) {
    classify_facts(&facts(report))
}

pub fn classify_facts(f: &ErrorFacts) -> (ErrorCode, String) {
    use ErrorCode::*;
    let ok = |c: ErrorCode, m: &str| (c, m.to_string());

    if let Some(own) = &f.own {
        return match own {
            BcError::NoDevice => ok(NoDevice, MSG_NO_DEVICE),
            BcError::Untrusted => ok(Untrusted, MSG_UNTRUSTED),
            BcError::AppIdLimit => ok(AppIdLimit, MSG_APP_ID_LIMIT),
            BcError::Cancelled => ok(Other, MSG_CANCELLED),
            BcError::TwoFactorRequired => ok(TwoFactorWrong, MSG_2FA_REQUIRED),
            BcError::NothingRevoked => ok(Other, MSG_NOTHING_REVOKED),
            BcError::NotReachable => ok(NoDevice, MSG_NOT_REACHABLE),
            BcError::Timeout(what) => (Network, format!("Timed out while {what}. Check the connection and try again.")),
            BcError::ChooseDevice => ok(ChooseDevice, MSG_CHOOSE_DEVICE),
            BcError::NeedCredentials => ok(NeedCredentials, "Enter the password for this Apple ID (none is saved on this Mac for it)."),
            BcError::MissingAppGroup => ok(Other, MSG_MISSING_GROUP),
            BcError::WrongIpa(why) => (Other, format!("This file isn't the BitChord app ({why}). Download BitChord again.")),
            BcError::Message(m) => (Other, m.clone()),
        };
    }

    let t = f.text.to_lowercase();
    match f.auth_code {
        Some(-22406) | Some(-20101) => return ok(WrongPassword, MSG_WRONG_PASSWORD),
        Some(-20209) | Some(-20283) | Some(-20751) => return ok(Locked, MSG_LOCKED),
        Some(-21669) | Some(-21545) => return ok(TwoFactorWrong, MSG_2FA_WRONG),
        Some(-45061) => return ok(Anisette, MSG_ANISETTE),
        _ => {}
    }
    if t.contains("enter the correct password") || t.contains("entered incorrectly") {
        return ok(WrongPassword, MSG_WRONG_PASSWORD);
    }
    if t.contains("account is locked") || t.contains("has been locked") {
        return ok(Locked, MSG_LOCKED);
    }
    if t.contains("incorrect verification code") || t.contains("2fa rejected") || t.contains("security code") && t.contains("incorrect") {
        return ok(TwoFactorWrong, MSG_2FA_WRONG);
    }
    if t.contains("no 2fa code provided") || t.contains("no 2fa method selected") {
        return ok(Other, MSG_CANCELLED);
    }
    if t.contains("maximum number of installed apps") || t.contains("0xe800802b") {
        return ok(AppLimit, MSG_APP_LIMIT);
    }
    if t.contains("not enough available app ids") || t.contains("maximum app id") || t.contains("app id limit") {
        return ok(AppIdLimit, MSG_APP_ID_LIMIT);
    }
    if t.contains("developer mode is not enabled") {
        return ok(DeveloperModeOff, MSG_DEV_MODE);
    }
    if t.contains("0xe8008018") || t.contains("no longer valid") || t.contains("0xe8008015") {
        return ok(Other, MSG_CERT_INVALID);
    }
    if t.contains("user denied pairing")
        || t.contains("pairing trust dialog")
        || t.contains("invalidhostid")
        || t.contains("invalid host id")
        || t.contains("passwordprotected")
        || t.contains("device is locked")
        || t.contains("device locked")
    {
        return ok(Untrusted, MSG_UNTRUSTED);
    }
    if t.contains("anisette") || t.contains("provisioning socket") || t.contains("/v3/client_info") {
        return ok(Anisette, MSG_ANISETTE);
    }
    if t.contains("503") || t.contains("temporarily unavailable") || t.contains("429 too many") {
        return ok(Network, MSG_APPLE_BUSY);
    }
    if t.contains("error sending request")
        || t.contains("dns error")
        || t.contains("connection refused")
        || t.contains("timed out")
        || t.contains("network unreachable")
        || t.contains("network is unreachable")
        || t.contains("failed to fetch url bag")
        || t.contains("grandslam")
    {
        return ok(Network, MSG_NETWORK);
    }
    (Other, summary(&f.text))
}

/// "Outer context: root cause" from a rootcause report's Display text
/// (bullet lines; source locations dropped).
pub fn summary(text: &str) -> String {
    let bullets: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter_map(|l| l.strip_prefix('●'))
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    match bullets.as_slice() {
        [] => text
            .lines()
            .map(str::trim)
            .find(|l| !l.is_empty())
            .unwrap_or("Something went wrong")
            .to_string(),
        [one] => one.to_string(),
        [first, .., last] => format!("{first}: {last}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(auth: Option<i64>, text: &str) -> ErrorCode {
        classify_facts(&ErrorFacts { auth_code: auth, text: text.into(), ..Default::default() }).0
    }

    #[test]
    fn codes() {
        assert_eq!(c(Some(-22406), "Auth error"), ErrorCode::WrongPassword);
        assert_eq!(c(None, "Your Apple ID or password was entered incorrectly."), ErrorCode::WrongPassword);
        assert_eq!(c(Some(-20209), ""), ErrorCode::Locked);
        assert_eq!(c(None, "This Apple ID account is locked"), ErrorCode::Locked);
        assert_eq!(c(Some(-21669), ""), ErrorCode::TwoFactorWrong);
        assert_eq!(c(None, "Failed to install app on device: Application verification failed: This device has reached the maximum number of installed apps using a free developer profile"), ErrorCode::AppLimit);
        assert_eq!(c(None, "Not enough available app IDs. 2 are required"), ErrorCode::AppIdLimit);
        assert_eq!(c(None, "Timed out connecting to provisioning socket. Try a different anisette server."), ErrorCode::Anisette);
        assert_eq!(c(None, "error sending request for url (https://gsa.apple.com)"), ErrorCode::Network);
        assert_eq!(c(None, "Developer mode is not enabled"), ErrorCode::DeveloperModeOff);
        assert_eq!(c(None, "user denied pairing trust"), ErrorCode::Untrusted);
        let (code, msg) = classify_facts(&ErrorFacts { text: "weird failure\nat foo.rs".into(), ..Default::default() });
        assert_eq!(code, ErrorCode::Other);
        assert_eq!(msg, "weird failure");
        let r: Report = report!("Could not read the pairing file: io").context("Outer").into_dynamic();
        assert_eq!(classify(&r).1, "Outer: Could not read the pairing file: io");
        let r: Report = report!("Only cause").into_dynamic();
        assert_eq!(classify(&r).1, "Only cause");
        let (code, _) = classify_facts(&ErrorFacts { own: Some(BcError::NoDevice), text: "wrong password".into(), ..Default::default() });
        assert_eq!(code, ErrorCode::NoDevice);
    }

    #[test]
    fn report_chain_downcast() {
        let r: Report = report!(isideload::SideloadError::AuthWithMessage(-22406, "x".into()))
            .context("Failed to log in to Apple ID")
            .into_dynamic();
        assert_eq!(classify(&r).0, ErrorCode::WrongPassword);
        let r: Report = report!(BcError::AppIdLimit).into_dynamic();
        assert_eq!(classify(&r).0, ErrorCode::AppIdLimit);
    }
}
