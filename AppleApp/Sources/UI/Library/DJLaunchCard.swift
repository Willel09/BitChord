import SwiftUI

struct DJLaunchCard: View {
    var inPopover = false
    @State private var visible = false
    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @State private var preparing = false
    @State private var noTracks = false
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var chapters: [DJSet.Chapter] { controller.djChapters }
    private var currentChapter: DJSet.Chapter? { controller.djCurrentChapter }
    private var playing: Bool { controller.state == .playing || controller.state == .buffering }
    private var live: Bool { !chapters.isEmpty }

    /// Room for the text column and the full orb side by side. Narrower cards
    /// give the orb a row with the title, so it never sits behind the text.
    private var wide: Bool { width >= 540 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            kicker
            if wide {
                wordmark
            } else {
                HStack(spacing: 0) {
                    wordmark
                    Spacer(minLength: 0)
                    // The halo around the ball may reach into the card's padding.
                    orb(side: min(210, max(130, width - 150)))
                        .padding(.vertical, -12)
                        .padding(.trailing, -14)
                }
            }
            description
                .modifier(TrackDissolve(track: live ? controller.current?.id : nil))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: wide ? 260 : .infinity, alignment: .leading)

            if live {
                HStack(spacing: 4) {
                    ForEach(chapters) { chapter in
                        Capsule()
                            .fill(currentChapter == chapter ? Color.white : .white.opacity(0.24))
                            .frame(height: 3)
                    }
                }
                .padding(.top, 4)
                .frame(maxWidth: wide ? 260 : .infinity)
                .accessibilityHidden(true)
            }

            // At accessibility text sizes the chapter name needs the whole width.
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        switchButton
                        playButton.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        switchButton
                        Spacer(minLength: 0)
                        playButton
                    }
                }
            }
            .padding(.top, 4)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .bottomLeading)
        .background {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.07)
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
            }
        }
        .overlay(alignment: .topTrailing) {
            if wide { orb(side: 264).offset(x: 30, y: -26) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onScrollVisibilityChange(threshold: 0.25) { visible = $0 }
        .onDisappear { visible = false }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .task(id: preparing) {
            if preparing { await prepareSet() }
        }
    }

    private func orb(side: CGFloat) -> some View {
        ZStack {
            DJOrb(vibe: currentChapter?.vibe, visible: inPopover || visible,
                  active: live && playing)
            ZStack {
                if live, let track = controller.current {
                    ArtworkView(entry: track, side: (side * 0.31).rounded())
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                        .accessibilityHidden(true)
                }
            }
            .modifier(TrackDissolve(track: live ? controller.current?.id : nil))
        }
        .frame(width: side, height: side)
    }

    /// The line above "DJ": the chapter now playing, or "Personal".
    @ViewBuilder
    private var kicker: some View {
        if let currentChapter {
            Label(currentChapter.vibe.title, systemImage: currentChapter.vibe.symbol)
                .modifier(TrackDissolve(track: currentChapter.vibe.rawValue))
                .font(.caption.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minHeight: 26)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
        } else {
            Text("Personal")
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var wordmark: some View {
        Text("DJ")
            .font(.system(size: 64, weight: .black, design: .rounded))
            .tracking(-2)
            .fixedSize()
            .accessibilityLabel("Personal DJ")
            .accessibilityAddTraits(.isHeader)
    }

    private var description: Text {
        if preparing { return Text("Building your set…") }
        if live, let track = controller.current {
            if track.artist.isEmpty { return Text(track.title) }
            return Text("\(track.title) · \(track.artist.shownArtist)")
        }
        if noTracks { return Text("No tracks are available right now. Try again when you’re online or have music on this device.") }
        return Text("Music picked for you: what's in rotation, your favourites and something new.")
    }

    /// "Switch it up": the next chapter, named.
    @ViewBuilder
    private var switchButton: some View {
        if let next = controller.djNextChapter {
            Button {
                Haptics.play(.select)
                controller.skipToNextDJVibe()
            } label: {
                Label {
                    // One line, shrunk if need be, so it stays inside the outline.
                    Text(next.vibe.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } icon: {
                    Image(systemName: "forward.end.fill")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(Capsule().strokeBorder(.white.opacity(0.4)))
                .contentShape(Capsule())
            }
            .buttonStyle(DSPressScale())
            .accessibilityLabel(Text("Switch to \(Text(next.vibe.title))"))
            .accessibilityHint("Skips to the next chapter of your DJ set")
        }
    }

    private var playButton: some View {
        Button {
            if preparing { return }
            if live {
                controller.togglePlayPause()
            } else {
                noTracks = false
                preparing = true
            }
        } label: {
            ZStack {
                Circle().fill(.white)
                if preparing {
                    ProgressView().controlSize(.small).tint(.black)
                } else {
                    Image(systemName: live && playing ? "pause.fill" : (noTracks ? "arrow.clockwise" : "play.fill"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.black)
                        .offset(x: live && playing || noTracks ? 0 : 2)
                }
            }
            .frame(width: 56, height: 56)
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        }
        .buttonStyle(DSPressScale())
        .accessibilityLabel(live ? (playing ? "Pause DJ" : "Resume DJ") : (noTracks ? "Try again" : "Play DJ"))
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
