import Foundation
#if os(macOS)
import Security
#endif

/// What the app and its widget share. Normally the App Group
/// `group.app.bitchord.BitChord`; two signatures change that:
///
/// - Sideloading (SideStore, AltStore, Setup) registers the group under the
///   user's team, so on iOS the real name is read from the provisioning profile.
/// - The released Mac app is ad-hoc signed and cannot carry an App Group at
///   all. It shares a plain folder instead (see `fileStoreFolder`).
enum BitChordAppGroup {
    static let id: String = {
        var configured = "group.app.bitchord.BitChord"
        if let value = Bundle.main.object(forInfoDictionaryKey: "BitChordAppGroup") as? String,
           value.hasPrefix("group."), !value.contains("$(") {
            configured = value
        }
        #if os(iOS)
        // SideStore signs with `<group>.<TEAM>` and leaves Info.plist alone.
        let granted = profileGroups.sorted()
        if !granted.isEmpty, !granted.contains(configured) {
            return granted.first { $0.hasPrefix(configured + ".") } ?? granted[0]
        }
        #endif
        return configured
    }()

    #if os(iOS)
    /// App Groups in this bundle's own `embedded.mobileprovision` (a signed
    /// wrapper around an XML plist). Empty in the simulator.
    private static var profileGroups: [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
    #endif

    /// Non-nil on a Mac signature without the App Group: the app writes the
    /// snapshot here and the sandboxed widget reads it through a read-only
    /// exception that the release scripts sign into it. Keep the path in step
    /// with scripts/publish-update.sh and scripts/package-mac-dmg.sh.
    static let fileStoreFolder: URL? = {
        #if os(macOS)
        if let task = SecTaskCreateFromSelf(nil),
           let groups = SecTaskCopyValueForEntitlement(
               task, "com.apple.security.application-groups" as CFString, nil) as? [String],
           groups.contains(id) {
            return nil
        }
        // The real home: inside the widget's sandbox NSHomeDirectory() is its container.
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let folder = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/BitChord/Widget", isDirectory: true)
        #if !WIDGET_EXTENSION
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #endif
        return folder
        #else
        return nil
        #endif
    }()

    /// Where shared artwork files live.
    static var container: URL? {
        fileStoreFolder ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }

    /// Whether there is anywhere to share through. Writing to an unprovisioned
    /// suite can stall in cfprefsd — callers skip shared writes (and the app's
    /// 4 Hz poll) when this is false.
    static let isProvisioned: Bool = container != nil

    #if !WIDGET_EXTENSION
    /// The app is the only writer, so one instance holds the truth.
    private static let fileStore = fileStoreFolder.map(WidgetFileStore.init)
    #endif

    /// The shared values, or nil when there is nowhere to share through.
    static var defaults: WidgetDefaults? {
        #if WIDGET_EXTENSION
        // A fresh read each time: the app rewrites the file behind our back.
        if let folder = fileStoreFolder { return WidgetFileStore(folder: folder) }
        #else
        if let fileStore { return fileStore }
        #endif
        return isProvisioned ? UserDefaults(suiteName: id) : nil
    }
}

/// The part of `UserDefaults` the widget snapshot uses. Writers call
/// `synchronize()` after a batch.
protocol WidgetDefaults: AnyObject {
    func set(_ value: Any?, forKey key: String)
    func object(forKey key: String) -> Any?
    func string(forKey key: String) -> String?
    func data(forKey key: String) -> Data?
    func bool(forKey key: String) -> Bool
    func double(forKey key: String) -> Double
    func removeObject(forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension UserDefaults: WidgetDefaults {}

/// `WidgetDefaults` over one plist file, for signatures without an App Group.
final class WidgetFileStore: WidgetDefaults, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var values: [String: Any]
    private var dirty = false

    init(folder: URL) {
        url = folder.appendingPathComponent("snapshot.plist")
        values = (NSDictionary(contentsOf: url) as? [String: Any]) ?? [:]
    }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock {
            values[key] = value
            dirty = true
        }
    }

    func removeObject(forKey key: String) { set(nil, forKey: key) }
    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }

    @discardableResult
    func synchronize() -> Bool {
        lock.withLock {
            guard dirty else { return true }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0),
                  (try? data.write(to: url, options: .atomic)) != nil else { return false }
            dirty = false
            return true
        }
    }
}
