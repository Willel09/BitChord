import SwiftUI
import BitChordShared
import UniformTypeIdentifiers
import AVKit
import CoreImage
import CoreImage.CIFilterBuiltins
#if os(iOS)
import UIKit
import AVFAudio
#else
import AppKit
#endif

// Position, volume and transport controls, the More menu, and nerd stats.
extension NowPlayingView {
    var positionControls: some View { positionControls(showsStatus: true) }

    /// The scrubber with its timestamps. `showsStatus` puts the playback-source
    /// caption ("YouTube · Opus") in the timestamp row, centred between the two
    /// times, instead of on a line of its own above the deck.
    func positionControls(showsStatus: Bool) -> some View {
        VStack(spacing: 6) {
            if isLiveBroadcast {
                Capsule().fill(.white.opacity(0.26)).frame(height: 2)
                    .accessibilityHidden(true)
            } else {
                // The playhead is read inside the child: read here it re-ran
                // the whole player body on every 0.25 s position tick.
                NowPlayingScrubber(onDraggingChanged: { dragging in
                    lyricsScrubbing = dragging
                    if !dragging { lyricsControlActivity += 1 }
                })
                .tint(.white)
            }

            HStack(spacing: 8) {
                // Equal-width time columns keep the caption on the true centre.
                PlayheadTimestamp(showTotalDuration: nil)
                    .frame(minWidth: 48, alignment: .leading)
                Spacer(minLength: 0)
                if controller.smartMixInProgress && controller.isPlaying {
                    Text("Mixing…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .accessibilityLabel("Mixing transition in progress")
                    Spacer(minLength: 0)
                } else if showsStatus, showsPlaybackStatusLine, let badge = qualityBadge {
                    Button { showPipeline = true } label: {
                        QualityCaption(badge: badge, reducedMotion: motionReduced)
                            .frame(minHeight: PlayerHit.minimum)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(badge.title)
                    .accessibilityHint("Shows the audio pipeline")
                    Spacer(minLength: 0)
                }
                if isLiveBroadcast {
                    HStack(spacing: 4) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text("LIVE").bold()
                    }
                    .frame(minWidth: 48, alignment: .trailing)
                } else {
                    PlayheadTimestamp(showTotalDuration: showTotalDuration)
                        .frame(minWidth: 48, alignment: .trailing)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(DS.Palette.textSubdued)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        }
    }

    private var isLiveBroadcast: Bool {
        controller.dolbyRenderer != nil && controller.streamFormat?.codec == "Live HLS"
    }


    /// The iOS volume row: upstream `VolumeRow` in the hairline capsule style
    /// of `ThinSlider`, bound to the controller's volume with the system
    /// speaker icons either side. The hardware buttons route through the same
    /// system volume this writes, so the two never disagree.
    var deckVolumeRow: some View { volumeRow(hugsGlyphs: false) }

    /// `hugsGlyphs` pins the speakers to the row's outer edges, so its ends are
    /// the speakers' own rather than their 16pt frames'.
    func volumeRow(hugsGlyphs: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: controller.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 16, height: 16, alignment: hugsGlyphs ? .leading : .center)
                .playerGlyph()
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let x = w * min(max(controller.volume, 0), 1)
                ZStack(alignment: .leading) {
                    let trackHeight: CGFloat = volumeDragging ? 10 : 6
                    Capsule()
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(.white.opacity(0.75))
                        .frame(width: max(trackHeight, x), height: trackHeight)
                    Circle()
                        .fill(.white)
                        .frame(width: 10, height: 10)
                        .offset(x: min(max(0, x - 5), w - 10))
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                }
                .frame(height: geo.size.height)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            volumeDragging = true
                            controller.volume = min(max(0, g.location.x / w), 1)
                        }
                        .onEnded { _ in volumeDragging = false }
                )
            }
            // The drag surface is a full hit target; the track itself stays
            // a hairline centred in it.
            .frame(height: PlayerHit.minimum)
            Image(systemName: "speaker.wave.3.fill")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 16, height: 16, alignment: hugsGlyphs ? .trailing : .center)
                .playerGlyph()
        }
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int(controller.volume * 100)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: controller.volume = min(1, controller.volume + 0.1)
            case .decrement: controller.volume = max(0, controller.volume - 0.1)
            default: break
            }
        }
    }

    /// The streaming-app transport: shuffle · previous · play · next · repeat,
    /// spread evenly. Play is a big white disc with a black glyph so it never
    /// disappears into a bright wash. Shuffle and repeat are the same switches
    /// the queue-modes row carries; they turn green with a dot when on.
    var playerTransport: some View {
        // The full-size row needs about 316pt. Where that is not available
        // (a compact landscape column) the compact row takes over: smaller
        // glyphs and disc, tighter spacing, every target still ≥ 44pt.
        ViewThatFits(in: .horizontal) {
            playerTransport(compact: false)
            playerTransport(compact: true)
        }
    }

    func playerTransport(compact: Bool) -> some View {
        let skipGlyph: CGFloat = compact ? 24 : 30
        let skipFrame: CGFloat = compact ? 44 : 52
        let disc: CGFloat = compact ? 52 : 66
        let discFrame: CGFloat = compact ? 52 : 72
        let gap: CGFloat = compact ? 0 : 4
        return HStack(spacing: 0) {
            Button {
                Haptics.play(controller.shuffleEnabled ? .toggleOff : .toggleOn)
                controller.toggleShuffle()
            } label: {
                PlayerToggleGlyph(active: controller.shuffleEnabled, rest: DS.Palette.textPrimary) {
                    Image(systemName: controller.shuffleSymbol).scaledFont(size: compact ? 19 : 21, weight: .semibold)
                }
            }
            .buttonStyle(DSPressScale())
            .contextMenu {
                SmartShuffleToggle(controller: controller)
                Picker("Shuffle Mode", selection: Binding(
                    get: { ShuffleMode.current },
                    set: { ShuffleMode.current = $0 }
                )) {
                    ForEach(ShuffleMode.allCases) { Text($0.title).tag($0) }
                }
            }
            .help(controller.shuffleLabel)
            .accessibilityLabel(controller.shuffleLabel)
            .accessibilityAddTraits(controller.shuffleEnabled ? .isSelected : [])

            Spacer(minLength: gap)

            Button {
                Haptics.play(.skipPrevious)
                controller.previous()
            } label: {
                Image(systemName: "backward.end.fill")
                    .scaledFont(size: skipGlyph, weight: .regular)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
                    .playerGlyph()
                    .macHoverHighlight()
            }
            .buttonStyle(DSPressScale(scale: 0.9))
            .disabled(!controller.canPlayPrevious)
            .help("Previous")
            .accessibilityLabel("Previous track")

            Spacer(minLength: gap)

            Button {
                Haptics.play(controller.isPlaying ? .pause : .resume)
                controller.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                        // A soft glow in the cover's accent colour.
                        .background {
                            Circle()
                                .fill(PlayerAccent.shared.glow.opacity(controller.isPlaying ? 0.55 : 0.3))
                                .blur(radius: 14)
                                .scaleEffect(1.15)
                                .allowsHitTesting(false)
                        }
                    if controller.isBuffering {
                        ProgressView()
                            .controlSize(.regular)
                            .tint(.black)
                    } else {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: compact ? 22 : 28, weight: .bold))
                            .foregroundStyle(Color.black)
                            .offset(x: controller.isPlaying ? 0 : 2)
                            .contentTransition(motionReduced ? .identity : .symbolEffect(.replace))
                    }
                }
                .frame(width: disc, height: disc)
                .frame(width: discFrame, height: discFrame)
                .contentShape(Circle())
            }
            .buttonStyle(DSPressScale(scale: 0.94))
            .disabled(controller.current == nil && !controller.isBuffering)
            .help(controller.isPlaying ? "Pause" : "Play")
            .accessibilityLabel(controller.isBuffering ? "Buffering" : (controller.isPlaying ? "Pause" : "Play"))

            Spacer(minLength: gap)

            Button {
                Haptics.play(.skipNext)
                controller.next()
            } label: {
                Image(systemName: "forward.end.fill")
                    .scaledFont(size: skipGlyph, weight: .regular)
                    .frame(width: skipFrame, height: skipFrame)
                    .contentShape(Rectangle())
                    .playerGlyph()
                    .macHoverHighlight()
            }
            .buttonStyle(DSPressScale(scale: 0.9))
            .disabled(!controller.canPlayNext)
            .help("Next")
            .accessibilityLabel("Next track")

            Spacer(minLength: gap)

            Button {
                Haptics.play(.select)
                withAnimation(motionReduced ? nil : .spring(response: 0.28, dampingFraction: 0.8)) { controller.cycleRepeat() }
            } label: {
                PlayerToggleGlyph(active: controller.repeatMode != .off, rest: DS.Palette.textPrimary) {
                    Image(systemName: controller.repeatMode == .one ? "repeat.1" : "repeat")
                        .scaledFont(size: compact ? 19 : 21, weight: .semibold)
                        .contentTransition(motionReduced ? .identity : .symbolEffect(.replace))
                }
            }
            .buttonStyle(DSPressScale())
            .help("Repeat")
            .accessibilityLabel(repeatLabel)
            .accessibilityAddTraits(controller.repeatMode != .off ? .isSelected : [])
        }
        .foregroundStyle(DS.Palette.textPrimary)
        .padding(.horizontal, compact ? 0 : 18)
        .frame(maxWidth: 460)
    }

    var repeatLabel: String {
        switch controller.repeatMode {
        case .one: "Repeat one"
        case .all: "Repeat all"
        case .off: "Repeat off"
        }
    }

    @ViewBuilder
    var moreMenu: some View {
        #if os(macOS)
        Button {
            showMorePopover.toggle()
        } label: {
            moreGlyph
        }
        .buttonStyle(DSPressScale())
        .popover(isPresented: $showMorePopover, arrowEdge: .bottom) {
            if let current = controller.current {
                NowPlayingMorePopover(
                    entry: current,
                    isPresented: $showMorePopover,
                    showSpeedPitch: $showSpeedPitch,
                    showLyricsOffset: $showLyricsOffset,
                    showPipeline: $showPipeline,
                    showOutputDevice: $showOutputDevice
                )
            }
        }
        .help("More")
        .accessibilityLabel("More")
        #else
        Menu {
            if let current = controller.current {
                NowPlayingMoreMenuContent(
                    entry: current,
                    showSpeedPitch: $showSpeedPitch,
                    showLyricsOffset: $showLyricsOffset,
                    showPipeline: $showPipeline,
                    showOutputDevice: $showOutputDevice
                )
            }
        } label: {
            moreGlyph
        }
        .accessibilityLabel("More")
        // .fixed keeps the menu's top-to-bottom order even when it opens
        // upward from the lower half of the screen; the default .priority
        // flips the entire menu upside-down in that case.
        .menuOrder(.fixed)
        .help("More")
        #endif
    }

    /// A flat white ellipsis in a 44pt target, the streaming-app "more".
    private var moreGlyph: some View {
        Image(systemName: "ellipsis")
            .scaledFont(size: 20, weight: .bold)
            .foregroundStyle(DS.Palette.textPrimary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .playerGlyph()
    }

    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let mins = total / 60
        let secs = total % 60
        let hours = mins / 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, mins % 60, secs)
            : String(format: "%d:%02d", mins, secs)
    }

    func nerdLine(_ nerd: NerdStatsRec) -> String {
        // DSD's bit depth and sample rate in the nerd stats are the decimator's
        // output (1-bit, 176.4 kHz float), not the source's, so a DSD track
        // names its source format instead of those figures.
        var parts: [String] = []
        if let dsd = DsdTrackFormat.label(codec: nerd.codec, sourcePath: controller.current?.source) {
            parts.append(dsd)
        } else {
            parts.append(nerd.codec)
            if nerd.kbps > 0 { parts.append("\(nerd.kbps) kbps") }
            if nerd.bitDepth > 0 { parts.append("\(nerd.bitDepth)-bit") }
            if nerd.sampleRate > 0 { parts.append("\(nerd.sampleRate) Hz") }
        }
        if nerd.channels > 0 { parts.append("\(nerd.channels) ch") }
        if let source = controller.playbackSourceName { parts.append(source) }
        if controller.racingLossless { parts.append("Upgrading Quality") }
        if let gain = nerd.loudnessGainDb, gain != 0 {
            parts.append(String(format: "%+.1f dB", gain))
        }
        if let tier = controller.analysisTier, !tier.isEmpty { parts.append(tier) }
        if let sources = controller.analysisSources, !sources.isEmpty { parts.append(sources) }
        if let conf = controller.analysisConfidence { parts.append(String(format: "%.0f%% mix", conf * 100)) }
        if controller.smartMixInProgress && controller.isPlaying { parts.append("Automix") }
        // Only when the transition actually cued the track somewhere other than
        // the top — which is now the minority of transitions, so a non-nil value
        // is the interesting one.
        if let cue = controller.automixCueSeconds, cue > 0.05 {
            parts.append(String(format: "in at %@", QueueEntry.formatDuration(cue)))
        }
        return parts.joined(separator: " · ")
    }
}

private struct QualityCaption: View {
    @Environment(\.playbackMotionAllowed) private var motion
    let badge: PlaybackQualityBadge
    let reducedMotion: Bool

    @State private var active = false

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: badge.symbol).font(.system(size: 13, weight: .medium))
            Text(badge.title).font(.system(size: 12.5, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.82)
        }
    }

    var body: some View {
        label
        .foregroundStyle(.white.opacity(badge.premium ? 0.7 : 0.45))
        .opacity(badge.searching && active ? 0.48 : 1)
        .overlay {
            if badge.premium && motion && !reducedMotion {
                GeometryReader { area in
                    LinearGradient(colors: [.clear, .white.opacity(0.7), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .offset(x: area.size.width * (active ? 1 : -1))
                }
                .mask { label }
            }
        }
        .task(id: [badge.searching, badge.premium, reducedMotion, motion]) {
            active = false
            guard motion, !reducedMotion, badge.searching || badge.premium else { return }
            withAnimation(.easeInOut(duration: badge.searching ? 0.9 : 2.8)
                .repeatForever(autoreverses: badge.searching)) { active = true }
        }
    }
}

/// The player's scrubber, reading the playhead itself so a position tick
/// re-renders this slider rather than the whole Now Playing body.
struct NowPlayingScrubber: View {
    @Environment(PlaybackController.self) private var controller
    var onDraggingChanged: (Bool) -> Void

    var body: some View {
        ThinSlider(
            value: controller.position,
            maximum: controller.duration,
            mixing: controller.smartMixInProgress,
            transitionWindow: controller.smartTransitionWindow.flatMap { w in
                w.end > w.start ? w.start...w.end : nil
            },
            bestPartFraction: controller.bestPartMs.flatMap { ms in
                guard controller.duration > 0 else { return nil }
                let fraction = (Double(ms) / 1000.0) / controller.duration
                return fraction > 0 && fraction < 1 ? fraction : nil
            },
            onEditingChanged: { controller.seek(to: $0) },
            onDraggingChanged: onDraggingChanged
        )
    }
}

/// One of the scrubber's timestamps. `showTotalDuration == nil` is the elapsed
/// time; otherwise the trailing readout: remaining time by default, or the
/// track's total duration when `show_total_duration` is on — upstream's
/// `AppSettings.showTotalDuration`, which swaps the `-remaining` readout for
/// the full length so a listener planning around a track sees the number they
/// asked for. Its own view so only the text re-renders as the playhead moves.
struct PlayheadTimestamp: View {
    @Environment(PlaybackController.self) private var controller
    var showTotalDuration: Bool?

    var body: some View {
        Text(label)
    }

    private var label: String {
        guard let showTotalDuration else { return NowPlayingView.timestamp(controller.position) }
        guard controller.duration > 0 else { return "—" }
        if showTotalDuration { return NowPlayingView.timestamp(controller.duration) }
        return "-\(NowPlayingView.timestamp(max(0, controller.duration - controller.position)))"
    }
}
