import SwiftUI

struct DJLaunchCard: View {
    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @State private var preparing = false
    @State private var noTracks = false

    private let accent = Color(red: 1, green: 0.81, blue: 0.48)
    private let ink = Color(red: 0.12, green: 0.08, blue: 0.05)

    private var chapters: [DJSet.Chapter] {
        guard controller.state != .stopped, controller.current?.fromAutoplay != true else { return [] }
        return DJSet.chapters(in: controller.playbackContextID)
    }

    private var currentChapter: DJSet.Chapter? {
        guard let order = controller.current?.contextOrder else { return nil }
        return chapters.first { $0.orders.contains(order) }
    }

    private var nextVibeIndex: Int? {
        DJSet.nextVibeIndex(in: controller.queue, after: controller.playingIndex, chapters: chapters)
    }

    private var playing: Bool { controller.state == .playing || controller.state == .buffering }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    if let currentChapter {
                        Label(currentChapter.vibe.title, systemImage: currentChapter.vibe.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    Text("Personal DJ")
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    description
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                artwork
                    .accessibilityHidden(true)
            }

            if !chapters.isEmpty {
                HStack(spacing: 4) {
                    ForEach(chapters) { chapter in
                        Capsule()
                            .fill(currentChapter == chapter ? accent : .white.opacity(0.24))
                            .frame(height: 3)
                    }
                }
                .accessibilityHidden(true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(
                    colors: [ink, Color(red: 0.32, green: 0.18, blue: 0.13)],
                    startPoint: .bottomLeading, endPoint: .topTrailing
                ))
                .overlay {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(accent.opacity(0.22))
                }
        }
        .task(id: preparing) {
            if preparing { await prepareSet() }
        }
    }

    private var description: Text {
        if !chapters.isEmpty, let track = controller.current {
            if track.artist.isEmpty { return Text(track.title) }
            return Text("\(track.title) · \(track.artist)")
        }
        if noTracks { return Text("No tracks are available right now. Try again when you’re online or have music on this device.") }
        return Text("Old favourites, recent plays, and something new to get into.")
    }

    private var artwork: some View {
        ZStack {
            ForEach([68.0, 54, 40, 26], id: \.self) { diameter in
                Circle()
                    .strokeBorder(accent.opacity(0.35), lineWidth: 1)
                    .frame(width: diameter, height: diameter)
            }
            Image(systemName: "waveform")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(accent)
            if !chapters.isEmpty, let track = controller.current {
                ArtworkView(entry: track, side: 46)
                    .clipShape(Circle())
            }
        }
        .frame(width: 68, height: 68)
    }

    @ViewBuilder
    private var actions: some View {
        if preparing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(accent).accessibilityHidden(true)
                Text("Building your set…").font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: 44)
        } else {
            Button {
                if chapters.isEmpty {
                    noTracks = false
                    preparing = true
                } else {
                    controller.togglePlayPause()
                }
            } label: {
                primaryLabel
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 15)
                    .frame(minHeight: 44)
                    .foregroundStyle(ink)
                    .background(accent, in: Capsule())
            }
            .buttonStyle(.plain)

            if nextVibeIndex != nil {
                Button {
                    // Recheck the live queue; a natural handoff may have just happened.
                    guard controller.pendingSkip?.generation != controller.playGeneration,
                          let target = self.nextVibeIndex else { return }
                    if controller.nextPlayableIndex(after: controller.playingIndex) == target {
                        controller.next()
                    } else {
                        controller.noteLocalIntent()
                        controller.loadCurrent(target, mixFromPlaying: controller.canMixUnarmedSkip)
                    }
                } label: {
                    Label("Next vibe", systemImage: "forward.end.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Capsule().strokeBorder(.white.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Skip to the next chapter of your DJ set")
            }
        }
    }

    @ViewBuilder
    private var primaryLabel: some View {
        if chapters.isEmpty {
            if noTracks { Label("Try again", systemImage: "arrow.clockwise") }
            else { Label("Play DJ set", systemImage: "play.fill") }
        } else if playing {
            Label("Pause", systemImage: "pause.fill")
        } else {
            Label("Resume", systemImage: "play.fill")
        }
    }

    private func prepareSet() async {
        defer { preparing = false }
        let account = PageSession.generation()
        // Only another collection the user started meanwhile cancels the
        // set. playGeneration (every track change) and the context revision
        // (every continuation page) also moved while music played, so a set
        // built then was thrown away without a word.
        let context = controller.playbackContextID
        let set = await DJSetLoader.load(signedIn: auth.signedIn)
        guard !Task.isCancelled, account == PageSession.generation(),
              context == controller.playbackContextID else { return }
        guard !set.entries.isEmpty else { noTracks = true; return }
        controller.play(set.entries, context: String(localized: "Personal DJ"), contextID: set.contextID)
    }
}

private extension DJSet.Vibe {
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
}
