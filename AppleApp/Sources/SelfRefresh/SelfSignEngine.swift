#if os(iOS)
import CryptoKit
import Foundation
import Security

/// What the self-refresh needs from the Rust signing core (crate
/// `bitchord-sideload`, docs/self-sign/CONTRACT.md "iOS FFI").
///
/// Everything here is synchronous and may block for a long time (sign-in,
/// signing, upload): callers run it off the main actor. The real
/// implementation is `SideloadSelfSignEngine` (SelfSignEngine+Sideload.swift),
/// compiled only when the UniFFI bindings are in the build; without them the
/// app falls back to `UnavailableSelfSignEngine`, so the UI still builds and
/// explains itself.
protocol SelfSignEngine: Sendable {
    /// False for the fallback: there is no signing core in this build.
    var isAvailable: Bool { get }

    /// em_proxy, the WireGuard peer the user's WireGuard tunnel talks to.
    func startLoopbackProxy(bind: String) throws
    func stopLoopbackProxy()

    /// Can lockdownd be reached through the tunnel with the pairing file?
    func deviceReachable(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> Bool

    /// The same check, with the stage it stopped at.
    func diagnoseTunnel(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> LockdownCheck

    /// What the loopback WireGuard peer has seen; `.stopped` when not running.
    func proxyStatus() -> TunnelProxyStatus

    /// Signs in, re-signs the running bundle and installs it over the tunnel.
    /// Returns the new profile's expiry. The OS normally kills this process
    /// when the install replaces it, so a return is not guaranteed.
    func refreshSelf(
        _ request: SelfRefreshRequest,
        progress: @escaping @Sendable (Double, String) -> Void,
        twoFactorCode: @escaping @Sendable () -> String?
    ) throws -> Date

    /// The key pair the WireGuard profile needs to talk to em_proxy, or nil
    /// when the core does not expose one.
    func wireGuardKeys() -> TunnelKeys?

    /// Aborts a running `refreshSelf` (BG task expiry). Thread-safe, non-blocking.
    func cancelRefresh()
}

struct SelfRefreshRequest: Sendable {
    var appBundlePath: String
    var documentsDir: String
    var appleID: String
    var password: String
    var host: String
    var anisetteURL: String
    /// Self-update: a downloaded release IPA to sign instead of the running bundle.
    var ipaPath: String?
    /// Its hex SHA-256 (required with `ipaPath`).
    var ipaSHA256: String?
}

struct TunnelKeys: Sendable, Equatable {
    /// `[Interface] PrivateKey` — the user's WireGuard app side.
    var interfacePrivateKey: String
    /// `[Peer] PublicKey` — em_proxy's public key.
    var peerPublicKey: String
}

/// Every way a refresh can end badly, in the words the user sees.
enum SelfSignFailure: Error, Equatable, Sendable {
    case notReachable
    /// The tunnel check failed at a known stage; `detail` is the core's English detail.
    case tunnel(TunnelProblem, detail: String)
    case wrongPassword
    case twoFactor
    case appLimit
    case network
    case missingPairing
    case noCredentials
    case unavailable
    case keychain(OSStatus)
    case credentialsFile(String)
    case backupExclusion(String)
    case other(String)

    /// Either tunnel failure (offer "Try again").
    var isTunnel: Bool {
        switch self {
        case .notReachable, .tunnel: return true
        default: return false
        }
    }

    var message: String {
        switch self {
        case .notReachable:
            return String(localized: "BitChord can’t reach this iPhone through the tunnel. Switch on WireGuard (or LocalDevVPN), then try again.")
        case .tunnel(let problem, let detail):
            let lead = String(localized: "BitChord can’t reach this iPhone through the tunnel (\(problem.stage)).")
            return "\(lead) \(problem.title)" + (detail.isEmpty ? "" : "\n\n\(detail)")
        case .wrongPassword:
            return String(localized: "Apple didn’t accept the password. Re-enter your Apple ID password to keep BitChord signed.")
        case .twoFactor:
            return String(localized: "The verification code was missing or wrong. Refresh again and enter the 6-digit code Apple sends you.")
        case .appLimit:
            return String(localized: "Your free Apple ID has reached its app limit (3 apps, 10 app IDs a week). Remove another sideloaded app or wait a few days, then refresh.")
        case .network:
            return String(localized: "Couldn’t talk to Apple. Check your internet connection and try again.")
        case .missingPairing:
            return String(localized: "The pairing file from the Mac setup is missing. Run BitChord iPhone Setup on your Mac again.")
        case .noCredentials:
            return String(localized: "Enter your Apple ID to keep BitChord signed.")
        case .unavailable:
            return String(localized: "Self-refresh isn’t included in this build of BitChord.")
        case .keychain(let status):
            let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
            return String(localized: "Couldn’t update the Keychain (\(reason)). BitChord will try again next launch.")
        case .credentialsFile(let reason):
            return String(localized: "Your Apple ID is in the Keychain, but the copied credentials file couldn’t be deleted (\(reason)). BitChord will try again next launch.")
        case .backupExclusion(let reason):
            return String(localized: "Couldn’t keep the signing files out of backups (\(reason)). BitChord will try again next launch.")
        case .other(let text):
            return text.isEmpty ? String(localized: "Signing failed for an unknown reason.") : text
        }
    }
}

/// The engine this build runs with.
enum SelfSignEngines {
    static let current: SelfSignEngine = {
        #if canImport(SideloadFFI) || canImport(Sideload)
        return SideloadSelfSignEngine()
        #else
        return UnavailableSelfSignEngine()
        #endif
    }()
}

/// No signing core in the build: nothing reachable, nothing to refresh. Still
/// hands out a WireGuard key pair (persisted, generated with CryptoKit) so the
/// onboarding can be exercised end to end.
struct UnavailableSelfSignEngine: SelfSignEngine {
    var isAvailable: Bool { false }
    func startLoopbackProxy(bind: String) throws {}
    func stopLoopbackProxy() {}
    func deviceReachable(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> Bool { false }
    func diagnoseTunnel(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> LockdownCheck {
        LockdownCheck(stage: .connect, detail: "no signing core in this build", elapsedMs: 0)
    }
    func proxyStatus() -> TunnelProxyStatus { .stopped }
    func refreshSelf(
        _ request: SelfRefreshRequest,
        progress: @escaping @Sendable (Double, String) -> Void,
        twoFactorCode: @escaping @Sendable () -> String?
    ) throws -> Date {
        throw SelfSignFailure.unavailable
    }
    func wireGuardKeys() -> TunnelKeys? { FallbackTunnelKeys.load() }
    func cancelRefresh() {}
}

/// Curve25519 keys for the WireGuard profile when the core supplies none.
enum FallbackTunnelKeys {
    private static let defaultsKey = "selfsign.wireguard.fallback_keys"

    static func load() -> TunnelKeys {
        let defaults = UserDefaults.standard
        if let saved = defaults.dictionary(forKey: defaultsKey) as? [String: String],
           let priv = saved["interface"], let pub = saved["peer"] {
            return TunnelKeys(interfacePrivateKey: priv, peerPublicKey: pub)
        }
        let interface = Curve25519.KeyAgreement.PrivateKey()
        let peer = Curve25519.KeyAgreement.PrivateKey()
        let keys = TunnelKeys(
            interfacePrivateKey: interface.rawRepresentation.base64EncodedString(),
            peerPublicKey: peer.publicKey.rawRepresentation.base64EncodedString()
        )
        defaults.set(["interface": keys.interfacePrivateKey, "peer": keys.peerPublicKey], forKey: defaultsKey)
        return keys
    }
}

enum WireGuardProfile {
    static let tunnelHost = "10.7.0.1"
    static let proxyBind = "127.0.0.1:51820"

    /// The `.conf` the WireGuard app imports (CONTRACT.md "WireGuard").
    static func config(_ keys: TunnelKeys) -> String {
        """
        [Interface]
        PrivateKey = \(keys.interfacePrivateKey)
        Address = 10.7.0.0/32

        [Peer]
        PublicKey = \(keys.peerPublicKey)
        AllowedIPs = \(tunnelHost)/32
        Endpoint = \(proxyBind)

        """
    }

    /// Written to a temporary file named so the WireGuard app shows
    /// "BitChord" as the tunnel name.
    /// In Caches (not tmp) with ordinary protection: the share sheet and the
    /// WireGuard extension read it out of process.
    static func writeConfigFileThrowing(_ keys: TunnelKeys) throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WireGuard", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("BitChord.conf")
        try Data(config(keys).utf8).write(to: url, options: [.atomic])
        return url
    }

    static func writeConfigFile(_ keys: TunnelKeys) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BitChord.conf")
        do {
            try Data(config(keys).utf8).write(to: url, options: [.atomic, .completeFileProtection])
            return url
        } catch {
            return nil
        }
    }
}
#endif
