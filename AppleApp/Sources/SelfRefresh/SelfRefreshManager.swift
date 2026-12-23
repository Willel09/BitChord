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
        /// "Update to X.Y.Z?" (BitChord closes once while it installs).
        case confirmUpdate(SelfUpdateOffer)
        /// Back from an update install.
        case updated(version: String, until: Date?)

        var id: String {
            switch self {
            case .confirmInstall: return "confirm"
            case .expiringSoon: return "expiring"
            case .twoFactor: return "2fa"
            case .password: return "password"
            case .failure: return "failure"
            case .signedUntil: return "signed"
            case .confirmUpdate: return "confirm-update"
            case .updated: return "updated"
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
            if tunnel != .wireGuard { stopProxy() }
        }
    }

    /// A newer release this install can update itself to (from UpdateChecker).
    private(set) var updateOffer: SelfUpdateOffer?
    /// Install updates at the refresh moments (charging, not while playing).
    var autoUpdate: Bool = SelfUpdateStore.autoUpdate {
        didSet {
            SelfUpdateStore.autoUpdate = autoUpdate
            Self.scheduleBackgroundRefresh()
        }
    }

    var prompt: Prompt?
    var showOnboarding = false
    var twoFactorCode = ""

    /// Why the last tunnel check failed (nil when reachable / not checked).
    private(set) var tunnelProblem: TunnelProblem?
    /// The core's detail for `tunnelProblem` (English, for the log and the row).
    private(set) var tunnelDetail: String?
    @ObservationIgnored private var lastLoggedTunnel: String?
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

        let updatedTo = SelfUpdateStore.pendingVersion
        SelfUpdateStore.pendingVersion = nil
        loadUpdateOffer()
        if let updatedTo, updatedTo == UpdateChecker.shared.currentIdentity.version {
            // Back from an update install.
            SelfSignStore.pendingInstallPreviousExpiry = nil
            SelfUpdateDownloader.clear()
            record(.init(date: .now, succeeded: true, message: String(localized: "Updated to \(updatedTo)"), expires: expiry))
            if let expiry { phase = .succeeded(expiry) }
            prompt = .updated(version: updatedTo, until: expiry)
        } else if let previous = SelfSignStore.pendingInstallPreviousExpiry {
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
        resumeTunnelPolling()
        guard isAvailable, needsRefresh, !phase.isRunning, prompt == nil, !showOnboarding,
              !promptedExpiringThisLaunch else { return }
        if isPlaybackActive, (timeRemaining ?? 0) > Self.urgentWindow { return }
        promptedExpiringThisLaunch = true
        prompt = .expiringSoon
    }

    private var isPlaybackActive: Bool { AppServices.shared.controller.isPlaying }

    // MARK: Proxy + tunnel

    // Only checks and refreshes need the peer. Serialize teardown with the
    // next start so a late stop cannot tear down a new refresh's tunnel.
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var pollViews = 0
    @ObservationIgnored private var checks = 0

    func suspendTunnelPolling() {
        tunnelPoll?.cancel()
        tunnelPoll = nil
        stopIfIdle()
    }

    private func stopIfIdle() {
        if tunnelPoll == nil, !phase.isRunning, checks == 0, tunnel == .wireGuard { stopProxy() }
    }

    /// Off the main actor. Returns the error text when the peer can't run.
    nonisolated private static func ensureProxy(_ engine: SelfSignEngine) -> String? {
        do {
            try engine.startLoopbackProxy(bind: WireGuardProfile.proxyBind)
            return nil
        } catch {
            let text = (error as? SelfSignFailure)?.message ?? error.localizedDescription
            SelfSignLog.log("proxy start on \(WireGuardProfile.proxyBind) failed: \(text)")
            return text
        }
    }

    private func stopProxy() {
        let engine = engine
        let previous = stopping
        stopping = Task.detached(priority: .utility) {
            await previous?.value
            engine.stopLoopbackProxy()
        }
    }

    /// One reachability check through the tunnel, with the failing stage in
    /// `tunnelProblem`. `verbose` logs even an unchanged result (refreshes).
    @discardableResult
    func checkTunnel(verbose: Bool = false) async -> Bool {
        guard isAvailable else {
            return finishCheck(.unavailable, detail: nil, verbose: verbose)
        }
        guard SelfSignStore.hasPairingFile else {
            return finishCheck(.pairingFile, detail: SelfSignStore.pairingFile.lastPathComponent + " not found", verbose: verbose)
        }
        checks += 1
        defer { checks -= 1; stopIfIdle() }
        await stopping?.value
        if tunnelState != .reachable { tunnelState = .checking }
        let engine = engine
        let path = SelfSignStore.pairingFile.path
        let wireGuard = tunnel == .wireGuard
        let result = await Task.detached(priority: .userInitiated) { () -> (LockdownCheck, TunnelProxyStatus?, TunnelProxyStatus?, String?) in
            var proxyError: String?
            var before: TunnelProxyStatus?
            if wireGuard {
                proxyError = Self.ensureProxy(engine)
                before = engine.proxyStatus()
            }
            let check = engine.diagnoseTunnel(pairingPlistPath: path, host: WireGuardProfile.tunnelHost, timeoutMs: 3000)
            let after = wireGuard ? engine.proxyStatus() : nil
            return (check, before, after, proxyError)
        }.value
        let (check, before, after, proxyError) = result
        let problem = proxyError != nil ? .proxyNotRunning : TunnelProblem.classify(check, before: before, after: after)
        let shown = proxyError ?? check.detail
        var detail = shown
        if let after { detail += " | " + after.summary }
        if problem == nil {
            if verbose || lastLoggedTunnel != "ok" {
                SelfSignLog.log("tunnel ok (\(tunnel.rawValue), \(check.elapsedMs) ms): \(detail)")
                lastLoggedTunnel = "ok"
            }
            tunnelProblem = nil
            tunnelDetail = nil
            tunnelState = .reachable
            return true
        }
        return finishCheck(problem!, detail: detail, shown: shown, verbose: verbose)
    }

    private func finishCheck(_ problem: TunnelProblem, detail: String?, shown: String? = nil, verbose: Bool) -> Bool {
        let key = "\(tunnel.rawValue)/\(problem.rawValue)"
        if verbose || lastLoggedTunnel != key {
            SelfSignLog.log("tunnel unreachable [\(problem.stage)] mode=\(tunnel.rawValue): \(detail ?? "-")")
            lastLoggedTunnel = key
        }
        tunnelProblem = problem
        tunnelDetail = shown ?? detail
        tunnelState = .unreachable
        return false
    }

    /// Live indicator while a view shows the tunnel status.
    func startTunnelPolling() {
        pollViews += 1
        resumeTunnelPolling()
    }

    private func resumeTunnelPolling() {
        guard pollViews > 0, tunnelPoll == nil, UIApplication.shared.applicationState == .active else { return }
        tunnelPoll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.phase.isRunning, self.checks == 0 { await self.checkTunnel() }
                try? await Task.sleep(for: .seconds(self.tunnelState == .reachable ? 30 : 4), tolerance: .seconds(1))
            }
        }
    }

    func stopTunnelPolling() {
        pollViews = max(0, pollViews - 1)
        if pollViews == 0 { suspendTunnelPolling() }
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
        Task { await performRefresh(interactive: true, update: nil) }
    }

    /// The due-refresh prompt's "Refresh now": with auto-update on and an
    /// update waiting, installs the update (which re-signs as well).
    func refreshDue() {
        if autoUpdate, let offer = updateOffer {
            updateNow(offer, confirmed: true)
        } else {
            refreshNow(confirmed: true)
        }
    }

    /// "Update to X.Y.Z": download, verify, sign and install it.
    func updateNow(_ offer: SelfUpdateOffer? = nil, confirmed: Bool = false) {
        guard let offer = offer ?? updateOffer, !phase.isRunning else { return }
        guard isAvailable else {
            fail(isSelfSigned ? .unavailable : .other(String(localized: "This copy of BitChord wasn’t installed by BitChord iPhone Setup.")), interactive: true)
            return
        }
        guard SelfSignStore.loadCredentials() != nil else {
            prompt = .password(reason: .noCredentials)
            return
        }
        guard confirmed else {
            prompt = .confirmUpdate(offer)
            return
        }
        Task { await performRefresh(interactive: true, update: offer) }
    }

    // MARK: Updates

    /// From UpdateChecker after every successful check: the newest release
    /// when it is newer than this build, else nil.
    func noteRelease(_ release: AppReleaseUpdate?) {
        guard isSelfSigned else { return }
        let offer = release?.selfUpdate.flatMap { isNewer($0) ? $0 : nil }
        guard offer != updateOffer else { return }
        updateOffer = offer
        SelfUpdateStore.offer = offer
        if offer == nil { SelfUpdateDownloader.clear() }
        Self.scheduleBackgroundRefresh()
    }

    /// Can the update alert offer the in-app update for this release?
    func canSelfUpdate(_ release: AppReleaseUpdate) -> Bool {
        isAvailable && release.selfUpdate.map(isNewer) == true
    }

    private func isNewer(_ offer: SelfUpdateOffer) -> Bool {
        offer.identity.compared(to: UpdateChecker.shared.currentIdentity) == .newer
    }

    private func loadUpdateOffer() {
        if let saved = SelfUpdateStore.offer, isNewer(saved) {
            updateOffer = saved
        } else {
            updateOffer = nil
            SelfUpdateStore.offer = nil
        }
    }

    /// BGProcessingTask: no alerts, no 2FA; skipped while music plays unless
    /// urgent. With auto-update on it also looks for a release and installs
    /// it at this same moment (an update re-signs too).
    func backgroundRefreshIfNeeded() async -> Bool {
        bootstrap()
        expiry = SelfSignStore.profileExpiry
        guard isAvailable, !phase.isRunning else { return true }
        if autoUpdate { await UpdateChecker.shared.checkQuietly() }
        let offer = autoUpdate ? updateOffer : nil
        guard needsRefresh || offer != nil else { return true }
        if isPlaybackActive, (timeRemaining ?? 0) > Self.urgentWindow { return false }
        if let offer {
            if await performRefresh(interactive: false, update: offer) { return true }
            // A failed update must not cost the signature.
            guard needsRefresh else { return false }
        }
        return await performRefresh(interactive: false, update: nil)
    }

    @discardableResult
    private func performRefresh(interactive: Bool, update: SelfUpdateOffer?) async -> Bool {
        guard let credentials = SelfSignStore.loadCredentials() else {
            fail(.noCredentials, interactive: interactive)
            return false
        }
        guard SelfSignStore.hasPairingFile else {
            fail(.missingPairing, interactive: interactive)
            return false
        }
        defer { stopIfIdle() }
        phase = .checkingTunnel
        SelfSignLog.log("refresh start (\(interactive ? "interactive" : "background"), tunnel=\(tunnel.rawValue)\(update.map { ", update to \($0.version)" } ?? ""))")
        guard await checkTunnel(verbose: true) else {
            fail(.tunnel(tunnelProblem ?? .connectTimeout, detail: tunnelDetail ?? ""), interactive: interactive)
            return false
        }

        // Updates: download + verify first (0–30 %), then sign as usual.
        var ipa: (path: String, sha256: String)?
        let base: Double = update == nil ? 0 : 0.3
        if let update {
            let message = String(localized: "Downloading BitChord \(update.label)…")
            phase = .refreshing(fraction: 0, message: message)
            let background = UIApplication.shared.beginBackgroundTask(withName: "BitChord update download")
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            do {
                let file = try await SelfUpdateDownloader.download(update) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.phase.isRunning else { return }
                        self.phase = .refreshing(fraction: fraction * base, message: message)
                    }
                }
                ipa = (file.ipa.path, file.sha256)
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                fail(.other(String(localized: "Couldn’t download the update: \(text)")), interactive: interactive)
                return false
            }
        }

        phase = .refreshing(fraction: base, message: String(localized: "Signing in to Apple…"))
        var request = SelfRefreshRequest(
            appBundlePath: Bundle.main.bundlePath,
            documentsDir: SelfSignStore.documentsDirectory.path,
            appleID: credentials.appleID,
            password: credentials.password,
            host: WireGuardProfile.tunnelHost,
            anisetteURL: SelfSignStore.anisetteURL
        )
        request.ipaPath = ipa?.path
        request.ipaSHA256 = ipa?.sha256
        let engine = engine
        let bridge = twoFactor
        // The install at the end of refresh_self kills the app; remember what
        // the old expiry was so the next launch can confirm the new one.
        SelfSignStore.pendingInstallPreviousExpiry = expiry ?? .distantPast
        SelfUpdateStore.pendingVersion = update?.version

        let progress: @Sendable (Double, String) -> Void = { [weak self] fraction, message in
            Task { @MainActor in
                guard let self, self.phase.isRunning else { return }
                self.phase = .refreshing(fraction: base + (1 - base) * min(max(fraction, 0), 1), message: message)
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
            SelfUpdateStore.pendingVersion = nil
            expiry = newExpiry
            record(.init(date: .now, succeeded: true, message: nil, expires: newExpiry))
            phase = .succeeded(newExpiry)
            if interactive { prompt = .signedUntil(newExpiry) }
            return true
        } catch {
            SelfSignStore.pendingInstallPreviousExpiry = nil
            SelfUpdateStore.pendingVersion = nil
            var failure = (error as? SelfSignFailure) ?? .other(error.localizedDescription)
            if update != nil, case .other(let text) = failure {
                if text.hasPrefix("not newer") {
                    // The core's no-downgrade check: drop the offer quietly.
                    noteRelease(nil)
                    failure = .other(String(localized: "This BitChord is already up to date."))
                } else if text.localizedCaseInsensitiveContains("SHA-256") || text.contains("isn't the BitChord app") {
                    SelfUpdateDownloader.clear()
                }
            }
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
        SelfSignLog.log("refresh failed (\(interactive ? "interactive" : "background")): \(failure.message)")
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
        // Due when the refresh window opens, at most a day out; a waiting
        // update (auto-update on) is due right away, still while charging.
        let untilWindow = remaining - refreshWindow
        let updateWaiting = SelfUpdateStore.autoUpdate && SelfUpdateStore.offer != nil
        let delay = updateWaiting ? 15 * 60 : min(max(untilWindow, 15 * 60), 86_400)
        request.earliestBeginDate = Date(timeIntervalSinceNow: delay)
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
