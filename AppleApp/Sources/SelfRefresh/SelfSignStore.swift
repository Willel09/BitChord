#if os(iOS)
import Foundation
import Security

/// The on-device half of a self-signed install (docs/self-sign/CONTRACT.md):
/// the files the Mac setup copied into Documents/SelfSign, the Apple ID
/// (moved into the Keychain on first launch), the running profile's expiry and
/// the last refresh's outcome.
enum SelfSignStore {
    struct Credentials: Codable, Equatable, Sendable {
        var appleID: String
        var password: String

        enum CodingKeys: String, CodingKey {
            case appleID = "apple_id"
            case password
        }
    }

    struct RefreshRecord: Codable, Equatable, Sendable {
        var date: Date
        var succeeded: Bool
        var message: String?
        var expires: Date?
    }

    enum Tunnel: String, Sendable {
        case wireGuard = "wireguard"
        case localDevVPN = "localdevvpn"
    }

    // MARK: Paths

    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var directory: URL { documentsDirectory.appendingPathComponent("SelfSign", isDirectory: true) }
    static var pairingFile: URL { directory.appendingPathComponent("pairing.plist") }
    private static var credentialsFile: URL { directory.appendingPathComponent("credentials.json") }

    /// Signed by BitChord iPhone Setup: the setup stamps `BitChordSelfSign`
    /// into Info.plist and copies Documents/SelfSign.
    static let isSelfSigned: Bool = {
        if let flag = Bundle.main.object(forInfoDictionaryKey: "BitChordSelfSign") {
            if let value = flag as? Bool, value { return true }
            if let value = flag as? String, ["1", "true", "yes"].contains(value.lowercased()) { return true }
        }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }()

    static var hasPairingFile: Bool { FileManager.default.fileExists(atPath: pairingFile.path) }

    // MARK: First launch

    /// What went wrong with the on-device secrets at launch; surfaced by the
    /// manager. The work is retried on every launch until it succeeds.
    enum LaunchIssue: Equatable, Sendable {
        /// Documents/SelfSign could not be excluded from backups.
        case backupExclusion(String)
        /// credentials.json could not be moved into the Keychain (it stays).
        case keychainSave(OSStatus)
        /// The Keychain has the Apple ID but credentials.json would not delete.
        case fileDelete(String)
        /// credentials.json was unreadable; deleted, the Apple ID must be re-entered.
        case unreadable
    }

    /// Set by `prepareAtLaunch()`.
    nonisolated(unsafe) private(set) static var launchIssue: LaunchIssue?

    /// The very first thing at launch, before any UI: keep Documents/SelfSign
    /// (pairing record, signing identity, maybe a password) out of backups —
    /// verified by reading the flag back — then move credentials.json into the
    /// Keychain. Never leaves the file behind silently.
    static func prepareAtLaunch() {
        guard isSelfSigned else { return }
        launchIssue = nil
        if FileManager.default.fileExists(atPath: directory.path) {
            if let problem = excludeFromBackup(directory) { launchIssue = .backupExclusion(problem) }
        }
        if let issue = migrateCredentialsFile() { launchIssue = issue }
    }

    /// nil on success (flag set and read back as set).
    private static func excludeFromBackup(_ url: URL) -> String? {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
            target.removeAllCachedResourceValues()
            let check = try target.resourceValues(forKeys: [.isExcludedFromBackupKey])
            return check.isExcludedFromBackup == true ? nil : "flag did not stick"
        } catch {
            return error.localizedDescription
        }
    }

    private static func migrateCredentialsFile() -> LaunchIssue? {
        guard FileManager.default.fileExists(atPath: credentialsFile.path) else { return nil }
        var issue: LaunchIssue?
        if let data = try? Data(contentsOf: credentialsFile),
           let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
           !credentials.appleID.isEmpty {
            let status = saveCredentials(credentials)
            // Keep the file when the Keychain refused: retried next launch.
            guard status == errSecSuccess else { return .keychainSave(status) }
        } else {
            issue = .unreadable
        }
        if let problem = removeCredentialsFile() { return .fileDelete(problem) }
        return issue
    }

    /// Deletes a pending credentials.json; nil on success or when absent.
    static func removeCredentialsFile() -> String? {
        guard FileManager.default.fileExists(atPath: credentialsFile.path) else { return nil }
        do {
            try FileManager.default.removeItem(at: credentialsFile)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Keychain

    private static let service = "app.bitchord.self-sign"
    private static let account = "apple-id"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func loadCredentials() -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    /// errSecSuccess when stored.
    static func saveCredentials(_ credentials: Credentials) -> OSStatus {
        guard let data = try? JSONEncoder().encode(credentials) else { return errSecParam }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var add = baseQuery
        add.merge(attributes) { $1 }
        return SecItemAdd(add as CFDictionary, nil)
    }

    /// errSecSuccess when gone (a missing item counts as gone).
    static func deleteCredentials() -> OSStatus {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    // MARK: Profile expiry

    /// ExpirationDate of the running app's embedded.mobileprovision — a CMS
    /// envelope with the profile's XML plist inside.
    static let profileExpiry: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expiry(fromProvisioningProfile: data)
    }()

    static func expiry(fromProvisioningProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    // MARK: Persisted state

    private enum Key {
        static let lastRecord = "selfsign.last_refresh"
        static let pendingInstall = "selfsign.pending_install_previous_expiry"
        static let onboardingDone = "selfsign.onboarding_done"
        static let tunnel = "selfsign.tunnel"
        static let anisette = "selfsign.anisette_url"
    }

    static var lastRecord: RefreshRecord? {
        get {
            guard let data = UserDefaults.standard.data(forKey: Key.lastRecord) else { return nil }
            return try? JSONDecoder().decode(RefreshRecord.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Key.lastRecord)
            } else {
                UserDefaults.standard.removeObject(forKey: Key.lastRecord)
            }
        }
    }

    /// Set right before the install (which kills the app); the next launch
    /// compares it with the new profile's expiry to say "Signed until …".
    static var pendingInstallPreviousExpiry: Date? {
        get { UserDefaults.standard.object(forKey: Key.pendingInstall) as? Date }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: Key.pendingInstall) }
            else { UserDefaults.standard.removeObject(forKey: Key.pendingInstall) }
        }
    }

    static var onboardingDone: Bool {
        get { UserDefaults.standard.bool(forKey: Key.onboardingDone) }
        set { UserDefaults.standard.set(newValue, forKey: Key.onboardingDone) }
    }

    static var tunnel: Tunnel {
        get { Tunnel(rawValue: UserDefaults.standard.string(forKey: Key.tunnel) ?? "") ?? .wireGuard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.tunnel) }
    }

    /// Same default as kernl / iloader; overridable for debugging.
    static var anisetteURL: String {
        UserDefaults.standard.string(forKey: Key.anisette) ?? "https://ani.iloader.app"
    }

    /// "w•••@icloud.com".
    static func masked(_ appleID: String) -> String {
        guard let at = appleID.firstIndex(of: "@") else {
            return appleID.count <= 2 ? appleID : String(appleID.prefix(1)) + "•••"
        }
        let name = appleID[..<at]
        return String(name.prefix(1)) + "•••" + appleID[at...]
    }
}
#endif
