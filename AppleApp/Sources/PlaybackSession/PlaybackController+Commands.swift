import Foundation
import BitChordShared
import os
#if os(iOS)
import UIKit
#if DEBUG
import AVFoundation
#endif
#else
import AppKit
#endif

// Sleep timer, downloads, AutoMix and Autoplay toggles, and Last.fm.
extension PlaybackController {
    func sleepRemaining(_ deadline: ContinuousClock.Instant) -> Double {
        let parts = ContinuousClock.now.duration(to: deadline).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    func startSleep(minutes: Int) { armSleep(seconds: Double(max(0, minutes)) * 60) }

    func armSleep(seconds: Double) {
        cancelSleep()
        let deadline = ContinuousClock.now.advanced(by: .seconds(max(0, seconds)))
        sleepDeadline = deadline; sleepSecondsRemaining = Int(seconds.rounded(.up))
        let engine = self.engine
        sleepTask = Task.detached(priority: .userInitiated) { [weak self, engine] in
            var displayedSeconds = -1
            while !Task.isCancelled {
                let parts = ContinuousClock.now.duration(to: deadline).components
                let remaining = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                guard !Task.isCancelled else { return }
                if remaining <= 0 {
                    // Output muting does not wait behind a busy UI actor.
                    try? engine.pause()
                    try? engine.setSleepGain(gain: 1)
                    await MainActor.run { [weak self] in
                        guard let self, self.sleepDeadline == deadline else { return }
                        self.sleepDeadline = nil; self.sleepSecondsRemaining = nil; self.sleepTask = nil
                        self.pausePlayback(releaseAudioSession: true)
                        self.debugLog.record("sleep deadline expired; output paused and gain restored")
                    }
                    return
                }
                try? engine.setSleepGain(gain: Float(min(1, remaining / 6)))
                await MainActor.run { [weak self] in
                    guard let self, self.sleepDeadline == deadline else { return }
                    self.dolbyRenderer?.volume = self.targetOutputGain * Float(min(1, remaining / 6))
                }
                let whole = Int(remaining.rounded(.up))
                if whole != displayedSeconds {
                    displayedSeconds = whole
                    Task { @MainActor [weak self] in
                        guard let self, self.sleepDeadline == deadline else { return }
                        self.sleepSecondsRemaining = whole
                    }
                }
                // Only the final fade needs 10 Hz. Until then the displayed
                // countdown changes once per second and the gain stays at 1.
                let delay = remaining > 6 ? min(1, remaining - 6) : min(0.1, remaining)
                try? await Task.sleep(for: .seconds(delay), clock: .continuous)
            }
        }
    }

    func startSleepAfterTrack() {
        cancelSleep()
        sleepAfterTrack = true
        queueNextRevision &+= 1
        try? engine.holdTrackEnd(hold: true)
        debugLog.record("sleep armed after effective track end")
    }

    func cancelSleep() {
        sleepTask?.cancel(); sleepTask = nil
        sleepDeadline = nil; sleepSecondsRemaining = nil
        sleepAfterTrack = false
        try? engine.setSleepGain(gain: 1)
        dolbyRenderer?.volume = targetOutputGain
        try? engine.holdTrackEnd(hold: false)
        syncEngineQueueNext()
    }

    func downloadCurrent() -> DownloadStore.RequestResult? {
        guard let current else { return nil }
        return DownloadStore.shared.download(current)
    }

    /// The rest of the playing list that is not in the queue yet, in the
    /// order it will play (shuffled when Shuffle is on). The queue holds a
    /// window of it and tops up as it plays; this lets the queue page show
    /// the whole list. Capped for very long lists.
    var contextRemainder: ArraySlice<QueueEntry> {
        // Observed stand-ins: the window itself is not observed, but every
        // change to it moves the queue, the context or its revision.
        _ = queue.count; _ = playbackContextRevision; _ = playbackContextEntries.count; _ = shuffleEnabled
        let cursor = min(contextWindowCursor, contextWindowEntries.count)
        return contextWindowEntries[cursor...].prefix(1000)
    }

    /// Plays a row of `contextRemainder`: the window is filled up to it, then
    /// it plays like any queued row.
    func playFromContextRemainder(id: String) {
        let cursor = min(contextWindowCursor, contextWindowEntries.count)
        guard let target = contextWindowEntries[cursor...].firstIndex(where: { $0.id == id }) else { return }
        let rows = contextWindowEntries[cursor...target]
        // In front of AutoPlay's rows, like the list's own rows.
        let insertAt = queue.indices.first { $0 > playingIndex && queue[$0].fromAutoplay == true } ?? queue.count
        queue.insert(contentsOf: rows, at: insertAt)
        contextWindowCursor = target + 1
        queueEditRevision &+= 1
        persistSession()
        playQueueItem(at: insertAt + rows.count - 1)
    }

    func playQueueItem(at index: Int) {
        pendingPlayOrder?.cancel()
        LoadingMonitor.shared.noteAction(#function)
        loadCurrent(index)
    }

    func clearUpcoming() {
        guard playingIndex + 1 < queue.count else { return }
        let removed = queue[(playingIndex + 1)...]
        removed.forEach { QualityUpgrade.forget($0.id) }
        queue.removeSubrange((playingIndex + 1)...)
        queueEditRevision &+= 1
        persistSession()
        syncEngineQueueNext()
    }

    func toggleAutoplay() {
        autoplayEnabled.toggle()
        AppSettings.shared.setAutoplay(value: autoplayEnabled)
        if !autoplayEnabled {
            autoplayRefresh.invalidate()
            // Upstream clears the stash when AutoPlay is switched off mid-loop
            // so ending ALL later does not resurrect dropped suggestions.
            repeatAllStash = []
            repeatAllStashSeed = nil
        } else if repeatMode != .all {
            maybeAutoplay(force: true)
        }
    }

    func toggleAutomix() {
        setAutomixEnabled(!automixEnabled)
    }

    func setAutomixEnabled(_ enabled: Bool) {
        guard automixEnabled != enabled else { return }
        automixEnabled = enabled
        AppSettings.shared.setSmartFadeEnabled(value: enabled)
        Task { [weak self] in
            guard let self else { return }
            await reloadAutomixModels(playbackStarted: self.started)
            if self.automixEnabled { self.syncEngineQueueNext() }
        }
        if !enabled {
            try? engine.cancelAutomixProcessing()
        }
        syncSkipMixEnabled()
        refreshPlaybackRegions()
        syncEngineQueueNext()
        applyListOrder()
    }

    /// Updated by Settings' "Mix on Skip" control.
    func setAutomixOnSkipEnabled(_ enabled: Bool) {
        guard automixOnSkipEnabled != enabled else { return }
        automixOnSkipEnabled = enabled
        PlatformSettings.shared.putBoolean(key: "automix_on_skip", value: enabled)
        syncSkipMixEnabled()
    }

    /// Whether a manual Next should mix rather than cut (settings only; the
    /// engine still declines when paused or in bit-perfect output).
    var skipMixWanted: Bool {
        automixEnabled
            && automixOnSkipEnabled
            && !PartyStore.shared.inParty
            && repeatMode != .one
    }

    /// Why a manual Next would cut on settings alone, for the diagnostics log.
    var skipMixOffReason: String? {
        if !automixEnabled { return "automix off" }
        if !automixOnSkipEnabled { return "automix on skip off" }
        if PartyStore.shared.inParty { return "listening party" }
        if repeatMode == .one { return "repeat one" }
        return nil
    }

    func syncSkipMixEnabled() {
        engine.setSkipMixEnabled(enabled: skipMixWanted)
    }

    func authoriseLastFm() {
        ScrobbleBridge.shared.lastFmAuthUrl(callback: AuthAdapter { ok, message in
            guard ok, let message else { return }
            let parts = message.split(separator: "\n", maxSplits: 1).map(String.init)
            guard parts.count == 2, let url = URL(string: parts[0]) else { return }
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                ScrobbleBridge.shared.lastFmComplete(token: parts[1], callback: AuthAdapter { _, _ in })
            }
        })
    }

    // ---- Engine bridge ------------------------------------------------------
}
