import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The shelves Speed Dial is drawn from, by the titles YouTube gives them.
///
/// Port of upstream `SPEED_DIAL_SOURCE_TITLES` (SpeedDialShelf.kt). YouTube
/// Music's apps replaced Listen again with Speed dial: the same picks of what
/// the account plays most — songs, albums, artists, playlists — laid out as a
/// grid. The web feed this app reads still sends that shelf as Listen again,
/// so that is Speed dial's source; a shelf YouTube already calls Speed dial is
/// taken too, should the web feed start sending one. Matched whole and
/// case-blind in the languages they have been seen in, as Home matches its
/// other named shelves: the feed marks them no other way.
private let speedDialSourceTitles = [
    "Speed dial",
    "Panggilan cepat",
    "Quay số nhanh",
    "スピードダイヤル",
    "스피드 다이얼",
    "Listen again",
    "Nghe lại",
    "もう一度聴く",
    "Dengarkan lagi",
    "Putar ulang",
    "다시 듣기",
]

/// Whether a Home shelf is the one Speed Dial is drawn from.
func isSpeedDialSource(title: String) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return speedDialSourceTitles.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
}

// MARK: - Metrics

/// A tile's height; its artwork is a flush-left square of the same side.
private let speedDialTileHeight: CGFloat = 56

private let speedDialGap: CGFloat = 8

/// Tiles shown before "Show more": two columns of four, or four of two.
private let speedDialCollapsedCount = 8

/// Two columns on a phone, four once the row is wide (Mac, iPad).
private func speedDialColumns(for width: CGFloat) -> Int {
    width >= 640 ? 4 : 2
}

private func speedDialGrid(columns: Int) -> [GridItem] {
    Array(repeating: GridItem(.flexible(), spacing: speedDialGap), count: columns)
}

// MARK: - Speed Dial Shelf

/// Speed Dial: YouTube's picks of what the account plays most, as a quick-access
/// grid of compact tiles — art flush left, a bold title beside it — two columns
/// on a phone and four on a wide window.
///
/// Port of upstream `SpeedDialShelf` (SpeedDialShelf.kt). A song starts a
/// station, as any song card on Home does; an album, artist or playlist opens
/// its page. The grid opens on the first eight picks; "Show more" reveals the
/// rest, so nothing the shelf carried is out of reach.
struct SpeedDialShelf: View {
    let shelf: FeedShelf
    /// The heading, "Speed Dial"; `shelf` is still titled as YouTube sent it.
    var title: String = "Speed Dial"
    var preferTrack: Bool = true
    /// The side padding of the page the shelf sits in.
    var inset: CGFloat = 24

    @Environment(PlaybackController.self) private var controller
    @State private var width: CGFloat = 0
    @State private var expanded = false

    /// The cards that are the current track, for the playing indicator.
    private func isCurrent(_ card: ShelfCard) -> Bool {
        guard let videoId = card.videoId, !videoId.isEmpty else { return false }
        return controller.current?.id == videoId
    }

    private var visibleCards: [ShelfCard] {
        expanded ? shelf.items : Array(shelf.items.prefix(speedDialCollapsedCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: speedDialGrid(columns: speedDialColumns(for: width)), spacing: speedDialGap) {
                ForEach(visibleCards) { card in
                    SpeedDialTile(
                        card: card,
                        preferTrack: preferTrack,
                        showPlaying: isCurrent(card) && controller.isPlaying
                    )
                }
            }
            if shelf.items.count > speedDialCollapsedCount {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Text(expanded ? "Show less" : "Show more")
                        .scaledFont(size: 13, weight: .bold)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Show fewer \(title)" : "Show more \(title)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// One quick-access tile: a 56pt square cover flush left, the title in bold
/// beside it, a lighter fill on hover and, on the Mac, a green play button that
/// slides in on hover or keyboard focus.
private struct SpeedDialTile: View {
    let card: ShelfCard
    var preferTrack: Bool = true
    var showPlaying: Bool = false

    @State private var hovering = false

    private var isCurrentTrack: Bool { showPlaying }

    var body: some View {
        ShelfCardTap(card: card, preferTrack: preferTrack) {
            HStack(spacing: 12) {
                ArtworkView(url: card.thumbnailUrl, data: nil, side: speedDialTileHeight, fill: true)
                    .frame(width: speedDialTileHeight, height: speedDialTileHeight)
                    .clipped()
                    .overlay {
                        if showPlaying {
                            PlayingBars(color: .white)
                                .frame(width: 16, height: 12)
                                .padding(6)
                                .background(.black.opacity(0.52), in: Capsule())
                        }
                    }
                Text(card.title)
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(height: speedDialTileHeight)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .shelfCardContextMenu(card)
            .accessibilityLabel(card.title)
            .accessibilityHint(card.subtitle ?? "")
        }
        .overlay(alignment: .trailing) {
            ShelfCardPlayButton(card: card, preferTrack: preferTrack, hovering: hovering, size: 36)
                .padding(.trailing, 8)
        }
        .background(hovering ? DS.Palette.press : DS.Palette.highlight)
        .clipShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

// MARK: - Skeleton

/// Speed Dial's place at the head of Home while the feed loads: the same grid of
/// eight compact tiles, so the covers land where the tiles stood.
struct SpeedDialSkeleton: View {
    var inset: CGFloat = 24
    @State private var width: CGFloat = 0

    var body: some View {
        LazyVGrid(columns: speedDialGrid(columns: speedDialColumns(for: width)), spacing: speedDialGap) {
            ForEach(0..<speedDialCollapsedCount, id: \.self) { _ in
                HomeSkeletonBlock(height: speedDialTileHeight, cornerRadius: DS.Metrics.artRadius)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityHidden(true)
    }
}
