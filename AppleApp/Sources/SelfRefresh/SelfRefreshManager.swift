#if os(iOS)
import BackgroundTasks
import Foundation
import Observation
import Security
import UIKit

/// Keeps a self-signed BitChord signed, kernl-style: when fewer than three
/// days of the 7-day free profile remain (or on "Refresh now"), it starts the
/// loopback proxy, checks the tunnel to 10.7.0.1, and has the signing core
/// re-sign and reinstall the running app. iOS kills the app when the install
/// replaces it, so the user is told first and greeted with the new date on
/// the next launch.
@MainActor
@Observable
final class SelfRefreshManager {
    static let shared = SelfRefreshManager()

    enum Phase: Equatable {
        case idle
        case checkingTunnel
        case refreshing(fraction: Double, message: String)
        case succeeded(Date)
        case failed(SelfSignFailure)

        var isRunning: Bool {
            switch self {
            case .checkingTunnel, .refreshing: return true
            default: return false
            }
        }
    }

    enum TunnelState: Equatable {
        case unknown, checking, reachable, unreachable
    }

    /// Alerts the host shows; one at a time.
    enum Prompt: Identifiable, Equatable {
        /// "BitChord will close once…" before a refresh the user started.
        case confirmInstall
        /// Expiry is near and the app is in front: offer the refresh.
        case expiringSoon
        case twoFactor
        case password(reason: SelfSignFailure?)
        case failure(SelfSignFailure)
        case signedUntil(Date)

        var id: String {
            switch self {
            case .confirmInstall: return "confirm"
            case .expiringSoon: return "expiring"
            case .twoFactor: return "2fa"
            case .password: return "password"
            case .failure: return "failure"
            case .signedUntil: return "signed"
            }
        }
    }

    static let taskIdentifier = "app.bitchord.self-refresh"
    /// Refresh once this little of the profile is left.
    static let refreshWindow: TimeInterval = 3 * 86_400
    /// Below this, refresh even if music is playing in the background.
    static let urgentWindow: TimeInterval = 86_400

    let engine: SelfSignEngine
    let isSelfSigned: Bool

    private(set) var phase: Phase = .idle
    private(set) var tunnelState: TunnelState = .unknown
    private(set) var expiry: Date?
    private(set) var appleID: String?
    private(set) var lastRecord: SelfSignStore.RefreshRecord?
    var tunnel: SelfSignStore.Tunnel {
        didSet {
            SelfSignStore.tunnel = tunnel
            if tunnel == .wireGuard { startProxyIfNeeded() } else { stopProxy() }
        }
    }

    var prompt: Prompt?
    var showOnboarding = false
    var twoFactorCode = ""

    @ObservationIgnored private var proxyRunning = false
    @ObservationIgnored private var promptedExpiringThisLaunch = false
    @ObservationIgnored private let twoFactor = TwoFactorBridge()
    @ObservationIgnored private var tunnelPoll: Task<Void, Never>?
    @ObservationIgnored private var bootstrapped = false

    private init(engine: SelfSignEngine = SelfSignEngines.current) {
        self.engine = engine
        self.isSelfSigned = SelfSignStore.isSelfSigned
        self.tunnel = SelfSignStore.tunnel
    }

    var isAvailable: Bool { isSelfSigned && engine.isAvailable }
    var maskedAppleID: String? { appleID.map(SelfSignStore.masked) }
    var timeRemaining: TimeInterval? { expiry.map { $0.timeIntervalSinceNow } }
    var needsRefresh: Bool { (timeRemaining ?? .infinity) < Self.refreshWindow }

    // MARK: Launch

    /// Once per launch, from the app's root view.
    func bootstrap() {
        guard isSelfSigned, !bootstrapped else { return }
        bootstrapped = true
        // Backup exclusion + Keychain migration already ran in
        // `prepareAtLaunch()` (App init, before any UI); show what failed.
        appleID = SelfSignStore.loadCredentials()?.appleID
        expiry = SelfSignStore.profileExpiry
        lastRecord = SelfSignStore.lastRecord

        if let previous = SelfSignStore.pendingInstallPreviousExpiry {
            // Back from the reinstall: the app was closed by the install.
            SelfSignStore.pendingInstallPreviousExpiry = nil
            if let expiry, expiry > previous.addingTimeInterval(60) {
                record(.init(date: .now, succeeded: true, message: nil, expires: expiry))
                phase = .succeeded(expiry)
                prompt = .signedUntil(expiry)
            }
        }
        if let issue = SelfSignStore.launchIssue {
            let failure: SelfSignFailure
            switch issue {
            case .keychainSave(let status): failure = .keychain(status)
            case .fileDelete(let reason): failure = .credentialsFile(reason)
            case .backupExclusion(let reason): failure = .backupExclusion(reason)
            case .unreadable: failure = .noCredentials
            }
            phase = .failed(failure)
            if prompt == nil {
                prompt = failure == .noCredentials ? .password(reason: failure) : .failure(failure)
            }
        }
        if !SelfSignStore.onboardingDone { showOnboarding = true }
        startProxyIfNeeded()
        Self.scheduleBackgroundRefresh()
    }

    func finishOnboarding() {
        SelfSignStore.onboardingDone = true
        showOnboarding = false
    }

    /// Scene became active: offer the refresh when it is due.
    func sceneBecameActive() {
        guard isSelfSigned else { return }
        bootstrap()
        expiry = SelfSignStore.profileExpiry
        Self.scheduleBackgroundRefresh()
        guard isAvailable, needsRefresh, !phase.isRunning, prompt == nil, !showOnboarding,
              !promptedExpiringThisLaunch else { return }
        if isPlaybackActive, (timeRemaining ?? 0) > Self.urgentWindow { return }
        promptedExpiringThisLaunch = true
        prompt = .expiringSoon
    }

    private var isPlaybackActive: Bool { AppServices.shared.controller.isPlaying }

    // MARK: Proxy + tunnel

    private func startProxyIfNeeded() {
        guard isAvailable, tunnel == .wireGuard, !proxyRunning else { return }
        let engine = engine
        Task.detached(priority: .utility) {
            let ok = (try? engine.startLoopbackProxy(bind: WireGuardProfile.proxyBind)) != nil
            await MainActor.run { self.proxyRunning = ok }
        }
    }

    private func stopProxy() {
        guard proxyRunning else { return }
        proxyRunning = false
        let engine = engine
        Task.detached(priority: .utility) { engine.stopLoopbackProxy() }
    }

    /// One reachability probe through the tunnel.
    @discardableResult
    func checkTunnel() async -> Bool {
        guard isAvailable, SelfSignStore.hasPairingFile else {
            tunnelState = .unreachable
            return false
        }
        if tunnelState != .reachable { tunnelState = .checking }
        if tunnel == .wireGuard && !proxyRunning {
            let engine = engine
            let ok = await Task.detached { (try? engine.startLoopbackProxy(bind: WireGuardProfile.proxyBind)) != nil }.value
            proxyRunning = ok
        }
        let engine = engine
        let path = SelfSignStore.pairingFile.path
        let reachable = await Task.detached(priority: .userInitiated) {
            engine.deviceReachable(pairingPlistPath: path, host: WireGuardProfile.tunnelHost, timeoutMs: 3000)
        }.value
        tunnelState = reachable ? .reachable : .unreachable
        return reachable
    }

    /// Live indicator while a view shows the tunnel status.
    func startTunnelPolling() {
        tunnelPoll?.cancel()
        tunnelPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.phase.isRunning { await self.checkTunnel() }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func stopTunnelPolling() {
        tunnelPoll?.cancel()
        tunnelPoll = nil
    }

    // MARK: Account

    func saveCredentials(appleID: String, password: String, retry: Bool) {
        let id = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !password.isEmpty else { return }
        let status = SelfSignStore.saveCredentials(.init(appleID: id, password: password))
        guard status == errSecSuccess else {
            prompt = .failure(.keychain(status))
            return
        }
        self.appleID = id
        prompt = nil
        if retry { refreshNow(confirmed: true) }
    }

    /// Signed out only once both the Keychain item and any pending
    /// credentials.json are gone.
    func signOut() {
        let status = SelfSignStore.deleteCredentials()
        guard status == errSecSuccess else {
            prompt = .failure(.keychain(status))
            return
        }
        if let problem = SelfSignStore.removeCredentialsFile() {
            prompt = .failure(.credentialsFile(problem))
            return
        }
        appleID = nil
    }

    func changeAppleID() {
        prompt = .password(reason: nil)
    }

    // MARK: Refresh

    /// "Refresh now". Unconfirmed → asks first, since the app will close.
    func refreshNow(confirmed: Bool = false) {
        guard !phase.isRunning else { return }
        guard isAvailable else {
            fail(isSelfSigned ? .unavailable : .other(String(localized: "This copy of BitChord wasn’t installed by BitChord iPhone Setup.")), interactive: true)
            return
        }
        guard SelfSignStore.loadCredentials() != nil else {
            prompt = .password(reason: .noCredentials)
            return
        }
        guard confirmed else {
            prompt = .confirmInstall
            return
        }
        Task { await performRefresh(interactive: true) }
    }

    /// BGProcessingTask: no alerts, no 2FA; skipped while music plays unless urgent.
    func backgroundRefreshIfNeeded() async -> Bool {
        bootstrap()
        expiry = SelfSignStore.profileExpiry
        guard isAvailable, needsRefresh, !phase.isRunning else { return true }
        if isPlaybackActive, (timeRemaining ?? 0) > Self.urgentWindow { return false }
        return await performRefresh(interactive: false)
    }

    @discardableResult
    private func performRefresh(interactive: Bool) async -> Bool {
        guard let credentials = SelfSignStore.loadCredentials() else {
            fail(.noCredentials, interactive: interactive)
            return false
        }
        guard SelfSignStore.hasPairingFile else {
            fail(.missingPairing, interactive: interactive)
            return false
        }
        phase = .checkingTunnel
        guard await checkTunnel() else {
            fail(.notReachable, interactive: interactive)
            return false
        }

        phase = .refreshing(fraction: 0, message: String(localized: "Signing in to Apple…"))
        let request = SelfRefreshRequest(
            appBundlePath: Bundle.main.bundlePath,
            documentsDir: SelfSignStore.documentsDirectory.path,
            appleID: credentials.appleID,
            password: credentials.password,
            host: WireGuardProfile.tunnelHost,
            anisetteURL: SelfSignStore.anisetteURL
        )
        let engine = engine
        let bridge = twoFactor
        // The install at the end of refresh_self kills the app; remember what
        // the old expiry was so the next launch can confirm the new one.
        SelfSignStore.pendingInstallPreviousExpiry = expiry ?? .distantPast

        let progress: @Sendable (Double, String) -> Void = { [weak self] fraction, message in
            Task { @MainActor in
                guard let self, self.phase.isRunning else { return }
                self.phase = .refreshing(fraction: min(max(fraction, 0), 1), message: message)
            }
        }
        let askCode: @Sendable () -> String? = { [weak self] in
            guard interactive else { return nil }
            return bridge.ask {
                Task { @MainActor in
                    self?.twoFactorCode = ""
                    self?.prompt = .twoFactor
                }
            }
        }

        do {
            let newExpiry = try await Task.detached(priority: .userInitiated) {
                try engine.refreshSelf(request, progress: progress, twoFactorCode: askCode)
            }.value
            // Still alive: the install did not replace this process (yet).
            SelfSignStore.pendingInstallPreviousExpiry = nil
            expiry = newExpiry
            record(.init(date: .now, succeeded: true, message: nil, expires: newExpiry))
            phase = .succeeded(newExpiry)
            if interactive { prompt = .signedUntil(newExpiry) }
            return true
        } catch {
            SelfSignStore.pendingInstallPreviousExpiry = nil
            let failure = (error as? SelfSignFailure) ?? .other(error.localizedDescription)
            fail(failure, interactive: interactive)
            return false
        }
    }

    func submitTwoFactor() {
        let code = twoFactorCode.filter(\.isNumber)
        prompt = nil
        twoFactor.answer(code.isEmpty ? nil : code)
    }

    func cancelTwoFactor() {
        prompt = nil
        twoFactor.answer(nil)
    }

    private func fail(_ failure: SelfSignFailure, interactive: Bool) {
        phase = .failed(failure)
        record(.init(date: .now, succeeded: false, message: failure.message, expires: expiry))
        guard interactive else { return }
        switch failure {
        case .wrongPassword, .noCredentials: prompt = .password(reason: failure)
        default: prompt = .failure(failure)
        }
    }

    private func record(_ record: SelfSignStore.RefreshRecord) {
        SelfSignStore.lastRecord = record
        lastRecord = record
    }

    // MARK: Background task

    /// From the App's init, before any UI: protect and migrate the on-device
    /// secrets, then register the BGTaskScheduler handler (which must happen
    /// before launch finishes).
    nonisolated static func prepareAtLaunch() {
        SelfSignStore.prepareAtLaunch()
        registerBackgroundTask()
    }

    nonisolated private static func registerBackgroundTask() {
        let identifier = "app.bitchord.self-refresh"
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard SelfSignStore.isSelfSigned, permitted.contains(identifier) else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            let completion = TaskCompletion(task)
            let work = Task { @MainActor in
                let ok = await SelfRefreshManager.shared.backgroundRefreshIfNeeded()
                SelfRefreshManager.scheduleBackgroundRefresh()
                completion.finish(success: ok)
            }
            task.expirationHandler = {
                // Stop the Rust work too, not just the Swift task awaiting it.
                SelfSignEngines.current.cancelRefresh()
                work.cancel()
                completion.finish(success: false)
            }
        }
    }

    /// Daily; prefers charging unless the profile is about to run out.
    static func scheduleBackgroundRefresh() {
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard SelfSignStore.isSelfSigned, permitted.contains(taskIdentifier) else { return }
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        let remaining = SelfSignStore.profileExpiry?.timeIntervalSinceNow ?? .infinity
        request.requiresExternalPower = remaining > urgentWindow
        // Due when the refresh window opens, at most a day out.
        let untilWindow = remaining - refreshWindow
        request.earliestBeginDate = Date(timeIntervalSinceNow: min(max(untilWindow, 15 * 60), 86_400))
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// `setTaskCompleted` exactly once, whichever of finish/expiry comes first.
private final class TaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var task: BGTask?

    init(_ task: BGTask) { self.task = task }

    func finish(success: Bool) {
        lock.lock()
        let pending = task
        task = nil
        lock.unlock()
        pending?.setTaskCompleted(success: success)
    }
}

/// Lets the core's worker thread wait for a 2FA code typed into an alert.
private final class TwoFactorBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var semaphore: DispatchSemaphore?
    private var code: String?

    /// Blocks the calling (non-main) thread for up to five minutes.
    func ask(present: () -> Void) -> String? {
        let wait = DispatchSemaphore(value: 0)
        lock.lock(); semaphore = wait; code = nil; lock.unlock()
        present()
        _ = wait.wait(timeout: .now() + 300)
        lock.lock(); defer { semaphore = nil; lock.unlock() }
        return code
    }

    func answer(_ value: String?) {
        lock.lock()
        code = value
        let wait = semaphore
        lock.unlock()
        wait?.signal()
    }
}
#endif
