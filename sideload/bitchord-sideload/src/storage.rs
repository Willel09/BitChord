//! `SideloadingStorage` backends: a JSON file (iOS app Documents) and a
//! shareable wrapper so anisette state and the signing key live in one store.

use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use sha2::{Digest, Sha256};

/// Storage key isideload uses for the certificate private key of an Apple ID.
pub fn private_key_storage_key(apple_email: &str) -> String {
    format!("{}/key", hex::encode(Sha256::digest(apple_email.as_bytes())))
}

/// Key/value storage persisted as a 0600 JSON file.
pub struct JsonFileStorage {
    path: PathBuf,
    map: Mutex<BTreeMap<String, String>>,
}

impl JsonFileStorage {
    pub fn open(path: impl AsRef<Path>) -> Self {
        let path = path.as_ref().to_path_buf();
        let map = std::fs::read(&path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        Self { path, map: Mutex::new(map) }
    }

    fn flush(&self, map: &BTreeMap<String, String>) -> Result<(), Report> {
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir).context("Failed to create storage directory")?;
        }
        let tmp = self.path.with_extension("tmp");
        std::fs::write(&tmp, serde_json::to_vec(map)?).context("Failed to write storage")?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600));
        }
        std::fs::rename(&tmp, &self.path).context("Failed to replace storage")?;
        Ok(())
    }
}

impl SideloadingStorage for JsonFileStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        let mut m = self.map.lock().unwrap_or_else(|p| p.into_inner());
        m.insert(key.into(), value.into());
        self.flush(&m)
    }
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        Ok(self.map.lock().unwrap_or_else(|p| p.into_inner()).get(key).cloned())
    }
    fn delete(&self, key: &str) -> Result<bool, Report> {
        let mut m = self.map.lock().unwrap_or_else(|p| p.into_inner());
        let had = m.remove(key).is_some();
        if had {
            self.flush(&m)?;
        }
        Ok(had)
    }
}

/// Lets one store back both the anisette provider (which wants a `Box`) and
/// certificate retrieval (which wants a `&dyn`).
#[derive(Clone)]
pub struct SharedStorage(pub Arc<dyn SideloadingStorage>);

impl SideloadingStorage for SharedStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        self.0.store(key, value)
    }
    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        self.0.retrieve(key)
    }
    fn delete(&self, key: &str) -> Result<bool, Report> {
        self.0.delete(key)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_storage_roundtrip() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("sub/state.json");
        let s = JsonFileStorage::open(&p);
        s.store("a", "1").unwrap();
        s.store_data("b", &[1, 2, 3]).unwrap();
        let s2 = JsonFileStorage::open(&p);
        assert_eq!(s2.retrieve("a").unwrap().as_deref(), Some("1"));
        assert_eq!(s2.retrieve_data("b").unwrap(), Some(vec![1, 2, 3]));
        assert!(s2.delete("a").unwrap());
        assert!(!s2.delete("a").unwrap());
        assert_eq!(JsonFileStorage::open(&p).retrieve("a").unwrap(), None);
    }

    #[test]
    fn key_name_matches_isideload() {
        // isideload: format!("{}/key", hex(sha256(email)))
        assert_eq!(
            private_key_storage_key("a@b.c"),
            format!("{}/key", hex::encode(Sha256::digest(b"a@b.c")))
        );
    }
}
