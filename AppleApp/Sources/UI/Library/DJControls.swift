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

struct TrackDissolve: ViewModifier {
    let track: String?
    @Environment(\.backdropMotionAllowed) private var motionAllowed

    func body(content: Content) -> some View {
        ZStack(alignment: .leading) {
            content.id(track).transition(.opacity)
        }
        .animation(motionAllowed ? .easeInOut(duration: 0.38) : nil, value: track)
    }
}

/// The rotation survives song, chapter and transport changes. Only the baked
/// texture crossfades, keeping the beads aligned as the palette changes.
struct DJOrb: View {
    let vibe: DJSet.Vibe?
    let visible: Bool
    let active: Bool
    @Environment(\.backdropMotionAllowed) private var motionAllowed
    @Environment(PlaybackController.self) private var controller
    @State private var beat = false

    private struct Sync: Equatable {
        let source: String
        let rate: Double
        let planned: Bool
    }

    private var sync: Sync? {
        guard visible, motionAllowed, active, controller.isPlaying,
              let id = controller.engineLoadedId, id == controller.current?.id,
              let path = controller.loadedSourcePath else { return nil }
        return Sync(source: path, rate: controller.playbackRate, planned: controller.pendingAutomixPlan != nil)
    }

    var body: some View {
        let clock = sync
        ZStack {
            Image("DJOrb-\(vibe?.rawValue ?? "idle")")
                .resizable().scaledToFit()
                .id(vibe)
                .transition(.opacity)
        }
        .animation(motionAllowed ? .easeInOut(duration: 0.85) : nil, value: vibe)
        .modifier(Drift(moving: visible && motionAllowed, active: active))
        .scaleEffect(active ? 1 : 0.81)
        .animation(motionAllowed ? .smooth(duration: 0.62) : nil, value: active)
        .scaleEffect(beat ? 1.075 : 1)
        .animation(motionAllowed ? .easeOut(duration: beat ? 0.075 : 0.23) : nil, value: beat)
        .task(id: clock) {
            beat = false
            if let clock { await followBeats(clock) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Sleep until the next onset. Re-anchor to the playhead after each pulse
    /// so skips, seeks and rate adjustments cannot accumulate drift.
    private func followBeats(_ clock: Sync) async {
        var times: [Double] = []
        for delay in [0, 2, 5, 10, 20] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            times = cachedBeatTimes(source: clock.source)
            if !times.isEmpty { break }
        }
        guard !times.isEmpty, clock.rate.isFinite, clock.rate > 0 else { return }
        while !Task.isCancelled {
            let now = controller.livePosition(at: .now)
            var low = 0, high = times.count
            while low < high {
                let mid = (low + high) / 2
                if times[mid] <= now { low = mid + 1 } else { high = mid }
            }
            let next = low < times.count ? times[low] : Double.infinity
            let wait = (next - now) / clock.rate
            try? await Task.sleep(for: .seconds(min(1, max(0.01, wait))))
            guard !Task.isCancelled else { return }
            guard wait <= 1, abs(controller.livePosition(at: .now) - next) < 0.1 else { continue }
            beat = true
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            beat = false
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private struct Drift: ViewModifier {
        let moving: Bool
        let active: Bool
        @State private var turn = false
        @State private var breathe = false

        func body(content: Content) -> some View {
            if moving {
                content
                    .rotationEffect(.degrees(turn ? 360 : 0))
                    .scaleEffect(breathe ? (active ? 1.015 : 1.06) : 0.98)
                    .offset(y: active ? 0 : (breathe ? -3 : 3))
                    .animation(.smooth(duration: 0.62), value: active)
                    .onAppear {
                        withAnimation(.linear(duration: 38).repeatForever(autoreverses: false)) { turn = true }
                        withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { breathe = true }
                    }
                    .onDisappear { turn = false; breathe = false }
            } else {
                content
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
