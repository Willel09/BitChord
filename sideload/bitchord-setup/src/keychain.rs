//! Remembered Apple ID in the macOS Keychain (service `app.bitchord.iphone-setup`).

use serde::{Deserialize, Serialize};

pub const SERVICE: &str = "app.bitchord.iphone-setup";
const ACCOUNT: &str = "apple-id";

#[derive(Clone, Serialize, Deserialize)]
pub struct Credentials {
    pub apple_id: String,
    pub password: String,
}

impl std::fmt::Debug for Credentials {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Credentials").field("apple_id", &"<redacted>").finish()
    }
}

#[cfg(target_os = "macos")]
pub fn load() -> Option<Credentials> {
    let bytes = security_framework::passwords::get_generic_password(SERVICE, ACCOUNT).ok()?;
    serde_json::from_slice(&bytes).ok()
}

#[cfg(target_os = "macos")]
pub fn save(c: &Credentials) -> bool {
    let bytes = serde_json::to_vec(c).unwrap_or_default();
    security_framework::passwords::set_generic_password(SERVICE, ACCOUNT, &bytes).is_ok()
}

#[cfg(target_os = "macos")]
pub fn forget() -> bool {
    security_framework::passwords::delete_generic_password(SERVICE, ACCOUNT).is_ok()
}

#[cfg(not(target_os = "macos"))]
pub fn load() -> Option<Credentials> {
    None
}
#[cfg(not(target_os = "macos"))]
pub fn save(_: &Credentials) -> bool {
    false
}
#[cfg(not(target_os = "macos"))]
pub fn forget() -> bool {
    false
}
