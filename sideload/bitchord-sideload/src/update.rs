//! On-device self-update: verify and unpack a downloaded BitChord IPA so
//! `refresh_self` can sign it (same team / bundle IDs / App Group as the
//! running install) instead of the running bundle.

use std::{
    cmp::Ordering,
    io::Read,
    path::{Path, PathBuf},
};

use plist::{Dictionary, Value};
use rootcause::prelude::*;

use crate::{errors::BcError, ids, signer::WIDGET_DIR};

/// Refuse archives that would unpack to more than this.
const MAX_UNPACKED: u64 = 3 * 1024 * 1024 * 1024;

/// Prefix of the `Other` message when the IPA isn't newer than the running app.
pub const NOT_NEWER: &str = "not newer";

pub fn sha256_file(path: &Path) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    let mut f = std::fs::File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 16];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(hex::encode(h.finalize()))
}

/// Dotted numeric comparison ("1.10" > "1.9"; missing parts are 0;
/// non-numeric parts compare as text).
pub fn compare_versions(a: &str, b: &str) -> Ordering {
    let pa: Vec<&str> = a.trim().split('.').collect();
    let pb: Vec<&str> = b.trim().split('.').collect();
    for i in 0..pa.len().max(pb.len()) {
        let x = pa.get(i).copied().unwrap_or("0");
        let y = pb.get(i).copied().unwrap_or("0");
        let o = match (x.parse::<u64>(), y.parse::<u64>()) {
            (Ok(x), Ok(y)) => x.cmp(&y),
            _ => x.cmp(y),
        };
        if o != Ordering::Equal {
            return o;
        }
    }
    Ordering::Equal
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Version {
    pub short: String,
    pub build: String,
}

impl Version {
    pub fn of(info: &Dictionary) -> Self {
        let s = |k: &str| info.get(k).and_then(Value::as_string).unwrap_or("0").to_string();
        Self { short: s("CFBundleShortVersionString"), build: s("CFBundleVersion") }
    }

    /// Newer = higher CFBundleVersion; equal builds fall back to the
    /// marketing version.
    pub fn is_newer_than(&self, other: &Version) -> bool {
        match compare_versions(&self.build, &other.build) {
            Ordering::Greater => true,
            Ordering::Less => false,
            Ordering::Equal => compare_versions(&self.short, &other.short) == Ordering::Greater,
        }
    }
}

fn read_info(app: &Path) -> Result<Dictionary, Report> {
    plist::from_file(app.join("Info.plist"))
        .map_err(|e| report!(BcError::WrongIpa(format!("unreadable Info.plist: {e}"))).into_dynamic())
}

/// Verifies `ipa` (SHA-256, BitChord bundle ID before rewriting, widget
/// extension, strictly newer than `running_app`) and unpacks it under
/// `work`. Returns the unpacked `.app` directory, ready for
/// `signer::prepare_and_sign` with `SignPolicy::ipa()`.
pub fn prepare_update(ipa: &Path, expected_sha256: &str, running_app: &Path, work: &Path) -> Result<PathBuf, Report> {
    let expected = expected_sha256.trim();
    if expected.len() != 64 || !expected.chars().all(|c| c.is_ascii_hexdigit()) {
        bail!(BcError::Message("The update has no valid SHA-256 checksum, so it wasn't installed.".into()));
    }
    let actual = sha256_file(ipa)
        .map_err(|e| report!(BcError::Message(format!("Could not read the downloaded update: {e}"))))?;
    if !actual.eq_ignore_ascii_case(expected) {
        bail!(BcError::Message("The downloaded update is damaged (SHA-256 mismatch); download it again.".into()));
    }

    let file = std::fs::File::open(ipa).map_err(|e| report!("Could not open the update: {e}"))?;
    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| report!(BcError::WrongIpa(format!("not an IPA archive: {e}"))))?;
    let mut total: u64 = 0;
    for i in 0..archive.len() {
        let entry = archive.by_index_raw(i).map_err(|e| report!(BcError::WrongIpa(format!("{e}"))))?;
        total = total.saturating_add(entry.size());
    }
    if total > MAX_UNPACKED {
        bail!(BcError::WrongIpa("the archive is too large".into()));
    }
    let _ = std::fs::remove_dir_all(work);
    std::fs::create_dir_all(work).map_err(|e| report!("Could not prepare the update folder: {e}"))?;
    // zip's extract rejects entries escaping `work` (absolute or `..`).
    archive
        .extract(work)
        .map_err(|e| report!(BcError::WrongIpa(format!("could not unpack it: {e}"))))?;

    let payload = work.join("Payload");
    let apps: Vec<PathBuf> = std::fs::read_dir(&payload)
        .map_err(|_| report!(BcError::WrongIpa("no Payload folder".into())))?
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| p.is_dir() && p.extension().is_some_and(|x| x == "app"))
        .collect();
    let [app] = apps.as_slice() else {
        bail!(BcError::WrongIpa("expected exactly one app in Payload".into()));
    };

    let info = read_info(app)?;
    let id = info.get("CFBundleIdentifier").and_then(Value::as_string).unwrap_or_default();
    if id != ids::BASE_BUNDLE_ID {
        bail!(BcError::WrongIpa(format!("bundle ID {id}")));
    }
    if !app.join(WIDGET_DIR).join("Info.plist").is_file() {
        bail!(BcError::WrongIpa("no BitChordWidget extension".into()));
    }

    let new = Version::of(&info);
    let running = Version::of(&read_info(running_app)?);
    if !new.is_newer_than(&running) {
        bail!(BcError::Message(format!(
            "{NOT_NEWER}: the update ({} build {}) isn't newer than the installed BitChord ({} build {})",
            new.short, new.build, running.short, running.build
        )));
    }
    Ok(app.clone())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn info(id: &str, short: &str, build: &str) -> Vec<u8> {
        let mut d = Dictionary::new();
        d.insert("CFBundleIdentifier".into(), id.into());
        d.insert("CFBundleShortVersionString".into(), short.into());
        d.insert("CFBundleVersion".into(), build.into());
        let mut v = Vec::new();
        plist::to_writer_xml(&mut v, &d).unwrap();
        v
    }

    fn make_ipa(path: &Path, id: &str, short: &str, build: &str, widget: bool) -> String {
        let f = std::fs::File::create(path).unwrap();
        let mut z = zip::ZipWriter::new(f);
        let o = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        z.add_directory("Payload/BitChord.app/", o).unwrap();
        z.start_file("Payload/BitChord.app/Info.plist", o).unwrap();
        z.write_all(&info(id, short, build)).unwrap();
        if widget {
            z.start_file("Payload/BitChord.app/PlugIns/BitChordWidget.appex/Info.plist", o).unwrap();
            z.write_all(&info(&format!("{id}.widget"), short, build)).unwrap();
        }
        z.finish().unwrap();
        sha256_file(path).unwrap()
    }

    fn running(dir: &Path, short: &str, build: &str) -> PathBuf {
        let app = dir.join("Running.app");
        std::fs::create_dir_all(&app).unwrap();
        std::fs::write(app.join("Info.plist"), info("app.bitchord.BitChord.abcde12345", short, build)).unwrap();
        app
    }

    fn msg(r: Result<PathBuf, Report>) -> String {
        crate::errors::classify(&r.unwrap_err()).1
    }

    #[test]
    fn accepts_newer_bitchord() {
        let d = tempfile::tempdir().unwrap();
        let ipa = d.path().join("u.ipa");
        let sha = make_ipa(&ipa, "app.bitchord.BitChord", "1.2.6", "26", true);
        let run = running(d.path(), "1.2.5", "25");
        let app = prepare_update(&ipa, &sha.to_uppercase(), &run, &d.path().join("w")).unwrap();
        assert!(app.ends_with("Payload/BitChord.app"));
        assert!(app.join(WIDGET_DIR).join("Info.plist").is_file());
    }

    #[test]
    fn hash_mismatch() {
        let d = tempfile::tempdir().unwrap();
        let ipa = d.path().join("u.ipa");
        make_ipa(&ipa, "app.bitchord.BitChord", "1.2.6", "26", true);
        let run = running(d.path(), "1.2.5", "25");
        let m = msg(prepare_update(&ipa, &"0".repeat(64), &run, &d.path().join("w")));
        assert!(m.contains("SHA-256 mismatch"), "{m}");
        let m = msg(prepare_update(&ipa, "", &run, &d.path().join("w")));
        assert!(m.contains("SHA-256"), "{m}");
        assert!(!d.path().join("w").exists(), "nothing unpacked before the hash check");
    }

    #[test]
    fn wrong_bundle() {
        let d = tempfile::tempdir().unwrap();
        let ipa = d.path().join("u.ipa");
        let sha = make_ipa(&ipa, "com.evil.App", "9.0", "900", true);
        let run = running(d.path(), "1.2.5", "25");
        assert!(msg(prepare_update(&ipa, &sha, &run, &d.path().join("w"))).contains("bundle ID com.evil.App"));
        // An already re-signed ID isn't a release IPA either.
        let sha = make_ipa(&ipa, "app.bitchord.BitChord.abcde12345", "9.0", "900", true);
        assert!(msg(prepare_update(&ipa, &sha, &run, &d.path().join("w"))).contains("bundle ID"));
        // Not a zip at all.
        std::fs::write(&ipa, b"nope").unwrap();
        let sha = sha256_file(&ipa).unwrap();
        assert!(msg(prepare_update(&ipa, &sha, &run, &d.path().join("w"))).contains("not an IPA"));
    }

    #[test]
    fn missing_widget() {
        let d = tempfile::tempdir().unwrap();
        let ipa = d.path().join("u.ipa");
        let sha = make_ipa(&ipa, "app.bitchord.BitChord", "1.2.6", "26", false);
        let run = running(d.path(), "1.2.5", "25");
        assert!(msg(prepare_update(&ipa, &sha, &run, &d.path().join("w"))).contains("no BitChordWidget"));
    }

    #[test]
    fn not_newer() {
        let d = tempfile::tempdir().unwrap();
        let ipa = d.path().join("u.ipa");
        let run = running(d.path(), "1.2.5", "25");
        for (short, build) in [("1.2.5", "25"), ("1.2.4", "24"), ("1.3.0", "24")] {
            let sha = make_ipa(&ipa, "app.bitchord.BitChord", short, build, true);
            let m = msg(prepare_update(&ipa, &sha, &run, &d.path().join("w")));
            assert!(m.starts_with(NOT_NEWER), "{short} {build}: {m}");
        }
        let sha = make_ipa(&ipa, "app.bitchord.BitChord", "1.2.6", "25", true);
        assert!(prepare_update(&ipa, &sha, &run, &d.path().join("w")).is_ok(), "same build, newer marketing version");
    }

    #[test]
    fn versions() {
        assert_eq!(compare_versions("1.10", "1.9"), Ordering::Greater);
        assert_eq!(compare_versions("25", "25.0"), Ordering::Equal);
        assert_eq!(compare_versions("24", "25"), Ordering::Less);
    }
}
