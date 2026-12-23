import SwiftUI

/// Settings ▸ Appearance ▸ Now Playing Style (Mac).
enum NowPlayingStyle: String, CaseIterable, Identifiable {
    case classic
    case lockScreen = "lock"

    static let key = "now_playing_style"
    static let clockKey = "lock_screen_clock"
    static let defaultStyle: NowPlayingStyle = .lockScreen
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .classic: "Classic"
        case .lockScreen: "Lock Screen"
        }
    }

    /// The lock-screen composition needs room for the clock, the card and
    /// the capsule; smaller windows keep the classic player.
    static let minimumSize = CGSize(width: 720, height: 560)
}

#if os(macOS)
extension NowPlayingView {
    func usesLockScreenPlayer(size: CGSize) -> Bool {
        nowPlayingStyleRaw == NowPlayingStyle.lockScreen.rawValue
            && size.width >= NowPlayingStyle.minimumSize.width
            && size.height >= NowPlayingStyle.minimumSize.height
    }

    /// The Mac's lock-screen look: the cover enlarged and alive behind
    /// everything, a big metallic clock, the sharp cover card and a glass
    /// mini-player capsule under it. Lyrics and Up Next take the card's
    /// place over the same backdrop.
    func lockScreenPlayer(size: CGSize) -> some View {
        let h = size.height, w = size.width
        let side = min(w * LockScreenMetrics.cardWidthShare, h * LockScreenMetrics.cardHeightShare)
        let capsuleWidth = min(max(LockScreenMetrics.capsuleMinWidth, side * LockScreenMetrics.capsuleShare), w - 48)
        return ZStack {
            LivingArtBackdrop(
                entry: controller.current,
                isPlaying: controller.isPlaying,
                still: controller.canvasURL == nil && !videoShowing,
                clearWidth: pane == .main ? side : 0
            )
            VStack(spacing: 0) {
                Spacer(minLength: 44)
                Group {
                    switch pane {
                    case .main:
                        VStack(spacing: h * 0.022) {
                            if lockClockShown { VisibleLockClock(height: h) }
                            artworkStage(side: side, collapsed: false)
                        }
                    case .lyrics:
                        desktopLyricsPane
                            .frame(width: min(w * 0.62, 900))
                            .frame(maxHeight: .infinity)
                            .overlay(alignment: .topTrailing) { lyricsToolsButton }
                            .transition(.opacity)
                    case .queue:
                        UpNextPane(onOpenLyrics: { pane = .lyrics })
                            .padding(.vertical, 12)
                            .frame(width: min(w * 0.5, 640))
                            .frame(maxHeight: .infinity)
                            .lockGlass(radius: DS.Metrics.panelRadius, tint: LockScreenPalette.shared.tint[1])
                            .padding(.vertical, 8)
                            .transition(.opacity)
                    }
                }
                .frame(maxHeight: pane == .main ? nil : .infinity)
                LockScreenCapsule(view: self)
                    .frame(width: capsuleWidth)
                    .padding(.top, pane == .main ? 0 : 16)
                Spacer(minLength: h * 0.06)
            }
            .frame(width: w, height: h)
        }
        .animation(.easeInOut(duration: 0.25), value: pane)
    }
}

private struct VisibleLockClock: View {
    let height: CGFloat
    @Environment(\.windowVisibleForClock) private var visible

    var body: some View {
        if visible {
            TimelineView(.everyMinute) { context in
                LockScreenClock(height: height, date: context.date)
            }
        } else {
            LockScreenClock(height: height)
        }
    }
}

/// The glass mini-player under the card: title and artist, the scrubber
/// with small times, transport, and the lyrics and Up Next switches.
private struct LockScreenCapsule: View {
    let view: NowPlayingView
    @Environment(PlaybackController.self) private var controller
    @Environment(AppModel.self) private var appModel
    @Environment(AuthController.self) private var auth

    var body: some View {
        let tint = LockScreenPalette.shared.tint
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                // Mirrors the plus on the right so the title stays centred.
                Color.clear.frame(width: 32, height: 32)
                VStack(spacing: 1) {
                    Marquee {
                        Text(controller.current?.title ?? String(localized: "Nothing playing"))
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(height: 18)
                    ArtistCreditText(
                        credit: controller.current?.artist ?? "",
                        artistId: controller.current?.artistId,
                        font: .system(size: 12, weight: .medium),
                        color: .white.opacity(0.68)
                    )
                }
                .frame(maxWidth: .infinity)
                if auth.signedIn, let vid = controller.current?.videoId {
                    Button {
                        appModel.playlistPicker = PlaylistPickerRequest(
                            videoId: vid, title: controller.current?.title ?? ""
                        )
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(DSPressScale(scale: 0.9))
                    .help("Add to Playlist")
                    .accessibilityLabel("Add to Playlist")
                } else {
                    Color.clear.frame(width: 32, height: 32)
                }
            }

            HStack(spacing: 8) {
                PlayheadTimestamp(showTotalDuration: nil)
                    .frame(minWidth: 30, alignment: .leading)
                NowPlayingScrubber(onDraggingChanged: { _ in })
                    .tint(.white)
                PlayheadTimestamp(showTotalDuration: false)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))

            HStack(spacing: 0) {
                paneButton(.lyrics, glyph: "quote.bubble", label: "Lyrics")
                Spacer(minLength: 0)
                transportButton("backward.fill", label: "Previous", enabled: controller.canPlayPrevious) {
                    controller.previous()
                }
                Button { controller.togglePlayPause() } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 52, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DSPressScale(scale: 0.9))
                .help(controller.isPlaying ? "Pause" : "Play")
                .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                transportButton("forward.fill", label: "Next", enabled: controller.canPlayNext) {
                    controller.next()
                }
                Spacer(minLength: 0)
                paneButton(.queue, glyph: "list.bullet", label: "Up Next")
            }
            .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .lockGlass(radius: LockScreenMetrics.capsuleRadius, tint: tint[1])
    }

    private func transportButton(_ glyph: String, label: LocalizedStringKey, enabled: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: glyph)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
                .macHoverHighlight()
        }
        .buttonStyle(DSPressScale(scale: 0.9))
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func paneButton(_ target: PlayerPane, glyph: String, label: LocalizedStringKey) -> some View {
        let selected = view.pane == target
        return Button {
            view.pane = selected ? .main : target
        } label: {
            Image(systemName: glyph)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? .white : .white.opacity(0.6))
                .frame(width: 32, height: 32)
                .background(Circle().fill(.white.opacity(selected ? 0.18 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale(scale: 0.9))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#endif
