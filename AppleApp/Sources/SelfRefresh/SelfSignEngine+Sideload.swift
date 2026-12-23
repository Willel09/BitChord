#if os(iOS)
// The real engine: the UniFFI bindings of crate `bitchord-sideload`
// (scripts/build-sideload.sh → Frameworks/SideloadFFI.xcframework +
// Generated/Sideload.swift). Generated/Sideload.swift compiles into this
// module and imports the C module `SideloadFFI`; a separately built Swift
// module `Sideload` works too. Neither exists yet → this file is empty and
// `SelfSignEngines.current` is the fallback.
#if canImport(Sideload)
import Sideload
#endif
#if canImport(SideloadFFI) || canImport(Sideload)
import Foundation

struct SideloadSelfSignEngine: SelfSignEngine {
    var isAvailable: Bool { true }

    func startLoopbackProxy(bind: String) throws {
        do {
            try Sideload_startLoopbackProxy(bind: bind)
        } catch {
            throw Self.failure(from: error)
        }
    }

    func stopLoopbackProxy() {
        Sideload_stopLoopbackProxy()
    }

    func deviceReachable(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> Bool {
        Sideload_deviceReachable(pairingPlistPath: pairingPlistPath, host: host, timeoutMs: timeoutMs)
    }

    func refreshSelf(
        _ request: SelfRefreshRequest,
        progress: @escaping @Sendable (Double, String) -> Void,
        twoFactorCode: @escaping @Sendable () -> String?
    ) throws -> Date {
        let req = RefreshRequest(
            appBundlePath: request.appBundlePath,
            documentsDir: request.documentsDir,
            appleId: request.appleID,
            password: request.password,
            host: request.host,
            anisetteUrl: request.anisetteURL
        )
        let listener = Listener(onProgress: progress, onTwoFactor: twoFactorCode)
        do {
            let result = try Sideload_refreshSelf(req: req, listener: listener)
            return Date(timeIntervalSince1970: TimeInterval(result.expiresUnix))
        } catch {
            throw Self.failure(from: error)
        }
    }

    func wireGuardKeys() -> TunnelKeys? {
        let keys = Sideload_wireguardKeys()
        return TunnelKeys(interfacePrivateKey: keys.privateKey, peerPublicKey: keys.peerPublicKey)
    }

    func cancelRefresh() {
        // TODO cancelRefresh: the core is adding `cancel_refresh()`; not in the
        // generated bindings yet. Replace with `Sideload_cancelRefresh()` once
        // AppleApp/Generated/Sideload.swift exports `cancelRefresh()`.
    }

    /// `SideloadError` → the app's failure. Matched on the case name rather
    /// than the generated enum's spelling (UniFFI's Swift casing of error
    /// variants differs between versions), so a regenerate cannot silently
    /// turn every error into "other".
    static func failure(from error: Error) -> SelfSignFailure {
        if let failure = error as? SelfSignFailure { return failure }
        let name = String(describing: error).lowercased()
        func has(_ key: String) -> Bool { name.hasPrefix(key) || name.contains(".\(key)") }
        if has("notreachable") { return .notReachable }
        if has("wrongpassword") { return .wrongPassword }
        if has("twofactorrequired") { return .twoFactor }
        if has("applimit") { return .appLimit }
        if has("network") { return .network }
        let message = Mirror(reflecting: error).children
            .compactMap { child -> String? in
                if let text = child.value as? String { return text }
                return Mirror(reflecting: child.value).children.compactMap { $0.value as? String }.first
            }
            .first
        return .other(message ?? String(describing: error))
    }

    /// The UniFFI callback interface. Called on the core's worker thread, so
    /// `two_factor_code` may block until the user answers.
    private final class Listener: RefreshListener, @unchecked Sendable {
        let onProgress: @Sendable (Double, String) -> Void
        let onTwoFactor: @Sendable () -> String?

        init(onProgress: @escaping @Sendable (Double, String) -> Void,
             onTwoFactor: @escaping @Sendable () -> String?) {
            self.onProgress = onProgress
            self.onTwoFactor = onTwoFactor
        }

        func progress(fraction: Double, message: String) {
            onProgress(fraction, message)
        }

        func twoFactorCode() -> String? {
            onTwoFactor()
        }
    }
}

// The generated top-level functions share names with the protocol
// requirements above; these aliases keep the calls unambiguous.
private func Sideload_startLoopbackProxy(bind: String) throws { try startLoopbackProxy(bind: bind) }
private func Sideload_stopLoopbackProxy() { stopLoopbackProxy() }
private func Sideload_deviceReachable(pairingPlistPath: String, host: String, timeoutMs: UInt32) -> Bool {
    deviceReachable(pairingPlistPath: pairingPlistPath, host: host, timeoutMs: timeoutMs)
}
private func Sideload_refreshSelf(req: RefreshRequest, listener: RefreshListener) throws -> RefreshResult {
    try refreshSelf(req: req, listener: listener)
}
private func Sideload_wireguardKeys() -> WireguardKeys { wireguardKeys() }
#endif
#endif
