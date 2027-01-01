import Foundation
import SwiftUI
import WidgetKit

// "Pinned & Recent": Home pins (playlists, albums, artists) and recently
// played tracks as cover tiles that open straight into the app. Covers are
// JPEGs the app caches in the App Group container (widgets cannot load remote
// URLs); a missing cover draws a placeholder tile.

struct ShortcutTile: Hashable {
    var item: WidgetShortcut
    var artwork: Data?
}

struct ShortcutsEntry: TimelineEntry {
    var date: Date
    var pins: [ShortcutTile]
    var recents: [ShortcutTile]

    static let sample = ShortcutsEntry(
        date: .now,
        pins: [String(localized: "Daily Mix"), String(localized: "Road Trip"), String(localized: "Focus"), String(localized: "Liked Songs")].map {
            ShortcutTile(item: WidgetShortcut(id: $0, kind: .pin, title: $0, subtitle: String(localized: "Playlist"),
                                              artworkFile: nil, link: "bitchord://open-player"), artwork: nil)
        },
        recents: [String(localized: "Song One"), String(localized: "Song Two"), String(localized: "Song Three"), String(localized: "Song Four")].map {
            ShortcutTile(item: WidgetShortcut(id: $0, kind: .recent, title: $0, subtitle: String(localized: "Artist"),
                                              artworkFile: nil, link: "bitchord://open-player"), artwork: nil)
        }
    )
}

struct ShortcutsProvider: TimelineProvider {
    func placeholder(in context: Context) -> ShortcutsEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (ShortcutsEntry) -> Void) {
        let entry = load(context)
        completion(context.isPreview && entry.pins.isEmpty && entry.recents.isEmpty ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutsEntry>) -> Void) {
        // Push-driven: the app reloads this kind when pins or recents change.
        completion(Timeline(entries: [load(context)], policy: .never))
    }

    private func load(_ context: Context) -> ShortcutsEntry {
        let defaults = BitChordAppGroup.defaults
        let items = WidgetShortcut.load(from: defaults)
        let (pinLimit, recentLimit, edge): (Int, Int, Int)
        switch context.family {
        case .systemSmall: (pinLimit, recentLimit, edge) = (1, 1, WidgetArtworkReader.maxEdge(for: context.displaySize))
        case .systemMedium: (pinLimit, recentLimit, edge) = (4, 4, 220)
        default: (pinLimit, recentLimit, edge) = (8, 4, 220)
        }
        func tiles(_ kind: WidgetShortcut.Kind, _ limit: Int) -> [ShortcutTile] {
            items.filter { $0.kind == kind }.prefix(limit).map { item in
                let art = item.artworkFile.flatMap(WidgetArtworkFiles.url).flatMap {
                    WidgetArtworkReader.load([$0], maxEdge: edge, defaults: defaults)
                }
                return ShortcutTile(item: item, artwork: art)
            }
        }
        return ShortcutsEntry(date: .now, pins: tiles(.pin, pinLimit), recents: tiles(.recent, recentLimit))
    }
}

struct ShortcutsWidgetView: View {
    var entry: ShortcutsEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    private var fg2: Color { colorScheme == .dark ? WP.subdued : WP.subduedLight }

    var body: some View {
        content
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .containerBackground(for: .widget) {
                if colorScheme == .dark {
                    LinearGradient(colors: [WP.highlight, WP.page], startPoint: .top, endPoint: .bottom)
                } else {
                    LinearGradient(colors: [.white, WP.lightPage], startPoint: .top, endPoint: .bottom)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if entry.pins.isEmpty && entry.recents.isEmpty {
            emptyState
                .widgetURL(URL(string: "bitchord://open-player"))
        } else if family == .systemSmall {
            small
        } else if family == .systemMedium {
            let showPins = !entry.pins.isEmpty
            section(showPins ? "Pinned" : "Recently played",
                    tiles: showPins ? entry.pins : entry.recents, rows: 1)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if !entry.pins.isEmpty { section("Pinned", tiles: entry.pins, rows: 2) }
                if !entry.recents.isEmpty { section("Recently played", tiles: entry.recents, rows: 1) }
                Spacer(minLength: 0)
            }
        }
    }

    /// Small widgets have a single tap target: the first pin (else the latest track).
    @ViewBuilder
    private var small: some View {
        if let tile = entry.pins.first ?? entry.recents.first {
            VStack(alignment: .leading, spacing: 6) {
                cover(tile, radius: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(tile.item.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .widgetAccentable()
            }
            .widgetURL(URL(string: tile.item.link))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label(tile))
        }
    }

    private func section(_ title: LocalizedStringKey, tiles: [ShortcutTile], rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(fg2)
                .accessibilityAddTraits(.isHeader)
            Grid(horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(0..<rows, id: \.self) { row in
                    GridRow {
                        ForEach(0..<4, id: \.self) { column in
                            let index = row * 4 + column
                            if index < tiles.count {
                                tile(tiles[index])
                            } else {
                                Color.clear.gridCellUnsizedAxes([.vertical])
                            }
                        }
                    }
                }
            }
        }
    }

    private func tile(_ tile: ShortcutTile) -> some View {
        Link(destination: URL(string: tile.item.link) ?? URL(string: "bitchord://open-player")!) {
            VStack(alignment: .leading, spacing: 4) {
                cover(tile, radius: tile.item.kind == .pin ? 6 : 4)
                Text(tile.item.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label(tile))
    }

    private func label(_ tile: ShortcutTile) -> String {
        [tile.item.title, tile.item.subtitle?.shownArtist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder
    private func cover(_ tile: ShortcutTile, radius: CGFloat) -> some View {
        Color.clear.aspectRatio(1, contentMode: .fit).overlay {
            if let data = tile.artwork, let image = platformImage(data) {
                Image(platform: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.accentedDesaturated)
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(rgb: 0x3E3E3E), Color(rgb: 0x1A1A1A)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: tile.item.kind == .pin ? "music.note.list" : "music.note")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .widgetAccentable()
                }
            }
        }
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "pin")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(fg2)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text("Nothing pinned yet")
                .font(.subheadline.weight(.bold))
                .lineLimit(2)
                .widgetAccentable()
            Text("Pin playlists to Home or play something in BitChord")
                .font(.caption)
                .foregroundStyle(fg2)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BitChordShortcutsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BitChordShortcutsWidget", provider: ShortcutsProvider()) { entry in
            ShortcutsWidgetView(entry: entry)
        }
        .configurationDisplayName("Pinned & Recent")
        .description("Your pinned playlists and recently played songs. Tap one to open it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
