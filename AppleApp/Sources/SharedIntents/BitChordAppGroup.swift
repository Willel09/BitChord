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
}
