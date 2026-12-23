import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Where the app's periodic work takes its pace from when nobody is looking.
///
/// In the background (screen locked, or another app in front) nothing draws the
/// playhead and the system runs the Now Playing clock on its own, so the
/// position tick drops from 4 Hz to 1 Hz. The foreground pace, and everything
/// the listener can hear, is unchanged.
@MainActor
enum PowerPolicy {
    /// True while no scene of the app is in the foreground. Set from the scene
    /// phase (`PlaybackController.sceneVisibilityChanged`).
    static private(set) var backgrounded = false

    static var positionTickInterval: TimeInterval { backgrounded ? 1.0 : 0.25 }

    fileprivate static func set(backgrounded value: Bool) { backgrounded = value }
}

extension PlaybackController {
    /// The app's scenes went to the background or came back. Re-paces the
    /// position tick; everything that hangs off it (Now Playing elapsed time,
    /// history, listening stats, the analysis governor) follows.
    func sceneVisibilityChanged(background: Bool) {
        guard PowerPolicy.backgrounded != background else { return }
        PowerPolicy.set(backgrounded: background)
        PowerDiagnostics.shared.noteVisibility(background: background)
        #if os(iOS)
        let batteryPlayback = isPlaying && !AnalysisResourceGovernor.shared.snapshot.isCharging
            && !bitPerfectOutput && !smartMixInProgress && dolbyRenderer == nil && !mixWithOtherAudio
        AudioSessionManager.setBackgroundBuffer(background && batteryPlayback)
        #endif
        retunePositionTimer()
        // The playhead jumped while the UI was not sampling it at 4 Hz.
        if !background, state == .playing {
            position = playbackPosition
            positionSampledAt = Date()
        }
    }
}

extension AnalysisResourceGovernor {
    /// Whether optional, batch-sized analysis (ranking a dozen autoplay
    /// candidates for transition fit) may run now. See
    /// `AnalysisResourcePolicy.allowsBatchAnalysis`.
    var allowsBatchAnalysis: Bool {
        AnalysisResourcePolicy.allowsBatchAnalysis(
            snapshot, backgrounded: MusicUnderstandingAnalyzer.isBackgrounded
        )
    }
}

/// Counts the app's recurring work so the diagnostics log can say where the
/// energy went. Every ten minutes one `power:` line lands in the log with the
/// counts since the previous line, how long the app spent in the foreground
/// and background, and the battery, Low Power Mode and thermal state.
final class PowerDiagnostics: @unchecked Sendable {
    static let shared = PowerDiagnostics()

    enum Source: String, CaseIterable {
        case positionTick = "ticks"
        case governorFeed = "govFeeds"
        case analysisJob = "analysisJobs"
        case sequencerRun = "seqRuns"
        case sequencerDeferred = "seqDeferred"
        case rankedCandidates = "rankedCands"
        case sessionWrite = "sessionWrites"
        case backdropFrame = "backdropFrames"
        /// Living Cover frames drawn, and milliseconds spent animating.
        case coverFXFrame = "coverFxFrames"
        case coverFXActiveMs = "coverFxActiveMs"
        /// Mac lock-screen backdrop frames drawn, and milliseconds animating.
        case lockFrame = "lockFxFrames"
        case lockActiveMs = "lockFxActiveMs"
        case widgetReload = "widgetReloads"
        case downloadSaved = "downloads"
    }

    static let reportInterval: TimeInterval = 600

    private let lock = NSLock()
    private var counts: [Source: Int] = [:]
    private var windowStart = ProcessInfo.processInfo.systemUptime
    private var backgroundSince: TimeInterval?
    private var backgroundSeconds: TimeInterval = 0

    func note(_ source: Source, count: Int = 1) {
        lock.lock()
        counts[source, default: 0] += count
        let line = takeReportIfDue(now: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        if let line { PlaybackDebugLog.shared.record(line) }
    }

    func noteVisibility(background: Bool) {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if background {
            if backgroundSince == nil { backgroundSince = now }
        } else if let since = backgroundSince {
            backgroundSeconds += now - since
            backgroundSince = nil
        }
        let line = takeReportIfDue(now: now)
        lock.unlock()
        if let line { PlaybackDebugLog.shared.record(line) }
    }

    /// Called with `lock` held.
    private func takeReportIfDue(now: TimeInterval) -> String? {
        let elapsed = now - windowStart
        guard elapsed >= Self.reportInterval else { return nil }
        var background = backgroundSeconds
        if let since = backgroundSince { background += now - max(since, windowStart) }
        background = min(background, elapsed)
        #if os(iOS) && canImport(SideloadFFI)
        let wakeups = takeLoopbackWakeups()
        #else
        let wakeups = 0
        #endif
        let counted = Source.allCases.map { "\($0.rawValue)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        let line = String(
            format: "power: window=%.0fs fg=%.0fs bg=%.0fs %@ %@ %@",
            elapsed, elapsed - background, background,
            "\(counted) wgWakeups=\(wakeups)" as NSString, Self.systemState() as NSString,
            "tick=\(Self.currentTickLabel())" as NSString
        )
        counts.removeAll()
        windowStart = now
        backgroundSeconds = 0
        if backgroundSince != nil { backgroundSince = now }
        return line
    }

    private static func currentTickLabel() -> String {
        // Read without hopping actors: a stale value only mislabels one line.
        MainActor.assumeIsolatedIfMain { PowerPolicy.backgrounded ? "1Hz" : "4Hz" } ?? "?"
    }

    private static func systemState() -> String {
        let info = ProcessInfo.processInfo
        let thermal: String
        switch info.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let snapshot = AnalysisResourceGovernor.shared.snapshot
        let battery = snapshot.batteryLevel >= 0 ? "\(Int((snapshot.batteryLevel * 100).rounded()))%" : "n/a"
        return "battery=\(battery) charging=\(snapshot.isCharging) lowPower=\(info.isLowPowerModeEnabled) thermal=\(thermal) budget=\"\(AnalysisResourceGovernor.shared.budget.reason)\""
    }
}

private extension MainActor {
    /// Runs `body` on the main actor when already on the main thread; nil
    /// otherwise.
    static func assumeIsolatedIfMain<T: Sendable>(_ body: @MainActor () -> T) -> T? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { body() }
    }
}
