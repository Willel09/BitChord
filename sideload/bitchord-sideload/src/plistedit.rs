//! Info.plist and entitlement rewriting (CONTRACT.md "Signing rules").
//! Pure functions on plist dictionaries so they are unit-testable and
//! idempotent (the iOS refresh re-signs an already re-signed bundle).

use plist::{Dictionary, Value};

use crate::ids::SELF_REFRESH_TASK;

pub const KEY_APP_GROUPS: &str = "com.apple.security.application-groups";
pub const KEY_BITCHORD_GROUP: &str = "BitChordAppGroup";
pub const KEY_ALT_GROUPS: &str = "ALTAppGroups";

/// Entitlements a free (personal) team can't be granted; signing with them
/// makes installd reject the app.
const FREE_TEAM_DENYLIST: &[&str] = &[
    "com.apple.developer.ubiquity-kvstore-identifier",
    "com.apple.developer.icloud-container-identifiers",
    "com.apple.developer.icloud-container-environment",
    "com.apple.developer.icloud-services",
    "com.apple.developer.ubiquity-container-identifiers",
];

/// Extra keys only the main app gets.
#[derive(Debug, Clone)]
pub struct MainAppExtras<'a> {
    pub device_udid: Option<&'a str>,
}

/// Rewrites one bundle's Info.plist: new `CFBundleIdentifier` (BGTask IDs
/// that embedded the old one follow it), `BitChordAppGroup` + `ALTAppGroups`.
/// With `main` set, also the self-refresh BGTask, `fetch`/`processing`
/// background modes, `ALTDeviceID` and `BitChordSelfSign`.
pub fn rewrite_info_plist(
    info: &mut Dictionary,
    new_bundle_id: &str,
    group_id: &str,
    main: Option<&MainAppExtras<'_>>,
) {
    let old_id = info
        .get("CFBundleIdentifier")
        .and_then(Value::as_string)
        .map(str::to_owned);

    if let (Some(old), Some(Value::Array(tasks))) =
        (old_id.as_deref(), info.get_mut("BGTaskSchedulerPermittedIdentifiers"))
        && old != new_bundle_id
    {
        for task in tasks.iter_mut() {
            if let Value::String(t) = task
                && let Some(rest) = t.strip_prefix(old)
                && (rest.is_empty() || rest.starts_with('.'))
            {
                *t = format!("{new_bundle_id}{rest}");
            }
        }
    }

    info.insert("CFBundleIdentifier".into(), Value::String(new_bundle_id.into()));
    info.insert(KEY_BITCHORD_GROUP.into(), Value::String(group_id.into()));
    info.insert(
        KEY_ALT_GROUPS.into(),
        Value::Array(vec![Value::String(group_id.into())]),
    );

    if let Some(main) = main {
        push_unique_string(info, "BGTaskSchedulerPermittedIdentifiers", SELF_REFRESH_TASK);
        push_unique_string(info, "UIBackgroundModes", "fetch");
        push_unique_string(info, "UIBackgroundModes", "processing");
        if let Some(udid) = main.device_udid {
            info.insert("ALTDeviceID".into(), Value::String(udid.into()));
        }
        info.insert("BitChordSelfSign".into(), Value::Boolean(true));
    }
}

fn push_unique_string(info: &mut Dictionary, key: &str, value: &str) {
    if !matches!(info.get(key), Some(Value::Array(_))) {
        info.insert(key.to_string(), Value::Array(Vec::new()));
    }
    if let Some(Value::Array(arr)) = info.get_mut(key)
        && !arr.iter().any(|v| v.as_string() == Some(value))
    {
        arr.push(Value::String(value.into()));
    }
}

/// Result of [`build_entitlements`].
#[derive(Debug, Clone)]
pub struct Entitlements {
    pub dict: Dictionary,
    /// False when the provisioning profile doesn't carry the App Group
    /// (registration failed); the app still installs but widgets can't share
    /// data with it.
    pub has_group: bool,
}

/// Entitlements to sign a bundle with: the provisioning profile's own
/// entitlements (the authority on what the team may use), with the App Group
/// narrowed to ours and the free-team-forbidden iCloud keys dropped.
pub fn build_entitlements(profile_entitlements: &Dictionary, group_id: &str) -> Entitlements {
    let mut dict = profile_entitlements.clone();
    for key in FREE_TEAM_DENYLIST {
        dict.remove(*key);
    }

    let allowed = match profile_entitlements.get(KEY_APP_GROUPS) {
        Some(Value::Array(groups)) => groups.iter().any(|g| match g.as_string() {
            Some(s) => s == group_id || s == "*" || glob_prefix_match(s, group_id),
            None => false,
        }),
        Some(Value::String(s)) => s == group_id || s == "*" || glob_prefix_match(s, group_id),
        _ => false,
    };

    if allowed {
        dict.insert(
            KEY_APP_GROUPS.into(),
            Value::Array(vec![Value::String(group_id.into())]),
        );
    } else {
        dict.remove(KEY_APP_GROUPS);
    }
    Entitlements { dict, has_group: allowed }
}

fn glob_prefix_match(pattern: &str, value: &str) -> bool {
    pattern
        .strip_suffix('*')
        .is_some_and(|prefix| value.starts_with(prefix))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn arr(v: &[&str]) -> Value {
        Value::Array(v.iter().map(|s| Value::String((*s).into())).collect())
    }

    fn strings(info: &Dictionary, key: &str) -> Vec<String> {
        info.get(key)
            .and_then(Value::as_array)
            .unwrap()
            .iter()
            .map(|v| v.as_string().unwrap().to_string())
            .collect()
    }

    fn sample_main() -> Dictionary {
        let mut d = Dictionary::new();
        d.insert("CFBundleIdentifier".into(), "app.bitchord.BitChord".into());
        d.insert("BitChordAppGroup".into(), "group.app.bitchord.BitChord".into());
        d.insert(
            "BGTaskSchedulerPermittedIdentifiers".into(),
            arr(&["app.bitchord.BitChord.refresh", "app.bitchord.BitChordOther"]),
        );
        d.insert("UIBackgroundModes".into(), arr(&["audio", "fetch"]));
        d
    }

    #[test]
    fn main_info_plist() {
        let mut info = sample_main();
        let id = "app.bitchord.BitChord.team123456";
        let group = "group.app.bitchord.BitChord.team123456";
        rewrite_info_plist(
            &mut info,
            id,
            group,
            Some(&MainAppExtras { device_udid: Some("00008110-AAAA") }),
        );
        assert_eq!(info.get("CFBundleIdentifier").unwrap().as_string(), Some(id));
        assert_eq!(info.get("BitChordAppGroup").unwrap().as_string(), Some(group));
        assert_eq!(strings(&info, "ALTAppGroups"), vec![group]);
        assert_eq!(
            strings(&info, "BGTaskSchedulerPermittedIdentifiers"),
            vec![
                "app.bitchord.BitChord.team123456.refresh",
                // not nested under the old id: untouched
                "app.bitchord.BitChordOther",
                "app.bitchord.self-refresh",
            ]
        );
        assert_eq!(strings(&info, "UIBackgroundModes"), vec!["audio", "fetch", "processing"]);
        assert_eq!(info.get("ALTDeviceID").unwrap().as_string(), Some("00008110-AAAA"));
        assert_eq!(info.get("BitChordSelfSign").unwrap().as_boolean(), Some(true));

        // Idempotent: the iOS refresh re-signs the already re-signed bundle.
        let before = info.clone();
        rewrite_info_plist(
            &mut info,
            id,
            group,
            Some(&MainAppExtras { device_udid: Some("00008110-AAAA") }),
        );
        assert_eq!(before, info);
    }

    #[test]
    fn main_info_plist_without_existing_arrays() {
        let mut info = Dictionary::new();
        info.insert("CFBundleIdentifier".into(), "app.bitchord.BitChord".into());
        info.insert("UIBackgroundModes".into(), "audio".into()); // wrong type gets replaced
        rewrite_info_plist(&mut info, "x.y", "group.x.y", Some(&MainAppExtras { device_udid: None }));
        assert_eq!(strings(&info, "BGTaskSchedulerPermittedIdentifiers"), vec!["app.bitchord.self-refresh"]);
        assert_eq!(strings(&info, "UIBackgroundModes"), vec!["fetch", "processing"]);
        assert!(info.get("ALTDeviceID").is_none());
    }

    #[test]
    fn widget_info_plist() {
        let mut info = Dictionary::new();
        info.insert("CFBundleIdentifier".into(), "app.bitchord.BitChord.widget".into());
        rewrite_info_plist(&mut info, "a.b.widget", "group.a.b", None);
        assert_eq!(info.get("CFBundleIdentifier").unwrap().as_string(), Some("a.b.widget"));
        assert_eq!(info.get("BitChordAppGroup").unwrap().as_string(), Some("group.a.b"));
        assert_eq!(strings(&info, "ALTAppGroups"), vec!["group.a.b"]);
        assert!(info.get("BitChordSelfSign").is_none());
        assert!(info.get("UIBackgroundModes").is_none());
    }

    fn profile_ents(groups: Option<Value>) -> Dictionary {
        let mut d = Dictionary::new();
        d.insert("application-identifier".into(), "TEAM.app.bitchord.BitChord.team".into());
        d.insert("com.apple.developer.team-identifier".into(), "TEAM".into());
        d.insert("get-task-allow".into(), true.into());
        d.insert("keychain-access-groups".into(), arr(&["TEAM.*"]));
        d.insert(
            "com.apple.developer.ubiquity-kvstore-identifier".into(),
            "TEAM.app.bitchord.BitChord".into(),
        );
        if let Some(g) = groups {
            d.insert(KEY_APP_GROUPS.into(), g);
        }
        d
    }

    #[test]
    fn entitlements_with_registered_group() {
        let group = "group.app.bitchord.BitChord.team";
        let e = build_entitlements(&profile_ents(Some(arr(&[group, "group.other"]))), group);
        assert!(e.has_group);
        assert_eq!(strings(&e.dict, KEY_APP_GROUPS), vec![group]);
        assert!(e.dict.get("com.apple.developer.ubiquity-kvstore-identifier").is_none());
        assert_eq!(e.dict.get("get-task-allow").unwrap().as_boolean(), Some(true));
        assert!(e.dict.get("keychain-access-groups").is_some());
    }

    #[test]
    fn entitlements_wildcard_and_missing_group() {
        let group = "group.app.bitchord.BitChord.team";
        assert!(build_entitlements(&profile_ents(Some(arr(&["group.app.bitchord.*"]))), group).has_group);
        let e = build_entitlements(&profile_ents(None), group);
        assert!(!e.has_group);
        assert!(e.dict.get(KEY_APP_GROUPS).is_none());
        let e = build_entitlements(&profile_ents(Some(arr(&["group.other"]))), group);
        assert!(!e.has_group);
        assert!(e.dict.get(KEY_APP_GROUPS).is_none());
    }
}
