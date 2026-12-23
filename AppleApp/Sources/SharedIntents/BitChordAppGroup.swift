import Foundation

/// The App Group shared by the app and its widget. Normally
/// `group.app.bitchord.BitChord`; a personal-team install
/// (scripts/install-iphone.sh) signs under its own group, stamped into
/// Info.plist as `BitChordAppGroup`.
enum BitChordAppGroup {
    static let id: String = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "BitChordAppGroup") as? String,
           value.hasPrefix("group."), !value.contains("$(") {
            return value
        }
        return "group.app.bitchord.BitChord"
    }()

    /// Whether this signature actually carries the group. A self-signed or
    /// personal-team install whose group was not registered has none, and
    /// writing to an unprovisioned suite can stall in cfprefsd — callers skip
    /// shared-defaults writes (and the app's 4 Hz poll) when this is false.
    static let isProvisioned: Bool =
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil

    /// The shared suite, or nil when the group is not provisioned.
    static var defaults: UserDefaults? {
        isProvisioned ? UserDefaults(suiteName: id) : nil
    }
}
