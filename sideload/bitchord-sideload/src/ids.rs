//! Bundle / App Group identifiers derived from the signing team
//! (docs/self-sign/CONTRACT.md "Signing rules").

/// Bundle ID the IPA ships with (project.yml `BITCHORD_BUNDLE_ID`).
pub const BASE_BUNDLE_ID: &str = "app.bitchord.BitChord";
/// BGTask identifier the iOS app schedules its self refresh under.
pub const SELF_REFRESH_TASK: &str = "app.bitchord.self-refresh";
/// Machine name of the development certificate. The Mac setup and the iOS
/// refresh must use the same one so the phone finds (and reuses) the cert.
pub const CERT_MACHINE_NAME: &str = "BitChord";
/// Folder inside the app's Documents that holds the self-sign material.
pub const SELF_SIGN_DIR: &str = "SelfSign";

/// `app.bitchord.BitChord.<teamid lowercase>`
pub fn app_bundle_id(team_id: &str) -> String {
    format!("{BASE_BUNDLE_ID}.{}", team_id.trim().to_lowercase())
}

/// `<app bundle id>.widget`
pub fn widget_bundle_id(team_id: &str) -> String {
    format!("{}.widget", app_bundle_id(team_id))
}

/// `group.app.bitchord.BitChord.<teamid lowercase>`
pub fn app_group_id(team_id: &str) -> String {
    format!("group.{}", app_bundle_id(team_id))
}

/// Maps a nested bundle's identifier from the bundle's current main ID to
/// the new main ID (`<old main>.widget` -> `<new main>.widget`). Idempotent:
/// re-signing an already re-signed bundle (the iOS self refresh) maps
/// `<new main>.widget` to itself. `None` when the extension isn't nested
/// under the main identifier (installd would reject such a bundle).
pub fn map_nested_bundle_id(old_main: &str, nested: &str, new_main: &str) -> Option<String> {
    let suffix = nested.strip_prefix(old_main)?;
    if !suffix.starts_with('.') || suffix.len() < 2 {
        return None;
    }
    Some(format!("{new_main}{suffix}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_from_team() {
        assert_eq!(app_bundle_id("ABCDE12345"), "app.bitchord.BitChord.abcde12345");
        assert_eq!(widget_bundle_id("ABCDE12345"), "app.bitchord.BitChord.abcde12345.widget");
        assert_eq!(app_group_id(" ABCDE12345 "), "group.app.bitchord.BitChord.abcde12345");
    }

    #[test]
    fn nested_mapping() {
        let new_main = app_bundle_id("TEAM123456");
        assert_eq!(
            map_nested_bundle_id(BASE_BUNDLE_ID, "app.bitchord.BitChord.widget", &new_main).unwrap(),
            "app.bitchord.BitChord.team123456.widget"
        );
        // Idempotent on an already re-signed bundle.
        assert_eq!(
            map_nested_bundle_id(&new_main, &format!("{new_main}.widget"), &new_main).unwrap(),
            format!("{new_main}.widget")
        );
        assert!(map_nested_bundle_id(BASE_BUNDLE_ID, "com.other.widget", &new_main).is_none());
        assert!(map_nested_bundle_id(BASE_BUNDLE_ID, "app.bitchord.BitChordX", &new_main).is_none());
        assert!(map_nested_bundle_id(BASE_BUNDLE_ID, BASE_BUNDLE_ID, &new_main).is_none());
    }
}
