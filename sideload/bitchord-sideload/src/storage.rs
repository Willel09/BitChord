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
    /// Missing file = empty store. An unreadable file is an error; a corrupt
    /// one is moved aside to `<name>.corrupt` and the store starts empty.
    pub fn open(path: impl AsRef<Path>) -> Result<Self, Report> {
        let path = path.as_ref().to_path_buf();
        let map = match std::fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice(&bytes) {
                Ok(m) => m,
                Err(e) => {
                    tracing::warn!("storage {} is corrupt ({e}); starting fresh", path.display());
                    let _ = std::fs::rename(&path, path.with_extension("corrupt"));
                    BTreeMap::new()
                }
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
            Err(e) => return Err(report!("Could not read {}: {e}", path.display()).into_dynamic()),
        };
        Ok(Self { path, map: Mutex::new(map) })
    }

    fn flush(&self, map: &BTreeMap<String, String>) -> Result<(), Report> {
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir).context("Failed to create storage directory")?;
        }
        let tmp = self.path.with_extension(format!("tmp{}", std::process::id()));
        let result = (|| -> std::io::Result<()> {
            use std::io::Write;
            let mut opts = std::fs::OpenOptions::new();
            opts.write(true).create(true).truncate(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            let mut f = opts.open(&tmp)?;
            f.write_all(&serde_json::to_vec(map)?)?;
            f.sync_all()?;
            drop(f);
            std::fs::rename(&tmp, &self.path)
        })();
        if let Err(e) = result {
            let _ = std::fs::remove_file(&tmp);
            return Err(report!("Failed to save {}: {e}", self.path.display()).into_dynamic());
        }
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
        let s = JsonFileStorage::open(&p).unwrap();
        s.store("a", "1").unwrap();
        s.store_data("b", &[1, 2, 3]).unwrap();
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        }
        assert_eq!(std::fs::read_dir(p.parent().unwrap()).unwrap().count(), 1, "no temp files left");
        let s2 = JsonFileStorage::open(&p).unwrap();
        assert_eq!(s2.retrieve("a").unwrap().as_deref(), Some("1"));
        assert_eq!(s2.retrieve_data("b").unwrap(), Some(vec![1, 2, 3]));
        assert!(s2.delete("a").unwrap());
        assert!(!s2.delete("a").unwrap());
        assert_eq!(JsonFileStorage::open(&p).unwrap().retrieve("a").unwrap(), None);

        std::fs::write(&p, b"not json").unwrap();
        let s3 = JsonFileStorage::open(&p).unwrap();
        assert_eq!(s3.retrieve("b").unwrap(), None);
        assert!(p.with_extension("corrupt").exists());

        // Unwritable target dir: error, no temp file left behind.
        let ro = dir.path().join("ro");
        std::fs::create_dir(&ro).unwrap();
        let s4 = JsonFileStorage::open(ro.join("x.json")).unwrap();
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&ro, std::fs::Permissions::from_mode(0o500)).unwrap();
        }
        assert!(s4.store("k", "v").is_err());
        assert_eq!(std::fs::read_dir(&ro).unwrap().count(), 0);
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&ro, std::fs::Permissions::from_mode(0o700)).unwrap();
        }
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
