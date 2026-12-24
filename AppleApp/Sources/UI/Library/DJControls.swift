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
        case .replay: [Color(red: 0.11, green: 0.84, blue: 0.62), Color(red: 0.12, green: 0.45, blue: 0.98), Color(red: 0.55, green: 0.30, blue: 0.98)]
        case .favourites: [Color(red: 1.0, green: 0.36, blue: 0.52), Color(red: 0.98, green: 0.62, blue: 0.20), Color(red: 0.62, green: 0.26, blue: 0.95)]
        case .discovery: [Color(red: 0.25, green: 0.90, blue: 0.98), Color(red: 0.36, green: 0.98, blue: 0.48), Color(red: 0.18, green: 0.36, blue: 0.98)]
        case .onDevice: [Color(red: 0.98, green: 0.80, blue: 0.30), Color(red: 0.98, green: 0.45, blue: 0.25), Color(red: 0.30, green: 0.70, blue: 0.98)]
        }
    }
}

/// Soft coloured light drifting behind the DJ. Radial gradients (no blur
/// filter) blended additively; it moves only while `animating` and the
/// system allows motion, at 20 fps, and stands still otherwise.
struct DJOrb: View {
    var colors: [Color]
    var animating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var visible = false

    var body: some View {
        let moving = animating && visible && !reduceMotion && !lowPower
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !moving)) { context in
            let t = moving ? context.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { proxy in
                let side = max(proxy.size.width, proxy.size.height)
                ZStack {
                    ForEach(Array(colors.prefix(3).enumerated()), id: \.offset) { index, color in
                        let phase = Double(index) * 2.1
                        let speed = 0.23 + Double(index) * 0.07
                        Circle()
                            .fill(RadialGradient(colors: [color.opacity(0.95), color.opacity(0.35), color.opacity(0)],
                                                 center: .center, startRadius: 0, endRadius: side * 0.42))
                            .frame(width: side * 0.84, height: side * 0.84)
                            .offset(x: cos(t * speed + phase) * side * 0.16,
                                    y: sin(t * speed * 1.3 + phase) * side * 0.12)
                            .scaleEffect(1 + 0.08 * sin(t * speed * 0.8 + phase))
                            .blendMode(.plusLighter)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .compositingGroup()
        .onAppear { visible = true }
        .onDisappear { visible = false }
        // Home keeps the card in a plain VStack, so scrolling it away never
        // calls onDisappear; stop drawing frames once it is off screen.
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
