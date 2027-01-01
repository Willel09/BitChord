import SwiftUI
import BitChordShared
#if os(macOS)
import AppKit
#endif

// Mac: click the cover art to enlarge it over the player, click again (or
// outside it, the close button, or Esc) to shrink it back into its slot.
#if os(macOS)
extension NowPlayingView {
    static let artZoomSpace = "bitchord.player.artZoom"

    /// Still art is what shows: a music video in the slot is not enlarged.
    var artZoomAvailable: Bool {
        controller.current != nil && !VideoPlayback.shared.showsVideo
    }

    /// `pausedScale`: how far the art is drawn shrunk inside its slot while
    /// paused (the card and the banner shrink by different amounts).
    func artZoomSource(pausedScale: CGFloat) -> MacArtZoomSource {
        MacArtZoomSource(
            available: artZoomAvailable,
            shown: artZoomShown,
            title: controller.current?.title ?? String(localized: "Nothing playing"),
            onFrame: { artZoomSourceFrame = $0; artZoomSourcePausedScale = pausedScale },
            toggle: { toggleArtZoom() }
        )
    }

    func toggleArtZoom() {
        if artZoomShown { closeArtZoom() } else { openArtZoom() }
    }

    func openArtZoom() {
        guard artZoomAvailable, !artZoomShown else { return }
        // Mounted collapsed onto the sleeve; the overlay's onAppear expands it
        // in a second transaction so the frame has a start to animate from.
        artZoomExpanded = false
        artZoomShown = true
    }

    func closeArtZoom() {
        guard artZoomShown else { return }
        withAnimation(artZoomAnimation, completionCriteria: .logicallyComplete) {
            artZoomExpanded = false
        } completion: {
            if !artZoomExpanded { artZoomShown = false }
        }
    }

    var artZoomAnimation: Animation {
        motionReduced ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.86)
    }

    /// Where the sleeve is drawn, in the player's coordinate space. The
    /// paused sleeve is drawn shrunk inside its layout slot.
    func artZoomSourceRect(drawnScale: CGFloat) -> CGRect {
        let frame = artZoomSourceFrame
        guard drawnScale != 1, frame.width > 0 else { return frame }
        return frame.insetBy(dx: frame.width * (1 - drawnScale) / 2, dy: frame.height * (1 - drawnScale) / 2)
    }

    @ViewBuilder
    func artZoomOverlay(in size: CGSize) -> some View {
        if artZoomShown, let entry = controller.current {
            let reduced = motionReduced
            let caption: CGFloat = 60
            let side = max(160, min(size.width - 96, size.height - 140 - caption))
            let target = CGRect(
                x: (size.width - side) / 2,
                y: max(56, (size.height - side - caption) / 2),
                width: side, height: side
            )
            let source = artZoomSourceRect(drawnScale: controller.isPlaying || motionReduced || !PlayerArtMotion.enabled ? 1 : artZoomSourcePausedScale)
            let open = artZoomExpanded
            // Reduce Motion: no travel, the enlarged card cross-fades in place.
            let rect = (open || reduced || source.width <= 0) ? target : source
            let radius: CGFloat = open ? 14 : PlayerArtStyle.radius
            ZStack(alignment: .topLeading) {
                Color.black.opacity(open ? 0.62 : 0)
                    .contentShape(.rect)
                    .onTapGesture { closeArtZoom() }
                    .accessibilityHidden(true)

                MacArtZoomCard(entry: entry, baseSide: max(1, artZoomSourceFrame.width), side: side)
                    .frame(width: rect.width, height: rect.height)
                    .clipShape(.rect(cornerRadius: radius, style: .continuous))
                    .shadow(color: .black.opacity(open ? 0.55 : 0.3), radius: open ? 40 : 14, y: open ? 18 : 6)
                    .contentShape(.rect(cornerRadius: radius, style: .continuous))
                    .onTapGesture { closeArtZoom() }
                    .pointerStyle(.link)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Shrink cover art")
                    .accessibilityValue(entry.title)
                    .accessibilityAction { closeArtZoom() }

                VStack(spacing: 4) {
                    Text(entry.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                    ArtistCreditText(
                        credit: entry.artist, artistId: entry.artistId,
                        font: .headline, color: .white.opacity(0.7)
                    ) { artist in
                        closeArtZoom()
                        appModel.openArtist(named: artist.name, knownId: artist.browseId)
                    }
                }
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .frame(width: max(side, 320))
                .position(x: target.midX, y: target.maxY + 18 + caption / 2 - 8)
                .opacity(open ? 1 : 0)
                .allowsHitTesting(open)
                .accessibilityHidden(!open)

                Button { closeArtZoom() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.45), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PlayerPressStyle())
                .help("Shrink cover art")
                .accessibilityLabel("Shrink cover art")
                .position(x: target.maxX - 22, y: target.minY + 22)
                .opacity(open ? 1 : 0)
            }
            .frame(width: size.width, height: size.height)
            .opacity(reduced && !open ? 0 : 1)
            .onAppear {
                withAnimation(artZoomAnimation) { artZoomExpanded = true }
            }
            .onChange(of: artZoomAvailable) { _, available in
                if !available { closeArtZoom() }
            }
            .onChange(of: pane) { _, _ in closeArtZoom() }
        }
    }
}

/// Makes a player sleeve the click target that enlarges it.
struct MacArtZoomSource: ViewModifier {
    var available: Bool
    var shown: Bool
    var title: String
    var onFrame: (CGRect) -> Void
    var toggle: () -> Void

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(NowPlayingView.artZoomSpace))
            } action: { onFrame($0) }
            // The enlarged card stands in for the sleeve while it is up, and
            // lands back on it exactly when it closes.
            .opacity(shown ? 0 : 1)
            .artHoverLift(available && !shown)
            .contentShape(.rect)
            .onTapGesture {
                guard available else { return }
                toggle()
            }
            .accessibilityAddTraits(available ? .isButton : [])
            .accessibilityLabel(
                available ? (shown ? Text("Shrink cover art") : Text("Enlarge cover art")) : Text(verbatim: title)
            )
            .accessibilityValue(available ? Text(verbatim: title) : Text(verbatim: ""))
            .accessibilityAction {
                guard available else { return }
                toggle()
            }
    }
}

/// The enlarged cover: the sleeve's own (already cached) picture first, so
/// there is never an empty frame, then a sharper copy at the enlarged size
/// fades over it once it has loaded.
private struct MacArtZoomCard: View {
    let entry: QueueEntry
    let baseSide: CGFloat
    let side: CGFloat
    @State private var sharp: PlatformImage?

    private var sharpURL: String? {
        guard entry.artworkData == nil, let url = entry.thumbnailUrl else { return nil }
        let pixels = Int((side * PlatformScale.current).rounded())
        return SharedArtwork.sized(url, min(2048, pixels)) ?? url
    }

    var body: some View {
        ZStack {
            ArtworkView(
                url: entry.thumbnailUrl,
                data: entry.artworkData,
                // Embedded bytes decode synchronously, so they can go straight
                // to the big size; a URL reuses the sleeve's cached size.
                side: entry.artworkData != nil ? side : baseSide,
                remoteId: EmbeddedArtwork.trackId(of: entry),
                fill: true
            )
            if let sharp {
                Image(nsImage: sharp)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: sharp != nil)
        .task(id: sharpURL) {
            sharp = nil
            guard let sharpURL else { return }
            let image = await ArtworkCache.shared.load(sharpURL)
            guard !Task.isCancelled else { return }
            sharp = image
        }
        .accessibilityHidden(true)
    }
}
#endif
