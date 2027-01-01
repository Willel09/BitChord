import Foundation
import Observation
import WidgetKit
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MediaPlayer
import BitChordShared
#if os(iOS)
import NowPlaying
import AVFoundation
#if DEBUG
import Synchronization
#endif
#endif

/// Publish policy for the explicit-content flag (#26/#27). A track change
/// always replaces the stored value — nil included, so a track whose catalogue
/// row makes no claim never inherits the previous track's flag. A same-track
/// update replaces it only when the caller passes a value, so re-publishes
/// that omit the flag (position/rate refreshes, the auxiliary re-publish)
/// keep it. Kept at file scope so the standalone checks can compile this
/// policy without the MediaPlayer/NowPlaying dependencies of the controller.
enum NowPlayingExplicitPolicy {
    static func resolved(stored: Bool?, incoming: Bool?, trackChanged: Bool) -> Bool? {
        if trackChanged || incoming != nil { return incoming }
        return stored
    }
}

/// Selects the rendition matching the system's requested artwork shape (#27).
/// For tall requests, honor the primary clip when it is distinct from the
/// square cover (preserving Spotify vs Apple priority), otherwise prefer the
/// dedicated backdrop clip before falling back to the square cover. Square
/// requests prefer the independent square cover.
enum NowPlayingCanvasPolicy {
    static func videoURL(primary: URL?, square: URL?, backdrop: URL?, tall: Bool) -> URL? {
        if tall {
            if let primary, primary != square { return primary }
            return backdrop ?? primary ?? square
        }
        return square ?? primary ?? backdrop
    }
}

/// Lock-screen / media-key / Bluetooth controls (spec §3.2 NowPlayingController).
/// iOS 27 uses NowPlaying; older iOS and macOS use MediaPlayer.
@MainActor
final class NowPlayingController {
    private var metadataKey: String?
    private var artwork: MPMediaItemArtwork?
    private var posterData: Data?
    /// URL that `artwork` was built from — not the in-flight request.
    private var artworkURL: String?
    private var lastRequestedURL: String?
    private var handlers: [Any] = []
    /// Explicit-content flag from the catalogue, published to system surfaces.
    private var isExplicit: Bool?
    /// Canvas URLs for animated lock-screen artwork on iOS 27+.
    private var canvasURL: URL?
    private var canvasFallbackURL: URL?
    private var canvasSquareURL: URL?
    private var canvasBackdropURL: URL?
    private var canvasPrewarmTask: Task<Void, Never>?
    /// Last metadata published, so auxiliary updates (explicit flag, canvas
    /// arriving after the initial publish) can re-publish a consistent snapshot.
    private var lastTitle: String = ""
    private var lastArtist: String = ""
    private var lastDuration: Double = 0
    private var lastArtworkData: Data?
    private var lastThumbnailUrl: String?
    private var lastIsPlaying: Bool = false
    private var lastPosition: Double?
    /// Whether `update`/`prepareForPlayback` has published metadata for the
    /// current `metadataKey`. Auxiliary updates arriving before the first
    /// publish (fetchCanvas runs before nowPlaying.update in loadDidSucceed)
    /// must store their values without re-publishing stale metadata.
    private var hasPublishedMetadata = false
#if os(macOS)
    /// The queue, for players outside the app that read Now Playing.
    let systemQueue = SystemPlaybackQueue()
#endif
#if os(iOS)
    private var modern: AnyObject?
#endif

    init() {
#if os(iOS)
        NowPlayingActivityController.endLegacyActivities()
        // The MediaSession path stayed empty on a real iPhone across several
        // releases (nothing on the Lock Screen), so the long-proven
        // MediaPlayer path is the default. The framework path is opt-in:
        // defaults write app.bitchord.BitChord now_playing_mediasession -bool YES
        if #available(iOS 27, *), PlatformSettings.shared.getBoolean(key: "now_playing_mediasession", default: false) {
            resetModernModel()
            // iOS 27+: metadata and commands live EXCLUSIVELY on the
            // MediaSession. Publishing this playback through
            // MPNowPlayingInfoCenter / MPRemoteCommandCenter alongside it is
            // undefined behavior per Apple ("Don't mix the Now Playing
            // framework with ... MPNowPlayingInfoCenter and
            // MPRemoteCommandCenter ... for local playback"). No MP handlers here.
            return
        }
        DispatchQueue.main.async {
            UIApplication.shared.beginReceivingRemoteControlEvents()
        }
#endif
        // MP path: macOS, and iOS versions without the NowPlaying framework.
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        handlers.append(center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPlay?() }
            return .success
        })
        center.pauseCommand.isEnabled = true
        handlers.append(center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPause?() }
            return .success
        })
        center.togglePlayPauseCommand.isEnabled = true
        handlers.append(center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onToggle?() }
            return .success
        })
        center.nextTrackCommand.isEnabled = true
        handlers.append(center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onNext?() }
            return .success
        })
        center.previousTrackCommand.isEnabled = true
        handlers.append(center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onPrevious?() }
            return .success
        })
        center.changePlaybackPositionCommand.isEnabled = true
        handlers.append(center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in self?.onSeek?(position) }
            return .success
        })
    }

    var onPlay: (() -> Void)?
#if os(iOS)
    var onPlayAsync: (() async throws -> Void)?
#endif
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSeek: ((Double) -> Void)?

#if os(iOS)
    @available(iOS 27, *)
    private func resetModernModel() {
        let model = ModernNowPlaying()
        model.delegate = self
        modern = model
    }
#if DEBUG
    func verifyModernObservation() -> [String: Bool] {
        if #available(iOS 27, *) { return ModernNowPlaying.verifyObservation() }
        return [:]
    }
#endif
#endif

    /// Called only for an explicit play intent, after activation and a paused
    /// engine load have succeeded, before engine.play().
    func prepareForPlayback(id: String, title: String, artist: String, duration: Double,
                            artworkData: Data?, thumbnailUrl: String?, position: Double,
                            canNext: Bool, canPrevious: Bool, canSeek: Bool,
                            isExplicit: Bool? = nil) {
        self.isExplicit = isExplicit
        rememberMetadata(id: id, title: title, artist: artist, duration: duration,
                         artworkData: artworkData, thumbnailUrl: thumbnailUrl,
                         isPlaying: false, position: position)
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.prepare(id: id, title: title, artist: artist, duration: duration,
                          artworkData: artworkData, thumbnailUrl: thumbnailUrl, position: position,
                          canNext: canNext, canPrevious: canPrevious, canSeek: canSeek,
                          isExplicit: isExplicit, canvasURL: canvasURL, canvasFallbackURL: canvasFallbackURL,
                          canvasSquareURL: canvasSquareURL, canvasBackdropURL: canvasBackdropURL)
        }
#endif
    }

    func update(id: String, title: String, artist: String, duration: Double,
                artworkData: Data?, thumbnailUrl: String?, isPlaying: Bool,
                position: Double? = nil, isExplicit: Bool? = nil) {
        // Captured before rememberMetadata moves metadataKey to `id`. A new
        // track must not inherit the previous one's explicit flag, static
        // artwork or canvas — nil clears on track change. Same-track updates
        // that omit the flag keep the stored value.
        let trackChanged = metadataKey != id
        self.isExplicit = NowPlayingExplicitPolicy.resolved(
            stored: self.isExplicit, incoming: isExplicit, trackChanged: trackChanged
        )
        rememberMetadata(id: id, title: title, artist: artist, duration: duration,
                         artworkData: artworkData, thumbnailUrl: thumbnailUrl,
                         isPlaying: isPlaying, position: position)
        // iOS 27 publishes exclusively through the MediaSession (see init:
        // mixing in MPNowPlayingInfoCenter yields undefined behavior).
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.update(id: id, title: title, artist: artist, duration: duration,
                         artworkData: artworkData, thumbnailUrl: thumbnailUrl,
                         isPlaying: isPlaying, position: position,
                         isExplicit: self.isExplicit, canvasURL: canvasURL, canvasFallbackURL: canvasFallbackURL,
                         canvasSquareURL: canvasSquareURL, canvasBackdropURL: canvasBackdropURL)
            return
        }
#endif
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist.shownArtist,
            MPMediaItemPropertyPlaybackDuration: duration,
        ]
        if let explicit = self.isExplicit { info[MPMediaItemPropertyIsExplicit] = NSNumber(value: explicit) }
        // Metadata never carries the clock: a given position re-anchors it, a
        // new track without one starts at zero, and otherwise the running
        // clock is projected to now. `publishLegacy` writes it.
        let rate = isPlaying ? Double(PlatformSettings.shared.getFloat(key: "playback_speed", default: 1)) : 0.0
        anchorTransport(position: position ?? (trackChanged ? 0 : nil), rate: rate)
        if lastRequestedURL != thumbnailUrl { lastRequestedURL = nil }
        if let item = artworkFromBytes(artworkData) {
            info[MPMediaItemPropertyArtwork] = item
            artworkURL = thumbnailUrl
            lastRequestedURL = thumbnailUrl
        } else if let artwork, artworkURL == thumbnailUrl {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        addSystemArtwork(to: &info)
        publishLegacy(info)
#if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
#endif
        if let thumbnailUrl, !thumbnailUrl.isEmpty, artworkData == nil,
           artworkURL != thumbnailUrl, lastRequestedURL != thumbnailUrl {
            fetchArtwork(
                id: id, url: thumbnailUrl, title: title, artist: artist,
                duration: duration, isPlaying: isPlaying
            )
        }
    }

    /// Push explicit-content and canvas metadata that arrives after the initial
    /// `update` — the canvas lookup is asynchronous, and the explicit flag is
    /// known from the queue entry. Re-publishes a consistent snapshot using the
    /// last metadata given to `update`/`prepareForPlayback`. When no metadata
    /// has been published yet for the current track, values are stored and the
    /// next `update` picks them up.
    func updateAuxiliaryMetadata(isExplicit: Bool?, canvasURL: URL?, canvasFallbackURL: URL?,
                                 canvasSquareURL: URL? = nil, canvasBackdropURL: URL? = nil) {
        let explicitChanged = isExplicit != nil && isExplicit != self.isExplicit
        let canvasChanged = canvasURL != self.canvasURL || canvasFallbackURL != self.canvasFallbackURL
            || canvasSquareURL != self.canvasSquareURL || canvasBackdropURL != self.canvasBackdropURL
        if isExplicit != nil { self.isExplicit = isExplicit }
        self.canvasURL = canvasURL
        self.canvasFallbackURL = canvasFallbackURL
        self.canvasSquareURL = canvasSquareURL
        self.canvasBackdropURL = canvasBackdropURL
        if canvasChanged { prewarmLockScreenCanvas() }
        guard hasPublishedMetadata, explicitChanged || canvasChanged,
              let key = metadataKey else { return }
        // Re-publish through the same path `update` uses, so both the MP and
        // iOS 27 surfaces see a single consistent snapshot.
        update(id: key, title: lastTitle, artist: lastArtist, duration: lastDuration,
               artworkData: lastArtworkData, thumbnailUrl: lastThumbnailUrl,
               // No position: the clock keeps running from its own anchor
               // (both surfaces). Replaying `lastPosition` — the playhead when
               // the metadata was first given — rewound the system clock.
               isPlaying: lastIsPlaying, position: nil)
    }

    private func prewarmLockScreenCanvas() {
        canvasPrewarmTask?.cancel()
        canvasPrewarmTask = nil
#if os(iOS)
        guard #available(iOS 27, *) else { return }
        // Speculative downloads/transcodes are the first work to shed when
        // the device is already hot; on-demand Lock Screen video requests
        // still resolve normally through the same cache.
        let thermalState = ProcessInfo.processInfo.thermalState
        guard thermalState != .serious, thermalState != .critical else { return }
        // Nor on cellular / Low Data Mode or in Low Power Mode: each prewarm
        // downloads and may re-encode a clip the Lock Screen may never show.
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        guard !NetworkQuality.shared.metered, !DataSaver.isOn else { return }
        let compatible = AnimatedArtwork.compatibleAspectRatios
        let preferTall = compatible.isEmpty || compatible.contains(.tall)
        let targetRatio: CGFloat = preferTall ? 3.0 / 4.0 : 1.0
        guard let selected = NowPlayingCanvasPolicy.videoURL(
            primary: canvasURL, square: canvasSquareURL, backdrop: canvasBackdropURL, tall: preferTall
        ) else { return }
        let fallback = canvasFallbackURL
        canvasPrewarmTask = Task.detached(priority: .background) {
            // Rapid skipping must not kick off wasted downloads and
            // transcodes: let the track settle before any speculative work,
            // and abandon it entirely if a newer track cancelled this task.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if await CanvasFileCache.shared.cachedLockScreenVideo(
                for: selected, aspectRatio: targetRatio
            ) != nil {
                return
            }
            if let fallback, fallback != selected {
                _ = await CanvasFileCache.shared.cachedLockScreenVideo(
                    for: fallback, aspectRatio: targetRatio
                )
            }
        }
#endif
    }

    private func rememberMetadata(id: String, title: String, artist: String, duration: Double,
                                  artworkData: Data?, thumbnailUrl: String?,
                                  isPlaying: Bool, position: Double?) {
        // Preparation can establish the new ID before the first update.
        // Clear the old track's assets before either path advances the ID.
        if metadataKey != id {
            hasPublishedMetadata = false
            artwork = nil
            posterData = nil
            artworkURL = nil
            lastRequestedURL = nil
            canvasURL = nil
            canvasFallbackURL = nil
            canvasSquareURL = nil
            canvasBackdropURL = nil
            canvasPrewarmTask?.cancel()
            canvasPrewarmTask = nil
        }
        metadataKey = id
        lastTitle = title
        lastArtist = artist
        lastDuration = duration
        lastArtworkData = artworkData
        lastThumbnailUrl = thumbnailUrl
        lastIsPlaying = isPlaying
        lastPosition = position
        hasPublishedMetadata = true
    }

    func updateCommands(canNext: Bool, canPrevious: Bool, canSeek: Bool) {
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.canNext = canNext
            model.canPrevious = canPrevious
            model.canSeek = canSeek
            return
        }
#endif
        let commands = MPRemoteCommandCenter.shared()
        commands.nextTrackCommand.isEnabled = canNext
        commands.previousTrackCommand.isEnabled = canPrevious
        commands.changePlaybackPositionCommand.isEnabled = canSeek
    }

    /// The playhead. `force` publishes at once (an explicit seek); periodic
    /// samples are throttled.
    func update(position: Double, force: Bool = false) {
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.updatePosition(position)
            return
        }
#endif
        let center = MPNowPlayingInfoCenter.default()
        let info = center.nowPlayingInfo ?? [:]
        let rate = transport?.rate
            ?? (info[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber)?.doubleValue ?? 0
        anchorTransport(position: position, rate: rate)
        // The system runs the published clock forward at the published rate on
        // its own. This is called on every 0.25 s position tick, and each
        // write ships the whole dictionary, artwork included, to mediaremoted —
        // so a periodic sample is written only when the clock the system shows
        // has drifted, and at least every few seconds. Every publication
        // resets the baseline (`publishLegacy`); a value or rate written by
        // anyone else since forces the write.
        let now = ProcessInfo.processInfo.systemUptime
        if !force, let last = lastElapsedPush,
           let published = (info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? NSNumber)?.doubleValue,
           published == last.position, rate == last.rate, now - last.at < Self.elapsedRefreshInterval,
           abs(last.position + (now - last.at) * rate - position) < Self.elapsedDriftTolerance {
            return
        }
        publishLegacy(info)
    }

    /// The legacy surface's transport, kept apart from its metadata: the
    /// playhead the app last reported (nil when none is known), when, and at
    /// which rate. Any publication — metadata, artwork, rate, seek or tick —
    /// writes the elapsed time projected from it, never a value copied out of
    /// an older dictionary.
    private var transport: (position: Double?, at: TimeInterval, rate: Double)?
    /// The elapsed time last published, with when and at which rate, so a
    /// periodic sample that matches the system's own projection is skipped.
    private var lastElapsedPush: (position: Double, at: TimeInterval, rate: Double)?
    private static let elapsedDriftTolerance = 0.3
    private static let elapsedRefreshInterval: TimeInterval = 5

    private func projectedElapsed(at now: TimeInterval) -> Double? {
        guard let transport, let position = transport.position else { return nil }
        var elapsed = position + max(0, now - transport.at) * transport.rate
        if lastDuration > 0 { elapsed = min(elapsed, lastDuration) }
        return max(0, elapsed)
    }

    /// Re-anchors the clock: at `position` when given, otherwise where the
    /// running clock has reached, then at `rate` from now.
    private func anchorTransport(position: Double?, rate: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let validRate = rate.isFinite ? max(0, rate) : 0
        transport = (position ?? projectedElapsed(at: now), now, validRate)
    }

    /// The one writer of `MPNowPlayingInfoCenter.nowPlayingInfo` while it
    /// holds content: stamps the fresh clock onto `info` and resets the
    /// periodic throttle's baseline to what was published.
    private func publishLegacy(_ info: [String: Any]) {
        var info = info
        let now = ProcessInfo.processInfo.systemUptime
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        if let transport { info[MPNowPlayingInfoPropertyPlaybackRate] = transport.rate }
        if let elapsed = projectedElapsed(at: now), let transport {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
            lastElapsedPush = (elapsed, now, transport.rate)
        } else {
            info.removeValue(forKey: MPNowPlayingInfoPropertyElapsedPlaybackTime)
            lastElapsedPush = nil
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
#if os(macOS)
        systemQueue.sync(key: metadataKey, info: info)
#endif
    }

    func updateRate(_ rate: Double, position: Double? = nil) {
        // A later metadata republish must carry the current transport state.
        lastIsPlaying = rate > 0
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.updateRate(rate, position: position)
            return
        }
#endif
        anchorTransport(position: position, rate: rate)
        publishLegacy(MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:])
#if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = rate > 0 ? .playing : .paused
#endif
    }

    /// Called after audio activation and engine playback have succeeded.
    func playbackDidStart() {
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.playbackDidStart()
        }
#endif
        requestPrimaryIfPossible(reason: "playback")
    }

    func requestPrimaryIfPossible(reason: String = "foreground") {
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.requestPrimaryIfPossible(reason: reason)
        }
#endif
    }

    func audioSessionUnavailable() {
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.suspendClaims()
        }
#endif
    }

    func stop() {
        posterData = nil
#if os(iOS)
        if #available(iOS 27, *), let model = modern as? ModernNowPlaying {
            model.stop()
            // A suspended framework call can retain the old representation.
            // It must never observe metadata or deliver commands for new play.
            resetModernModel()
            isExplicit = nil
            canvasURL = nil
            canvasFallbackURL = nil
            canvasSquareURL = nil
            canvasBackdropURL = nil
            canvasPrewarmTask?.cancel()
            canvasPrewarmTask = nil
            metadataKey = nil
            hasPublishedMetadata = false
            return
        }
#endif
        lastRequestedURL = nil
        isExplicit = nil
        canvasURL = nil
        canvasFallbackURL = nil
        canvasSquareURL = nil
        canvasBackdropURL = nil
        canvasPrewarmTask?.cancel()
        canvasPrewarmTask = nil
        metadataKey = nil
        hasPublishedMetadata = false
        transport = nil
        lastElapsedPush = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
#if os(macOS)
        systemQueue.remove()
        MPNowPlayingInfoCenter.default().playbackState = .stopped
#endif
    }

    private func addSystemArtwork(to info: inout [String: Any]) {
        guard #available(macOS 26, iOS 26, *), let id = metadataKey, let data = posterData,
              info[MPMediaItemPropertyArtwork] != nil else { return }
        for key in MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys {
            let tall = key == MPNowPlayingInfoProperty3x4AnimatedArtwork
            guard tall || key == MPNowPlayingInfoProperty1x1AnimatedArtwork else { continue }
            let ratio: CGFloat = tall ? 0.75 : 1
            let clip = NowPlayingCanvasPolicy.videoURL(primary: canvasURL, square: canvasSquareURL,
                                                       backdrop: canvasBackdropURL, tall: tall) ?? canvasFallbackURL
            let strength = SystemCoverMovie.strength
            guard clip != nil || strength != nil else { continue }
            let identity = DiskCache.hashName("\(id)|\(artworkURL ?? "embedded")|\(clip?.absoluteString ?? "living-v1")|\(tall)|\(strength ?? 0)")
            info[key] = MPMediaItemAnimatedArtwork(artworkID: identity, previewImageRequestHandler: { _ in
                guard let image = CanvasPreviewImage.centerCropped(from: data, aspectRatio: ratio) else { return nil }
                #if os(iOS)
                return UIImage(cgImage: image)
                #else
                return NSImage(cgImage: image, size: .zero)
                #endif
            }, videoAssetFileURLRequestHandler: { size in
                if let clip {
                    return await CanvasFileCache.shared.cachedLockScreenVideo(for: clip, aspectRatio: ratio, requestedSize: size)
                }
                guard let strength else { return nil }
                return await SystemCoverMovie.shared.video(data: data, id: identity, tall: tall, intensity: strength)
            })
        }
    }

    private func artworkFromBytes(_ data: Data?) -> MPMediaItemArtwork? {
        guard let data else { return nil }
        posterData = data
#if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let item = MPMediaItemArtwork(boundsSize: size) { _ in image }
        artwork = item
        return item
#else
        guard let image = NSImage(data: data) else { return nil }
        let size = image.size
        let item = MPMediaItemArtwork(boundsSize: size) { requested in
            let canvas = NSImage(size: requested)
            canvas.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: requested))
            canvas.unlockFocus()
            return canvas
        }
        artwork = item
        return item
#endif
    }

    /// Fetch the thumbnail off-main, then publish it. `lastRequestedURL` is
    /// the in-flight cache key so a later track cannot land artwork on this one.
    private func fetchArtwork(
        id: String, url: String, title: String, artist: String, duration: Double, isPlaying: Bool
    ) {
        lastRequestedURL = url
        let sized = SharedArtwork.sized(url, 544) ?? url
        let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
        Task.detached(priority: .utility) { [weak self] in
            guard let data = await ArtworkRequests.shared.data(url: sized, headers: headers),
                  !data.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self, self.metadataKey == id, self.lastRequestedURL == url else { return }
                guard let item = self.artworkFromBytes(data) else { return }
                self.artworkURL = url
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = item
                self.addSystemArtwork(to: &info)
                info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
                if let isExplicit = self.isExplicit {
                    info[MPMediaItemPropertyIsExplicit] = NSNumber(value: isExplicit)
                }
                // Fresh clock with the artwork: the dictionary read above holds
                // the elapsed time of the last publication, seconds old.
                self.publishLegacy(info)
            }
        }
    }
}

#if os(iOS)
/// iOS 27 publishes an explicit media session, including its playback state.
/// Keep it separate from the legacy MediaPlayer path: Apple says not to publish
/// the same local playback through both APIs.
@available(iOS 27, *)
@Observable
@MainActor
private final class ModernNowPlaying: MediaSessionRepresentable {
    let id = "bitchord-player-\(UUID().uuidString)"
    weak var delegate: NowPlayingController?
    var title = ""
    var artist = ""
    var duration: Double = 0
    @ObservationIgnored private var playback = NowPlayingPlaybackState()
    // Observe the actual framework value. Getters must not mutate diagnostic
    // state or accidentally make command availability depend on playback.
    private(set) var playbackSnapshot: MediaPlaybackSnapshot?
    var position: Double { playback.position }
    var rate: Double { playback.rate }
    var preparing: Bool { playback.preparing }
    var artworkData: Data?
    var artworkURL: String?
    var isExplicit: Bool?
    var canvasURL: URL?
    var canvasFallbackURL: URL?
    var canvasSquareURL: URL?
    var canvasBackdropURL: URL?
    var canNext = false
    var canPrevious = false
    var canSeek = false
    var contentID: String?
    @ObservationIgnored private var lastSnapshotState: String?
    /// Off only for the DEBUG observation fixture, which must never publish.
    @ObservationIgnored private var claimsOnPlay = true
    @ObservationIgnored private lazy var lifecycle = NowPlayingLifecycle(
        makeSession: { [weak self] in
            guard let self else { return nil }
            return ModernNowPlayingSession(MediaSession(self))
        },
        audioReady: { AudioSessionManager.isActive },
        // Control Center makes a foreground app inactive. It is still in the
        // foreground; native selection there must not be treated as background.
        foreground: { UIApplication.shared.applicationState != .background },
        log: { message in
            PlaybackDebugLog.shared.record(message)
            NSLog("[BitChord] %@", message)
#if DEBUG
            if message.contains("prominence failed"), AudioSessionManager.mixWithOtherAudio {
                NSLog("[BitChord] %@", "Now Playing: session uses mixWithOthers; iOS will not make it the system Now Playing app (Control Center / Lock Screen). Turn off Play Alongside Other Apps.")
            }
#endif
        }
    )

    var content: (any MediaContentRepresentable)? {
        guard let contentID else { return nil }
        let imageData = artworkData
        let imageURL = artworkURL
        let artwork: Artwork? = (imageData != nil || imageURL != nil)
            ? Artwork(id: "\(contentID)|\(imageURL ?? "embedded")") { _ in
                if let imageData { return try ArtworkRepresentation(data: imageData) }
                guard let imageURL
                else { throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable }
                let sized = SharedArtwork.sized(imageURL, 544) ?? imageURL
                let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
                guard let data = await ArtworkRequests.shared.data(url: sized, headers: headers)
                else { throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable }
                return try ArtworkRepresentation(data: data)
            }
            : nil
        // Animated lock-screen artwork from the Canvas lookup. The system can
        // request either square (1:1) or tall (3:4) expanded artwork, and both
        // preview images and local MP4 videos must match the requested aspect
        // ratio so iOS accepts and frames them cleanly.
        let animatedArtwork: AnimatedArtwork? = {
            let primary = canvasURL
            let fallback = canvasFallbackURL
            let canvasSquare = canvasSquareURL
            let canvasBackdrop = canvasBackdropURL
            let squareURL = NowPlayingCanvasPolicy.videoURL(
                primary: primary, square: canvasSquare, backdrop: canvasBackdrop, tall: false
            )
            let tallURL = NowPlayingCanvasPolicy.videoURL(
                primary: primary, square: canvasSquare, backdrop: canvasBackdrop, tall: true
            )
            let strength = SystemCoverMovie.strength
            let animateStill = squareURL == nil && tallURL == nil && fallback == nil && strength != nil
            guard squareURL != nil || tallURL != nil || animateStill else { return nil }
            let compatible = AnimatedArtwork.compatibleAspectRatios
            var ratios: [AnimatedArtwork.AspectRatio] = []
            if squareURL != nil || animateStill, compatible.isEmpty || compatible.contains(.square) {
                ratios.append(.square)
            }
            if tallURL != nil || animateStill, compatible.isEmpty || compatible.contains(.tall) {
                ratios.append(.tall)
            }
            if ratios.isEmpty { ratios = [.square] }
            let identity = DiskCache.hashName("\(contentID)|\(imageURL ?? "embedded")|living-v1|\(strength ?? 0)")
            return AnimatedArtwork(
                id: animateStill ? identity : "\(contentID)|canvas-v2|\(squareURL?.absoluteString ?? "")|\(tallURL?.absoluteString ?? "")",
                supportedAspectRatios: ratios,
                preview: { requestedSize, aspectRatio in
                    let targetRatio: CGFloat = aspectRatio == .tall ? 3.0 / 4.0 : 1.0
                    if let selected = NowPlayingCanvasPolicy.videoURL(
                        primary: primary, square: canvasSquare, backdrop: canvasBackdrop, tall: aspectRatio == .tall
                    ), let cachedVideo = await CanvasFileCache.shared.cachedLockScreenVideoIfPresent(
                        for: selected, aspectRatio: targetRatio
                    ), let frame = await CanvasPreviewImage.firstFrame(of: cachedVideo, aspectRatio: targetRatio) {
                        let message = "animated artwork preview ratio=\(aspectRatio) size=\(Int(requestedSize.width))x\(Int(requestedSize.height)) source=videoFrame frame=\(frame.width)x\(frame.height)"
                        PlaybackDebugLog.shared.record(message)
                        NSLog("[BitChord] %@", message)
                        return try ArtworkRepresentation(cgImage: frame)
                    }
                    let rawData: Data?
                    if let imageData {
                        rawData = imageData
                    } else if let imageURL {
                        let sized = SharedArtwork.sized(imageURL, 1080) ?? imageURL
                        let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
                        rawData = await ArtworkRequests.shared.data(url: sized, headers: headers)
                    } else {
                        rawData = nil
                    }
                    guard let rawData, !rawData.isEmpty else {
                        throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
                    }
                    if let cropped = CanvasPreviewImage.centerCropped(from: rawData, aspectRatio: targetRatio) {
                        let message = "animated artwork preview ratio=\(aspectRatio) size=\(Int(requestedSize.width))x\(Int(requestedSize.height)) source=coverCropped frame=\(cropped.width)x\(cropped.height)"
                        PlaybackDebugLog.shared.record(message)
                        NSLog("[BitChord] %@", message)
                        return try ArtworkRepresentation(cgImage: cropped)
                    }
                    return try ArtworkRepresentation(data: rawData)
                },
                video: { requestedSize, aspectRatio in
                    let targetRatio: CGFloat = aspectRatio == .tall ? 3.0 / 4.0 : 1.0
                    if animateStill, let strength {
                        var data = imageData
                        if data == nil, let imageURL {
                            let sized = SharedArtwork.sized(imageURL, 1080) ?? imageURL
                            let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
                            data = await ArtworkRequests.shared.data(url: sized, headers: headers)
                        }
                        guard let data, let url = await SystemCoverMovie.shared.video(
                            data: data, id: identity, tall: aspectRatio == .tall, intensity: strength
                        ) else { throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable }
                        return url
                    }
                    guard let selected = NowPlayingCanvasPolicy.videoURL(
                        primary: primary, square: canvasSquare, backdrop: canvasBackdrop, tall: aspectRatio == .tall
                    ) else {
                        throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
                    }
                    if let rendition = await CanvasFileCache.shared.cachedLockScreenVideo(
                        for: selected, aspectRatio: targetRatio, requestedSize: requestedSize
                    ), rendition.isFileURL {
                        let message = "animated artwork video ratio=\(aspectRatio) size=\(Int(requestedSize.width))x\(Int(requestedSize.height)) local=true host=\(selected.host ?? "local") file=\(rendition.lastPathComponent)"
                        PlaybackDebugLog.shared.record(message)
                        NSLog("[BitChord] %@", message)
                        return rendition
                    }
                    if let fallback, fallback != selected,
                       let rendition = await CanvasFileCache.shared.cachedLockScreenVideo(
                           for: fallback, aspectRatio: targetRatio, requestedSize: requestedSize
                       ), rendition.isFileURL {
                        let message = "animated artwork video fallback-rendition ratio=\(aspectRatio) size=\(Int(requestedSize.width))x\(Int(requestedSize.height)) local=true host=\(fallback.host ?? "local") file=\(rendition.lastPathComponent)"
                        PlaybackDebugLog.shared.record(message)
                        NSLog("[BitChord] %@", message)
                        return rendition
                    }
                    let message = "animated artwork video unavailable ratio=\(aspectRatio) size=\(Int(requestedSize.width))x\(Int(requestedSize.height)) host=\(selected.host ?? "unknown")"
                    PlaybackDebugLog.shared.record(message)
                    NSLog("[BitChord] %@", message)
                    throw ArtworkRepresentation.ArtworkRepresentationError.noRepresentationAvailable
                }
            )
        }()
        var music: MusicContent
        // The animated initializer requires a nonoptional poster.
        if let animatedArtwork, let artwork {
            music = MusicContent(
                id: contentID, songTitle: title, artistName: artist,
                albumName: "", type: .audio,
                duration: duration > 0 ? .finite(duration) : nil,
                artwork: artwork, animatedArtwork: animatedArtwork
            )
        } else {
            music = MusicContent(
                id: contentID, songTitle: title, artistName: artist,
                albumName: "", type: .audio,
                duration: duration > 0 ? .finite(duration) : nil,
                artwork: artwork
            )
        }
        music.isExplicit = isExplicit
        return music
    }

    private func publishPlayback(_ value: NowPlayingPlaybackState) {
        playback = value
        guard contentID != nil else {
            playbackSnapshot = nil
            return
        }
        let state = value.preparing ? "buffering" : (value.rate > 0 ? "playing" : "paused")
        let snapshot = MediaPlaybackSnapshot(
            state: value.preparing ? .buffering : (value.rate > 0 ? .playing(rate: Float(value.rate)) : .paused),
            elapsedTime: value.position, timestamp: value.timestamp
        )
        if playbackSnapshot != snapshot { playbackSnapshot = snapshot }
        if lastSnapshotState != state {
            lastSnapshotState = state
            record("snapshot published state=\(state) position=\(value.position)")
        }
    }

    var commands: [MediaCommand] {
        return [
            .play { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.performPlay()
            },
            .pause { [weak self] in try self?.perform("pause", action: self?.delegate?.onPause) },
            .next { [weak self] in try self?.perform("next", action: self?.delegate?.onNext) }.enabled(canNext),
            .previous { [weak self] in try self?.perform("previous", action: self?.delegate?.onPrevious) }.enabled(canPrevious),
            .seekToPosition { [weak self] seconds in
                guard let self else { throw CancellationError() }
                try self.perform("seek position=\(seconds)", action: self.delegate?.onSeek.map { seek in { seek(seconds) } })
            }.enabled(canSeek),
        ]
    }

    private func performPlay() async throws {
        guard let contentID, let action = delegate?.onPlayAsync else {
            throw CancellationError()
        }
        record("command received play")
        do {
            try await NowPlayingCommandCompletion.perform(action: action) {
                self.contentID == contentID && self.rate > 0 && !self.preparing
            }
            record("command completed play")
        } catch {
            record("command failed play: \(error)")
            throw error
        }
    }

    private func perform(_ command: String, action: (() -> Void)?) throws {
        guard contentID != nil, let action else {
            record("command rejected \(command): inactive session or missing handler")
            throw CancellationError()
        }
        record("command received \(command)")
        action()
        record("command dispatched \(command)")
    }

    private func record(_ event: String) {
        let message = "Now Playing \(event) session=\(id) content=\(contentID ?? "none") "
            + "rate=\(rate) preparing=\(preparing) appState=\(UIApplication.shared.applicationState.rawValue)"
        PlaybackDebugLog.shared.record(message)
        NSLog("[BitChord] %@", message)
    }

    func prepare(id: String, title: String, artist: String, duration: Double,
                 artworkData: Data?, thumbnailUrl: String?, position: Double,
                 canNext: Bool, canPrevious: Bool, canSeek: Bool,
                 isExplicit: Bool? = nil, canvasURL: URL? = nil, canvasFallbackURL: URL? = nil,
                 canvasSquareURL: URL? = nil, canvasBackdropURL: URL? = nil) {
        update(id: id, title: title, artist: artist, duration: duration,
               artworkData: artworkData, thumbnailUrl: thumbnailUrl,
               isPlaying: false, position: position,
               isExplicit: isExplicit, canvasURL: canvasURL, canvasFallbackURL: canvasFallbackURL,
               canvasSquareURL: canvasSquareURL, canvasBackdropURL: canvasBackdropURL)
        self.canNext = canNext
        self.canPrevious = canPrevious
        self.canSeek = canSeek
        // Ordinary resume keeps the published paused snapshot until playback
        // actually starts. A buffering snapshot is only needed for registration.
        publishPlayback(playback.updating(preparing: !lifecycle.hasSession))
        lifecycle.prepare()
    }

    func playbackDidStart() {
        publishPlayback(playback.updating(preparing: false))
        lifecycle.update(contentID: contentID, playing: rate > 0)
        record("audio playback started")
    }

    func update(id: String, title: String, artist: String, duration: Double,
                artworkData: Data?, thumbnailUrl: String?, isPlaying: Bool,
                position: Double?, isExplicit: Bool? = nil,
                canvasURL: URL? = nil, canvasFallbackURL: URL? = nil,
                canvasSquareURL: URL? = nil, canvasBackdropURL: URL? = nil) {
        let elapsed = position ?? (contentID == id ? nil : 0)
        // Every write below invalidates the observed `content`, which makes
        // iOS mediaserverd re-fetch Artwork/AnimatedArtwork. Routine
        // position/rate refreshes re-pass identical metadata, so guard each
        // write with an equality check: nil still clears on a track change
        // (the controller passes its already-resolved values, nil included),
        // but a no-op update publishes nothing.
        if contentID != id { contentID = id }
        if title != self.title { self.title = title }
        if artist != self.artist { self.artist = artist }
        if duration != self.duration { self.duration = duration }
        if artworkData != self.artworkData { self.artworkData = artworkData }
        if thumbnailUrl != self.artworkURL { self.artworkURL = thumbnailUrl }
        if isExplicit != self.isExplicit { self.isExplicit = isExplicit }
        if canvasURL != self.canvasURL { self.canvasURL = canvasURL }
        if canvasFallbackURL != self.canvasFallbackURL { self.canvasFallbackURL = canvasFallbackURL }
        if canvasSquareURL != self.canvasSquareURL { self.canvasSquareURL = canvasSquareURL }
        if canvasBackdropURL != self.canvasBackdropURL { self.canvasBackdropURL = canvasBackdropURL }
        let speed = Double(PlatformSettings.shared.getFloat(key: "playback_speed", default: 1))
        updateRate(isPlaying ? speed : 0, position: elapsed)
    }

    func updateRate(_ rate: Double, position: Double? = nil) {
        let validRate = rate.isFinite ? max(0, rate) : 0
        let wasPlaying = self.rate > 0
        // One write publishes a consistent state/time pair. Unchanged metadata
        // keeps the original timestamp instead of restarting native progress.
        publishPlayback(playback.updating(rate: validRate, position: position))
        lifecycle.update(contentID: contentID, playing: self.rate > 0)
        // Every start of playback claims, not only the ones routed through
        // playbackDidStart: an engine state callback (e.g. a stale stop that
        // reset this model, then the play acknowledgment) otherwise leaves
        // audio playing with no MediaSession, so nothing reaches the Lock
        // Screen or Control Center. Preparation's own start still claims there.
        if claimsOnPlay, !wasPlaying, self.rate > 0, !preparing {
            lifecycle.request(reason: "playing")
        }
    }

    func updatePosition(_ position: Double) {
        publishPlayback(playback.updating(position: position))
    }

    func requestPrimaryIfPossible(reason: String) {
        lifecycle.request(reason: reason)
    }

    func suspendClaims() {
        lifecycle.suspend()
    }

    func stop() {
        lifecycle.stop()
        playback = NowPlayingPlaybackState()
        playbackSnapshot = nil
        title = ""
        contentID = nil
        isExplicit = nil
        canvasURL = nil
        canvasFallbackURL = nil
        canvasSquareURL = nil
        canvasBackdropURL = nil
    }

#if DEBUG
    /// Exercise the actual SDK adapter's observation dependencies, without
    /// creating another media session or touching the user's audio session.
    static func verifyObservation() -> [String: Bool] {
        let model = ModernNowPlaying()
        model.claimsOnPlay = false
        model.update(id: "observation-fixture", title: "Fixture", artist: "Fixture", duration: 40,
                     artworkData: nil, thumbnailUrl: nil, isPlaying: true, position: 2)
        let snapshotChanged = Mutex(false)
        let commandsChanged = Mutex(false)
        withObservationTracking { _ = model.playbackSnapshot } onChange: {
            snapshotChanged.withLock { $0 = true }
        }
        withObservationTracking { _ = model.commands } onChange: {
            commandsChanged.withLock { $0 = true }
        }
        model.updateRate(0, position: 2)
        var checks = [
            "observation.pauseSnapshot": snapshotChanged.withLock { $0 },
            "observation.pauseKeepsCommands": !commandsChanged.withLock { $0 },
            "observation.pausedValue": model.playbackSnapshot == MediaPlaybackSnapshot(
                state: .paused, elapsedTime: 2, timestamp: model.playback.timestamp)
        ]
        let positionChangedCommands = Mutex(false)
        withObservationTracking { _ = model.commands } onChange: {
            positionChangedCommands.withLock { $0 = true }
        }
        model.updatePosition(3)
        checks["observation.positionKeepsCommands"] = !positionChangedCommands.withLock { $0 }
        let resumedSnapshot = Mutex(false)
        withObservationTracking { _ = model.playbackSnapshot } onChange: {
            resumedSnapshot.withLock { $0 = true }
        }
        model.updateRate(1, position: 3)
        checks["observation.resumeSnapshot"] = resumedSnapshot.withLock { $0 }
        checks["observation.playingValue"] = model.playbackSnapshot == MediaPlaybackSnapshot(
            state: .playing(), elapsedTime: 3, timestamp: model.playback.timestamp)
        checks["observation.noPublication"] = !model.lifecycle.hasSession
        return checks
    }
#endif
}

/// Keep framework-specific observation and errors outside the tested policy.
@available(iOS 27, *)
@MainActor
private final class ModernNowPlayingSession: NowPlayingSessionDriver {
    private let session: MediaSession<ModernNowPlaying>
    private var observing = false
    private var lastEligibility = false
    private var lastApplicationPrimary = false
    private var eligibilityChanged: (@MainActor () -> Void)?

    init(_ session: MediaSession<ModernNowPlaying>) { self.session = session }
    var canBecomeApplicationPrimary: Bool { session.canBecomeApplicationPrimary }
    var isApplicationPrimary: Bool { session.isApplicationPrimary }
    var isSystemPrimary: Bool { session.isSystemPrimary }
    func publish() async throws { try await session.requestToBecomeApplicationPrimary() }
    func promote() async throws { try await session.requestToBecomeSystemPrimary() }

    func classify(_ error: Error) -> NowPlayingClaimFailure {
        switch error as? MediaSessionError {
        case .sessionInvalidated: return .invalidated
        case .invalidState: return .ineligible
        default: return .transient
        }
    }

    func observeEligibility(_ changed: @escaping @MainActor () -> Void) {
        observing = true
        lastEligibility = canBecomeApplicationPrimary
        lastApplicationPrimary = isApplicationPrimary
        eligibilityChanged = changed
        observe()
    }

    func stopObserving() {
        observing = false
        eligibilityChanged = nil
    }

    private func observe() {
        guard observing else { return }
        withObservationTracking {
            _ = session.canBecomeApplicationPrimary
            _ = session.isApplicationPrimary
            _ = session.isSystemPrimary
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observing else { return }
                let eligible = self.canBecomeApplicationPrimary
                let applicationPrimary = self.isApplicationPrimary
                let message = "Now Playing status session=\(self.session.id) eligible=\(eligible) "
                    + "applicationPrimary=\(applicationPrimary) systemPrimary=\(self.isSystemPrimary)"
                PlaybackDebugLog.shared.record(message)
                NSLog("[BitChord] %@", message)
                // A superseded uncancellable request can steal application
                // primary from the new session. Recover on that status edge;
                // system prominence changes alone never trigger takeover.
                let needsPublication = eligible && (!self.lastEligibility
                    || (self.lastApplicationPrimary && !applicationPrimary))
                self.lastEligibility = eligible
                self.lastApplicationPrimary = applicationPrimary
                self.observe()
                if needsPublication { self.eligibilityChanged?() }
            }
        }
    }
}
#endif

/// Publishes the widget snapshot into the App Group container
/// (spec §3.2 WidgetStatePublisher / §9): ready-to-play semantics, no
/// position, last-played fallback handled widget-side. Artwork crosses as a
/// file (the spec's "size-capped artwork file"), and the whole publish runs
/// off the main thread — preference writes to a group container can stall on
/// container resolution and must never block the UI.
@MainActor
final class WidgetStatePublisher {
    /// One serial queue so writes can never land out of order.
    private let writeQueue = DispatchQueue(label: "app.bitchord.widget-publish", qos: .utility)
    private var lastReloadAt = Date.distantPast
    private var pendingReload: DispatchWorkItem?
    private var lastPublishedKey: String?
    private var committedRevision = 0   // bumped on every state change
    private var reloadedRevision = 0
    #if os(iOS)
    private var lastWrittenPlaying: Bool?
    private var controlNeedsReload = false
    #endif
    private var lastTintKey: Int?
    private var lastTint: Int?
    /// Position/duration/up-next for the widget's progress line and "Up next"
    /// row, read at publish time (set by PlaybackController).
    var progressSource: (() -> (position: Double, duration: Double, upNext: QueueEntry?))?
    /// The cover currently on disk for the widget, by track.
    private var artFile: (entryId: String, digest: Int, name: String?) = ("", 0, nil)
    private var lastArgs: (entry: QueueEntry, isPlaying: Bool, canNext: Bool, canPrevious: Bool)?
    private var artFetchFor: String?
    private var artFetchTask: Task<Void, Never>?
    private var failedCover: (id: String, url: String, at: Date)?

    /// The widget's own cover fetch, for publishes that arrive without bytes
    /// and no cover yet: the player's artwork refresh normally supplies them,
    /// but the widget must not depend on that re-publish landing.
    private func fetchMissingArtwork(for entry: QueueEntry) {
        guard artFetchFor != entry.id, let raw = entry.thumbnailUrl, !raw.isEmpty else { return }
        if let failedCover, failedCover.id == entry.id, failedCover.url == raw,
           Date().timeIntervalSince(failedCover.at) < 60 { return }
        artFetchTask?.cancel()
        artFetchFor = entry.id
        let sized = SharedArtwork.sized(raw, 544) ?? raw
        let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
        let id = entry.id
        artFetchTask = Task { [weak self] in
            let data = await ArtworkRequests.shared.data(url: sized, headers: headers)
            guard !Task.isCancelled, let self, self.artFetchFor == id else { return }
            self.artFetchFor = nil
            guard let data, !data.isEmpty else {
                self.failedCover = (id, raw, Date())
                PlaybackDebugLog.shared.record("Widget artwork: cover fetch returned nothing", about: id)
                return
            }
            // Superseded meanwhile (another track, or bytes already published).
            guard let last = self.lastArgs, last.entry.id == id, self.artFile.name == nil else { return }
            var covered = last.entry
            covered.artworkData = data
            self.publish(entry: covered, isPlaying: last.isPlaying, canNext: last.canNext, canPrevious: last.canPrevious)
        }
    }

    func publish(entry: QueueEntry?, isPlaying: Bool, canNext: Bool, canPrevious: Bool) {
        guard let entry else { return }
        // Nil without somewhere to share through: unprovisioned App Groups hang
        // cfprefsd on write.
        guard let defaults = BitChordAppGroup.defaults else { return }
        let title = entry.title
        let artist = entry.artist
        lastArgs = (entry, isPlaying, canNext, canPrevious)
        // Several publishers pass an entry without bytes (the load path, queue
        // edits) while the same track's cover is already published: keep that
        // cover instead of blanking the widget until the next art publish.
        let keepPrevious = entry.artworkData == nil && artFile.entryId == entry.id && artFile.name != nil
        let artwork = entry.artworkData
        if artwork == nil && !keepPrevious { fetchMissingArtwork(for: entry) }
        else if artFetchFor != nil { artFetchTask?.cancel(); artFetchFor = nil }
        let isExplicit = entry.isExplicit ?? false
        let progress = progressSource?()
        let upNext = progress?.upNext
        let entryDuration = entry.durationSeconds
        let duration = entryDuration > 0 ? entryDuration : (progress?.duration ?? 0)
        let rawPosition = progress?.position ?? 0
        let position = duration > 0 && rawPosition.isFinite ? min(max(rawPosition, 0), duration) : 0
        let artworkDigest = keepPrevious ? artFile.digest : Self.digest(artwork)
        let cachedTint: Int?? = lastTintKey == artworkDigest ? .some(lastTint) : .none
        let key = "\(entry.id)|\(title)|\(artist)|\(isPlaying)|\(canNext)|\(canPrevious)|\(artworkDigest)|\(upNext?.id ?? "")"
        if key != lastPublishedKey { lastPublishedKey = key; committedRevision += 1 }
        let revision = committedRevision
        // A new file name per cover: the widget never reads a half-replaced
        // file, and a changed name is a changed snapshot for WidgetKit.
        let newArtName = "widget-art-\(String(UInt(bitPattern: artworkDigest), radix: 16)).jpg"
        let keptName = artFile.entryId == entry.id && artworkDigest == artFile.digest ? artFile.name : nil
        if let artwork, artFile.digest != artworkDigest || artFile.entryId != entry.id {
            artFile = (entry.id, artworkDigest, newArtName)
            WidgetShortcutsPublisher.shared.notePlayed(
                id: entry.id, videoId: entry.videoId, title: title, artist: artist,
                coverJPEG: artwork
            )
        } else if artwork == nil && !keepPrevious {
            artFile = (entry.id, 0, nil)
        }
        let entryId = entry.id
        writeQueue.async { [weak self] in
            defaults.set(title, forKey: WidgetKeys.title)
            defaults.set(artist, forKey: WidgetKeys.artist)
            defaults.set(isPlaying, forKey: WidgetKeys.playing)
            defaults.set(canNext, forKey: WidgetKeys.canNext)
            defaults.set(canPrevious, forKey: WidgetKeys.canPrevious)
            defaults.set(isExplicit, forKey: WidgetKeys.explicit)
            defaults.set(position, forKey: WidgetKeys.position)
            defaults.set(Date().timeIntervalSince1970, forKey: WidgetKeys.positionAt)
            defaults.set(duration, forKey: WidgetKeys.duration)
            defaults.set(upNext?.title, forKey: WidgetKeys.upNextTitle)
            defaults.set(upNext?.artist, forKey: WidgetKeys.upNextArtist)
            if let problem = defaults.string(forKey: WidgetKeys.artworkReadError) {
                PlaybackDebugLog.shared.record("Widget artwork read failed: \(problem)")
                defaults.removeObject(forKey: WidgetKeys.artworkReadError)
            }
            var tint: Int?
            if let keptName {
                // Same track, cover already on disk: leave file and tint as they are.
                tint = cachedTint ?? (defaults.object(forKey: WidgetKeys.tintRGB) as? Int)
                defaults.set(keptName, forKey: WidgetKeys.artworkFile)
            } else if let artwork {
                if let url = WidgetArtworkFiles.url(newArtName),
                   let jpeg = WidgetArtworkFiles.jpeg(artwork, maxEdge: 600) {
                    do {
                        try WidgetArtworkFiles.write(jpeg, to: url)
                        defaults.set(newArtName, forKey: WidgetKeys.artworkFile)
                        defaults.set(url.path, forKey: WidgetKeys.artworkPath)
                        WidgetArtworkFiles.prune(prefix: "widget-art-", keeping: [newArtName])
                        tint = cachedTint ?? WidgetArtworkTint.rgb(fromImageData: jpeg)
                    } catch {
                        PlaybackDebugLog.shared.record("Widget artwork write failed: \(error.localizedDescription)", about: entryId)
                        defaults.removeObject(forKey: WidgetKeys.artworkFile)
                        defaults.removeObject(forKey: WidgetKeys.artworkPath)
                    }
                } else {
                    PlaybackDebugLog.shared.record(
                        "Widget artwork: couldn't decode \(artwork.count) bytes of cover (container \(WidgetArtworkFiles.container == nil ? "missing" : "ok"))",
                        about: entryId
                    )
                    defaults.removeObject(forKey: WidgetKeys.artworkFile)
                    defaults.removeObject(forKey: WidgetKeys.artworkPath)
                }
            } else {
                defaults.removeObject(forKey: WidgetKeys.artworkFile)
                defaults.removeObject(forKey: WidgetKeys.artworkPath)
            }
            defaults.set(tint, forKey: WidgetKeys.tintRGB)
            defaults.synchronize()
            if cachedTint == nil {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.lastTintKey = artworkDigest; self?.lastTint = tint } }
            }
            // DispatchQueue.main is FIFO, so hops keep the write order.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleReload(revision: revision, playing: isPlaying) } }
        }
    }

    /// Coalesced reload: at most one per second; a trailing reload always
    /// follows any committed change since the last reload (even if the final
    /// state equals the previous one, e.g. pause then resume).
    private func scheduleReload(revision: Int, playing: Bool) {
        guard revision > reloadedRevision else { return }
        #if os(iOS)
        // The control reads only this flag. Retain even a coalesced pause/resume.
        if lastWrittenPlaying != playing { controlNeedsReload = true }
        lastWrittenPlaying = playing
        #endif
        pendingReload?.cancel()
        // Give the initial artwork fetch a chance to join the track change.
        let delay = max(artFetchFor == nil ? 0 : 0.65, 1 - Date().timeIntervalSince(lastReloadAt))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadedRevision = max(self.reloadedRevision, revision)
            self.lastReloadAt = Date()
            self.pendingReload = nil
            PowerDiagnostics.shared.note(.widgetReload)
            WidgetCenter.shared.reloadTimelines(ofKind: "BitChordMediaWidget")
            #if os(iOS)
            if self.controlNeedsReload {
                self.controlNeedsReload = false
                ControlCenter.shared.reloadControls(ofKind: "BitChordPlayPauseControl")
            }
            #endif
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    nonisolated private static func digest(_ data: Data?) -> Int {
        guard let data else { return 0 }
        var h = Hasher()
        h.combine(data.count)
        h.combine(data.prefix(64))
        h.combine(data.suffix(64))
        return h.finalize()
    }
}
