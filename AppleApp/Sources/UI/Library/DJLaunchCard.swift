import SwiftUI

struct DJLaunchCard: View {
    var inPopover = false
    @State private var visible = false
    @Environment(PlaybackController.self) private var controller
    @Environment(AuthController.self) private var auth
    @State private var preparing = false
    @State private var noTracks = false

    private var chapters: [DJSet.Chapter] { controller.djChapters }
    private var currentChapter: DJSet.Chapter? { controller.djCurrentChapter }
    private var playing: Bool { controller.state == .playing || controller.state == .buffering }
    private var live: Bool { !chapters.isEmpty }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.04, green: 0.05, blue: 0.07)
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
                .overlay(alignment: .topTrailing) {
                    ZStack {
                        DJOrb(vibe: currentChapter?.vibe, visible: inPopover || visible,
                              active: live && playing)
                        ZStack {
                            if live, let track = controller.current {
                                ArtworkView(entry: track, side: 82)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                                    .accessibilityHidden(true)
                            }
                        }
                        .modifier(TrackDissolve(track: live ? controller.current?.id : nil))
                    }
                    .frame(width: 264, height: 264)
                    .offset(x: 30, y: -26)
                }

            VStack(alignment: .leading, spacing: 10) {
                if let currentChapter {
                    Label(currentChapter.vibe.title, systemImage: currentChapter.vibe.symbol)
                        .modifier(TrackDissolve(track: currentChapter.vibe.rawValue))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(.white.opacity(0.14), in: Capsule())
                } else {
                    Text("Personal")
                        .font(.caption.weight(.bold))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text("DJ")
                    .font(.system(size: 64, weight: .black, design: .rounded))
                    .tracking(-2)
                    .accessibilityLabel("Personal DJ")
                    .accessibilityAddTraits(.isHeader)
                description
                    .modifier(TrackDissolve(track: live ? controller.current?.id : nil))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2)
                    .shadow(color: .black, radius: 3)
                    .frame(maxWidth: 260, alignment: .leading)

                if live {
                    HStack(spacing: 4) {
                        ForEach(chapters) { chapter in
                            Capsule()
                                .fill(currentChapter == chapter ? Color.white : .white.opacity(0.24))
                                .frame(height: 3)
                        }
                    }
                    .padding(.top, 4)
                    .accessibilityHidden(true)
                }

                HStack(alignment: .center, spacing: 12) {
                    switchButton
                    Spacer(minLength: 0)
                    playButton
                }
                .padding(.top, 4)
            }
            .foregroundStyle(.white)
            .padding(18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 300)
        .onScrollVisibilityChange(threshold: 0.25) { visible = $0 }
        .onDisappear { visible = false }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .task(id: preparing) {
            if preparing { await prepareSet() }
        }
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
                    Text(next.vibe.title)
                } icon: {
                    Image(systemName: "forward.end.fill")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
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
