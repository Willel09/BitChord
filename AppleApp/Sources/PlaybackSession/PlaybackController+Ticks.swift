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

// The periodic ticks: sleep, history, scrobbling, listening and widgets.
extension PlaybackController {
    func tickSleep() {
        if let mixFadeUntil, Date() >= mixFadeUntil {
            self.mixFadeUntil = nil
            smartMixInProgress = false
            // An upgrade that arrived during the ramp was shelved so it would
            // not cut the blend. The new song is on its own now.
            if let entry = current, QualityUpgrade.shelvedFor(entry.id) != nil {
                lookForBetterCopy(entry, codec: "", kbps: nerd?.kbps ?? 0)
            }
        }
    }

    func tickHistory() {
        guard let id = historyVideoID else { return }
        PlaybackTrackerBridge.shared.onProgress(
            videoId: id,
            positionSeconds: Int64(position)
        )
    }

    private struct ScrobbleSettings {
        let key: String
        let minDuration, percent, maxDelay: Double
        let resonancePercent: Int32
    }

    private static var scrobbleSettings: ScrobbleSettings?

    func tickScrobble() {
        guard let current, duration > 0 else { return }
        // Both sent: nothing left to decide for this track, so skip the four
        // bridged settings reads this tick would otherwise make.
        if scrobbleSent && resonanceScrobbleSent { return }
        // Read once per track: this tick runs up to four times a second and
        // each read crosses the Kotlin bridge. A settings change applies from
        // the next track.
        let key = "\(playGeneration):\(current.id)"
        let settings: ScrobbleSettings
        if let cached = Self.scrobbleSettings, cached.key == key {
            settings = cached
        } else {
            settings = ScrobbleSettings(
                key: key,
                minDuration: Double(PlatformSettings.shared.getInt(key: "scrobble_min_duration", default: 30)),
                percent: Double(PlatformSettings.shared.getFloat(key: "scrobble_delay_percent", default: 0.5)),
                maxDelay: Double(PlatformSettings.shared.getInt(key: "scrobble_delay_seconds", default: 180)),
                resonancePercent: PlatformSettings.shared.getInt(key: "resonance_threshold_percent", default: 45)
            )
            Self.scrobbleSettings = settings
        }
        let minDur = settings.minDuration
        let pct = settings.percent
        let maxDelay = settings.maxDelay
        let threshold = min(max(duration * pct, minDur), maxDelay)
        if !scrobbleArmed, position >= minDur {
            scrobbleArmed = true
        }
        if scrobbleArmed, !scrobbleSent, position >= threshold {
            ScrobbleBridge.shared.scrobble(
                artist: scrobbleArtist(for: current), title: current.title, album: current.albumName,
                durationSec: Swift.Int32(duration)
            )
            scrobbleSent = true
        }
        // Resonance keeps its own threshold: the percent the listener chose in
        // its settings, independent of the Last.fm/ListenBrainz delay above.
        // Once that much of the track has sounded the play counts, even when
        // the track is skipped before its end; the natural-end backstop covers
        // a track that never reaches the percent while playing.
        if !resonanceScrobbleSent {
            let thresholdMs = ResonanceManager.shared.thresholdMs(
                durationMs: Int64(duration * 1000), percent: settings.resonancePercent
            )
            if thresholdMs >= 0, Int64(position * 1000) >= thresholdMs {
                ScrobbleBridge.shared.scrobbleResonance(
                    artist: scrobbleArtist(for: current), title: current.title, album: current.albumName,
                    durationSec: Swift.Int32(duration)
                )
                resonanceScrobbleSent = true
            }
        }
    }

    func tickListening() {
        guard let current else { return }
        ListeningStore.shared.onSample(
            id: current.id, title: current.title, artist: current.artist,
            album: current.albumName, albumId: current.albumId, artistId: current.artistId,
            art: current.thumbnailUrl, duration: duration
        )
    }

    /// Opened once: the poll runs four times a second, and a fresh suite per
    /// tick re-resolved the app-group container every time.
    private static let widgetDefaults = BitChordAppGroup.defaults

    func pollWidgetCommands() {
        guard let defaults = Self.widgetDefaults,
              let cmd = defaults.string(forKey: "widget.command") else { return }
        defaults.removeObject(forKey: "widget.command")
        switch cmd {
        case "toggle": togglePlayPause()
        case "next": next()
        case "previous": previous()
        default: break
        }
    }

    func pauseForBackground() {
        if isPlaying || isBuffering { pausePlayback() }
    }
}
