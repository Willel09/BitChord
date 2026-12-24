import SwiftUI

// The Personal DJ's shared pieces: which chapter is playing, skipping to the
// next one, chapter names, and the glowing orb the DJ surfaces draw.

extension PlaybackController {
    /// The chapters of the DJ set that is playing, else empty.
    var djChapters: [DJSet.Chapter] {
        guard state != .stopped, current?.fromAutoplay != true else { return [] }
        return DJSet.chapters(in: playbackContextID)
    }

    var djCurrentChapter: DJSet.Chapter? {
        guard let order = current?.contextOrder else { return nil }
        return djChapters.first { $0.orders.contains(order) }
    }

    /// Queue position of the first track of the next chapter, if any.
    var djNextVibeIndex: Int? {
        DJSet.nextVibeIndex(in: queue, after: playingIndex, chapters: djChapters)
    }

    /// The chapter after the playing one.
    var djNextChapter: DJSet.Chapter? {
        guard let index = djNextVibeIndex, let order = queue[index].contextOrder else { return nil }
        return djChapters.first { $0.orders.contains(order) }
    }

    /// Jumps to the next chapter (mixing in when Automix can).
    func skipToNextDJVibe() {
        // Recheck the live queue; a natural handoff may have just happened.
        guard pendingSkip?.generation != playGeneration, let target = djNextVibeIndex else { return }
        if nextPlayableIndex(after: playingIndex) == target {
            next()
        } else {
            noteLocalIntent()
            loadCurrent(target, mixFromPlaying: canMixUnarmedSkip)
        }
    }
}

extension DJSet.Vibe {
    var title: LocalizedStringKey {
        switch self {
        case .replay: "In rotation"
        case .favourites: "Your favourites"
        case .discovery: "Fresh finds"
        case .onDevice: "On this device"
        }
    }

    var symbol: String {
        switch self {
        case .replay: "clock.arrow.circlepath"
        case .favourites: "heart.fill"
        case .discovery: "sparkle.magnifyingglass"
        case .onDevice: "music.note.house"
        }
    }

    /// Each chapter tints the orb its own way.
    var colors: [Color] {
        switch self {
        case .replay: [.cyan, Color(red: 0.38, green: 0.62, blue: 1)]
        case .favourites: [Color(red: 1, green: 0.41, blue: 0.55), Color(red: 1, green: 0.68, blue: 0.79)]
        case .discovery: [.mint, Color(red: 0.41, green: 1, blue: 0.57)]
        case .onDevice: [.orange, .yellow]
        }
    }
}

/// Reuse the same baked texture for both layers. No frame timer or live shader.
struct DJOrb: View {
    let vibe: DJSet.Vibe?
    let visible: Bool
    let active: Bool
    @Environment(\.backdropMotionAllowed) private var motionAllowed

    var body: some View {
        let art = Image("DJOrb-\(vibe?.rawValue ?? "idle")").resizable().scaledToFit()
        ZStack {
            if visible && motionAllowed {
                SpinningOrb(art: art, active: active)
                    .id(active)
            } else {
                art
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct SpinningOrb<Art: View>: View {
        let art: Art
        let active: Bool
        @State private var turn = false
        @State private var pulse = false

        var body: some View {
            ZStack {
                art.scaleEffect(x: pulse ? 1.09 : 0.86, y: pulse ? 0.86 : 1.09)
                    .rotationEffect(.degrees(turn ? -360 : 0))
                    .opacity(pulse ? 0.65 : 0.36)
                art.scaleEffect(x: pulse ? 0.92 : 1.04, y: pulse ? 1.04 : 0.92)
                    .rotationEffect(.degrees(turn ? 720 : 0))
            }
            .onAppear {
                withAnimation(.linear(duration: active ? 24 : 56).repeatForever(autoreverses: false)) {
                    turn = true
                }
                withAnimation(.easeInOut(duration: active ? 1.8 : 4).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
        }
    }
}

/// The player's DJ button: shown while a DJ set plays; tap for the next
/// chapter. Reads "DJ" with the next chapter's name as its hint.
struct DJSwitchButton: View {
    @Environment(PlaybackController.self) private var controller
    var compact = false

    var body: some View {
        if !controller.djChapters.isEmpty {
            Button {
                Haptics.play(.select)
                controller.skipToNextDJVibe()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                        .font(.system(size: compact ? 12 : 13, weight: .bold))
                    Text("DJ")
                        .font(.system(size: compact ? 13 : 14, weight: .heavy))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(height: compact ? 28 : 32)
                .background {
                    Capsule().fill(LinearGradient(
                        colors: controller.djCurrentChapter?.vibe.colors ?? DJSet.Vibe.replay.colors,
                        startPoint: .leading, endPoint: .trailing))
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(DSPressScale())
            .disabled(controller.djNextVibeIndex == nil)
            .opacity(controller.djNextVibeIndex == nil ? 0.5 : 1)
            .help(controller.djNextVibeIndex == nil ? "Last chapter of this DJ set" : "Switch it up: next DJ chapter")
            .accessibilityLabel("DJ, switch to the next chapter")
        }
    }
}
