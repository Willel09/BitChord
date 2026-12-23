import Foundation
import BitChordShared
#if os(iOS)
import UIKit
#endif

// Adaptive analysis resource scheduling: wires the AnalysisResourceGovernor
// into the playback controller. The governor observes system signals (thermal,
// Low Power Mode, battery) itself; this extension feeds it the playback-side
// signals (video active, buffer health, transition urgency) and propagates
// budget changes to the native engine's inference-thread cap.
//
extension PlaybackController {

    /// Starts the analysis resource governor and wires budget changes through
    /// to the native engine's inference-thread cap. Call once from the app's
    /// launch task. The governor also auto-starts on first `budget` access, so
    /// this is only needed to set up the engine-cap propagation callback.
    func startAnalysisGovernor() {
        let governor = AnalysisResourceGovernor.shared
        governor.noteUserThreadUpperBound(automixInferenceThreads)
        governor.onBudgetChange = { [weak self] budget in
            guard let self else { return }
            // Clamp the native inference thread count to the governor's budget.
            // The user's tier remains an upper bound on the native side
            // (enforced in native-core: min(cap, tier.inference_threads())).
            Task { @MainActor in
                self.engine.setAutomixThreadCap(threads: UInt32(budget.inferenceThreads))
            }
        }
        governor.start()
        // Push the initial budget to the engine immediately.
        engine.setAutomixThreadCap(threads: UInt32(governor.budget.inferenceThreads))
    }

    /// Feeds the current playback state to the analysis governor. Called from
    /// the position timer (every 0.25 s); the governor debounces re-evaluation
    /// so frequent feeds collapse into one recomputation.
    func feedAnalysisGovernor() {
        // At most once a second: the governor only reacts to threshold
        // crossings and debounces by 2 s, so the 4 Hz tick bought nothing but
        // a bridged settings read and an overlay-cache lookup per tick.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - GovernorFeed.lastFeedAt >= 0.95 else { return }
        GovernorFeed.lastFeedAt = now
        PowerDiagnostics.shared.note(.governorFeed)
        let governor = AnalysisResourceGovernor.shared

        // Video active: the current entry is a video and the session's video
        // toggle is on. Conservative — a false negative just means the governor
        // does not see the video pressure signal for this tick.
        let videoActive = current?.isVideo == true
            && PlatformSettings.shared.getBoolean(key: "show_music_videos", default: false)
        governor.noteVideoActive(videoActive)

        // Buffer health from the engine's output health snapshot.
        governor.noteBufferHealth(bufferedFrames: outputHealth.bufferedFrames)

        // Transition urgency: seconds until the next planned transition, and
        // whether the next track's analysis overlay is already cached.
        let secondsUntil: Double?
        if let plan = pendingAutomixPlan, duration > 0 {
            let cue = plan.cueSeconds > 0 ? plan.cueSeconds : duration
            secondsUntil = max(0, cue - position)
        } else {
            secondsUntil = nil
        }
        var nextAnalysed = false
        if let next = nextEntry {
            // The next track is "analysed" when its overlay is cached for the
            // source file the engine would open for it.
            if let source = loadedSourcePath, GovernorFeed.overlayCached(source, now: now) {
                nextAnalysed = true
            } else if next.isLocal, GovernorFeed.overlayCached(next.source, now: now) {
                nextAnalysed = true
            }
        }
        governor.noteTransitionUrgency(
            secondsUntilTransition: secondsUntil,
            isNextTrackAnalysed: nextAnalysed
        )
    }

    /// One-line summary of the current analysis budget for the diagnostics
    /// sheet, e.g. "Efficient · Low Power Mode · 1 thread".
    var analysisBudgetSummary: String {
        AnalysisResourceGovernor.shared.budget.summaryLine
    }
}

/// State for `feedAnalysisGovernor`, which extensions cannot store.
@MainActor
private enum GovernorFeed {
    static var lastFeedAt: TimeInterval = -.infinity
    private static var overlayAnswers: [String: (cached: Bool, at: TimeInterval)] = [:]

    /// `AutomixOverlayCache.load` stats the file, reads and JSON-decodes the
    /// whole overlay (every beat of the track). The answer only changes when
    /// an analysis lands, so it is reused for 10 s per path.
    static func overlayCached(_ path: String, now: TimeInterval) -> Bool {
        if let answer = overlayAnswers[path], now - answer.at < 10 { return answer.cached }
        let cached = AutomixOverlayCache.load(forFilePath: path) != nil
        if overlayAnswers.count > 16 { overlayAnswers.removeAll() }
        overlayAnswers[path] = (cached, now)
        return cached
    }
}
