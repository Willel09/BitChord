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

    /// Moves credentials.json into the Keychain and deletes the file; keeps
    /// the SelfSign folder out of backups (it holds a pairing record and a
    /// signing identity). Safe to call on every launch.
    static func migrateIfNeeded() {
        guard isSelfSigned else { return }
        var dir = directory
        if FileManager.default.fileExists(atPath: dir.path) {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        guard let data = try? Data(contentsOf: credentialsFile) else { return }
        if let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
           !credentials.appleID.isEmpty {
            guard saveCredentials(credentials) else { return } // keep the file if the Keychain refused
        }
        try? FileManager.default.removeItem(at: credentialsFile)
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

    @discardableResult
    static func saveCredentials(_ credentials: Credentials) -> Bool {
        guard let data = try? JSONEncoder().encode(credentials) else { return false }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = baseQuery
        add.merge(attributes) { $1 }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func deleteCredentials() {
        SecItemDelete(baseQuery as CFDictionary)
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
