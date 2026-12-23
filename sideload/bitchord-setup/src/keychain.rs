//! Remembered Apple ID in the macOS Keychain: one generic password item,
//! service `app.bitchord.iphone-setup`, account = the Apple ID (email),
//! data = JSON `{apple_id, password}`.

use serde::{Deserialize, Serialize};

pub const SERVICE: &str = "app.bitchord.iphone-setup";
/// Account name used by early builds; cleaned up by `forget`/`save`.
const LEGACY_ACCOUNT: &str = "apple-id";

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

/// Apple IDs compare case-insensitively, ignoring surrounding spaces.
pub fn same_account(a: &str, b: &str) -> bool {
    a.trim().eq_ignore_ascii_case(b.trim())
}

#[cfg(target_os = "macos")]
mod imp {
    use super::*;
    use security_framework::{
        item::{ItemClass, ItemSearchOptions, Limit},
        passwords,
    };
    use security_framework_sys::base::errSecItemNotFound;

    fn accounts() -> Vec<String> {
        let Ok(results) = ItemSearchOptions::new()
            .class(ItemClass::generic_password())
            .service(SERVICE)
            .load_attributes(true)
            .limit(Limit::All)
            .search()
        else {
            return vec![];
        };
        results
            .iter()
            .filter_map(|r| r.simplify_dict())
            .filter_map(|d| d.get("acct").cloned())
            .collect()
    }

    /// The remembered Apple ID (not the password), if any.
    pub fn saved_account() -> Option<String> {
        accounts().into_iter().find(|a| a != LEGACY_ACCOUNT && !a.is_empty())
    }

    /// Saved credentials for exactly this Apple ID.
    pub fn load(apple_id: &str) -> Option<Credentials> {
        let account = saved_account().filter(|a| same_account(a, apple_id))?;
        let bytes = passwords::get_generic_password(SERVICE, &account).ok()?;
        let c: Credentials = serde_json::from_slice(&bytes).ok()?;
        same_account(&c.apple_id, apple_id).then_some(c)
    }

    pub fn save(c: &Credentials) -> Result<(), String> {
        let account = c.apple_id.trim();
        // Only one remembered Apple ID.
        for a in accounts() {
            if a != account {
                delete(&a)?;
            }
        }
        let bytes = serde_json::to_vec(c).map_err(|e| e.to_string())?;
        passwords::set_generic_password(SERVICE, account, &bytes).map_err(|e| e.to_string())
    }

    fn delete(account: &str) -> Result<(), String> {
        match passwords::delete_generic_password(SERVICE, account) {
            Ok(()) => Ok(()),
            Err(e) if e.code() == errSecItemNotFound => Ok(()),
            Err(e) => Err(e.to_string()),
        }
    }

    /// Removes every BitChord Setup item (including the legacy one).
    pub fn forget() -> Result<(), String> {
        let mut all = accounts();
        all.push(LEGACY_ACCOUNT.into());
        for a in all {
            delete(&a)?;
        }
        Ok(())
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use super::*;
    pub fn saved_account() -> Option<String> {
        None
    }
    pub fn load(_: &str) -> Option<Credentials> {
        None
    }
    pub fn save(_: &Credentials) -> Result<(), String> {
        Err("no Keychain on this platform".into())
    }
    pub fn forget() -> Result<(), String> {
        Ok(())
    }
}

pub use imp::*;

#[cfg(test)]
mod tests {
    #[test]
    fn account_match() {
        assert!(super::same_account(" A@B.com", "a@b.COM "));
        assert!(!super::same_account("a@b.com", "c@b.com"));
    }
}
