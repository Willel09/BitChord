import SwiftUI
import BitChordShared

// MARK: - Model & store

/// Something pinned to the top of Home: a playlist, album or artist.
///
/// Separate from "Pin to Library" (`pinned_playlists`, which floats playlists
/// to the head of the Library's Playlists shelf). Home pins carry enough to
/// draw their tile with no network round-trip; the title and artwork are
/// refreshed lazily whenever the item's page loads, and once a week from Home.
struct HomePin: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case playlist, album, artist

        /// The kind a browse id names, or nil when it is not pinnable.
        init?(browseId: String) {
            if browseId.hasPrefix("UC") { self = .artist }
            else if browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") { self = .album }
            else if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") || browseId.hasPrefix("RD") { self = .playlist }
            else { return nil }
        }

        var label: String {
            switch self {
            case .playlist: String(localized: "Playlist")
            case .album: String(localized: "Album")
            case .artist: String(localized: "Artist")
            }
        }
    }

    /// The browse id.
    var id: String
    var kind: Kind
    var title: String
    var subtitle: String?
    var artworkUrl: String?
    var refreshedAt: Date?
}

/// The ordered list of Home pins, kept on this device only.
@MainActor
@Observable
final class HomePins {
    static let shared = HomePins()
    static let maxPins = 8
    private static let key = "home_pins_v1"

    private(set) var pins: [HomePin] = []
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastAttempt: [String: Date] = [:]

    private init() {
        let raw = PlatformSettings.shared.getString(key: Self.key, default: "")
        if let data = raw.data(using: .utf8), !raw.isEmpty,
           let decoded = try? JSONDecoder().decode([HomePin].self, from: data) {
            pins = Array(decoded.prefix(Self.maxPins))
        }
        publishToWidget()
    }

    /// Mirrors the pins into the Pinned & Recent widget (covers cached locally).
    private func publishToWidget() {
        WidgetShortcutsPublisher.shared.updatePins(
            pins.map { (id: $0.id, title: $0.title, subtitle: $0.subtitle, artworkUrl: $0.artworkUrl) }
        )
    }

    var isFull: Bool { pins.count >= Self.maxPins }

    func isPinned(_ browseId: String?) -> Bool {
        guard let browseId, !browseId.isEmpty else { return false }
        return pins.contains { $0.id == browseId }
    }

    /// Whether a browse id can be pinned to Home at all.
    static func canPin(_ browseId: String?) -> Bool {
        guard let browseId, !browseId.isEmpty else { return false }
        return HomePin.Kind(browseId: browseId) != nil
    }

    /// Pins at the end. Returns false when Home is full (or the id is not a
    /// playlist, album or artist); an existing pin just has its details updated.
    @discardableResult
    func pin(browseId: String, title: String, subtitle: String?, artworkUrl: String?) -> Bool {
        guard let kind = HomePin.Kind(browseId: browseId) else { return false }
        if let index = pins.firstIndex(where: { $0.id == browseId }) {
            updateMetadata(at: index, title: title, subtitle: subtitle, artworkUrl: artworkUrl)
            return true
        }
        guard !isFull else { return false }
        pins.append(HomePin(
            id: browseId, kind: kind, title: title, subtitle: subtitle,
            artworkUrl: artworkUrl, refreshedAt: Date()
        ))
        save()
        return true
    }

    func unpin(_ browseId: String) {
        pins.removeAll { $0.id == browseId }
        save()
    }

    /// Moves a pin one place earlier (negative) or later (positive).
    func move(_ browseId: String, by offset: Int) {
        guard let from = pins.firstIndex(where: { $0.id == browseId }) else { return }
        let to = max(0, min(pins.count - 1, from + offset))
        guard to != from else { return }
        let pin = pins.remove(at: from)
        pins.insert(pin, at: to)
        save()
    }

    /// Drops `browseId` into the place `target` holds (drag to reorder).
    func move(_ browseId: String, onto target: String) {
        guard browseId != target,
              let from = pins.firstIndex(where: { $0.id == browseId }),
              let to = pins.firstIndex(where: { $0.id == target }) else { return }
        let pin = pins.remove(at: from)
        pins.insert(pin, at: to)
        save()
    }

    func canMove(_ browseId: String, by offset: Int) -> Bool {
        guard let index = pins.firstIndex(where: { $0.id == browseId }) else { return false }
        return pins.indices.contains(index + offset)
    }

    /// Fresh details from a page that just loaded; a no-op when not pinned.
    func refresh(browseId: String, title: String, subtitle: String?, artworkUrl: String?) {
        guard let index = pins.firstIndex(where: { $0.id == browseId }) else { return }
        updateMetadata(at: index, title: title, subtitle: subtitle, artworkUrl: artworkUrl)
    }

    /// Re-reads pins whose details are a week old or missing artwork. Called
    /// from Home; sequential and at most once at a time.
    func refreshStaleIfNeeded() async {
        guard !refreshing else { return }
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let retryBefore = Date().addingTimeInterval(-3600)
        let stale = pins.filter {
            ($0.artworkUrl == nil || ($0.refreshedAt ?? .distantPast) < weekAgo)
                && (lastAttempt[$0.id] ?? .distantPast) < retryBefore
        }
        guard !stale.isEmpty else { return }
        refreshing = true
        defer { refreshing = false }
        for pin in stale {
            guard !Task.isCancelled else { return }
            lastAttempt[pin.id] = Date()
            guard let page = try? await InnertubeDetail.shared.browse(browseId: pin.id) else { continue }
            refresh(
                browseId: pin.id,
                title: page.title,
                subtitle: page.subtitle,
                artworkUrl: page.thumbnailUrl
            )
        }
    }

    private func updateMetadata(at index: Int, title: String, subtitle: String?, artworkUrl: String?) {
        var pin = pins[index]
        if !title.isEmpty { pin.title = title }
        if let subtitle, !subtitle.isEmpty { pin.subtitle = subtitle }
        if let artworkUrl, !artworkUrl.isEmpty { pin.artworkUrl = artworkUrl }
        pin.refreshedAt = Date()
        guard pin != pins[index] else { return }
        pins[index] = pin
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pins),
              let string = String(data: data, encoding: .utf8) else { return }
        PlatformSettings.shared.putString(key: Self.key, value: string)
        publishToWidget()
    }
}

// MARK: - Menu row

/// "Pin to Home" / "Unpin from Home" for any playlist, album or artist menu.
/// Shows a toast when Home is already full.
struct HomePinMenuButton: View {
    let browseId: String
    let title: String
    var subtitle: String? = nil
    var artworkUrl: String? = nil
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        if HomePins.canPin(browseId) {
            let pins = HomePins.shared
            if pins.isPinned(browseId) {
                Button("Unpin from Home", systemImage: "pin.slash") {
                    pins.unpin(browseId)
                }
            } else {
                Button("Pin to Home", systemImage: "pin") {
                    if !pins.pin(browseId: browseId, title: title, subtitle: subtitle, artworkUrl: artworkUrl) {
                        toast.show(
                            String(localized: "You can pin up to \(HomePins.maxPins) items to Home. Unpin one first."),
                            kind: .info
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Badge

/// The small green pin a Library row or card shows when its item is on Home.
struct HomePinBadge: View {
    let browseId: String?
    var size: CGFloat = 11

    var body: some View {
        if HomePins.shared.isPinned(browseId) {
            Image(systemName: "pin.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(DS.Palette.accent)
                .rotationEffect(.degrees(45))
                .accessibilityLabel("Pinned to Home")
                .help("Pinned to Home")
        }
    }
}

// MARK: - Home shortcuts grid

/// One compact tile in Home's shortcut grid: a pin, or a recent play filling
/// the room pins leave.
private struct HomeShortcut: Identifiable {
    enum Source {
        case pin(HomePin)
        case recent(ShelfCard)
    }
    let id: String
    let source: Source
    let title: String
    let artworkUrl: String?
    let isArtist: Bool
    let isPinned: Bool
}

/// The shortcuts at the top of Home: up to eight compact tiles (56pt sleeve +
/// title) in two columns, or four on a wide window. Pins lead in their saved
/// order; recent plays fill the remaining places. Hidden when there is
/// nothing to show.
struct HomePinnedGrid: View {
    var inset: CGFloat = 0
    /// The Recents shelf's cards, used to fill places pins do not take.
    var recents: [ShelfCard] = []
    @State private var width: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The shortcuts for the current pins and the given recents.
    private static func shortcuts(recents: [ShelfCard]) -> [HomeShortcut] {
        var out: [HomeShortcut] = HomePins.shared.pins.map {
            HomeShortcut(id: $0.id, source: .pin($0), title: $0.title,
                         artworkUrl: $0.artworkUrl, isArtist: $0.kind == .artist, isPinned: true)
        }
        var seen = Set(out.map(\.id))
        for card in recents {
            if out.count == HomePins.maxPins { break }
            guard card.videoId?.isEmpty == false || card.browseId?.isEmpty == false else { continue }
            guard !card.title.isEmpty, seen.insert(card.id).inserted else { continue }
            out.append(HomeShortcut(
                id: card.id, source: .recent(card), title: card.title,
                artworkUrl: card.thumbnailUrl,
                isArtist: card.browseId?.hasPrefix("UC") == true && card.videoId == nil,
                isPinned: false
            ))
        }
        return Array(out.prefix(HomePins.maxPins))
    }

    /// Ids of the recents the grid draws, so the Recents shelf below can skip
    /// them and nothing appears twice.
    static func shownRecentIDs(recents: [ShelfCard]) -> Set<String> {
        Set(shortcuts(recents: recents).map(\.id))
    }

    private var shortcuts: [HomeShortcut] { Self.shortcuts(recents: recents) }

    var body: some View {
        let items = shortcuts
        if !items.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    HomeShortcutTile(item: item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .task { await HomePins.shared.refreshStaleIfNeeded() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Shortcuts")
            .padding(.horizontal, inset)
            .padding(.top, 8)
        }
    }

    private var columns: [GridItem] {
        // Accessibility text sizes get one full-width column: two would
        // squeeze titles to a word per line.
        let count = typeSize.isAccessibilitySize ? 1 : (width >= 720 ? 4 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }
}

private struct HomeShortcutTile: View {
    let item: HomeShortcut
    @Environment(PlaybackController.self) private var controller
    @State private var hovering = false
    #if os(macOS)
    @State private var dropTargeted = false
    #endif

    @ScaledMetric(relativeTo: .subheadline) private var art: CGFloat = 56
    private var radius: CGFloat { DS.Metrics.artRadius + 2 }

    private var isCurrent: Bool {
        if case .recent(let card) = item.source, let id = card.videoId, !id.isEmpty {
            return controller.current?.id == id
        }
        return false
    }

    var body: some View {
        Group {
            switch item.source {
            case .pin(let pin):
                PushLink(destination: DetailView(browseId: pin.id, initialTitle: pin.title)) { tile }
                    .buttonStyle(DSPressScale(scale: 0.97))
                    .contextMenu { pinMenu(pin) }
                    #if os(macOS)
                    .draggable(pin.id)
                    .dropDestination(for: String.self) { items, _ in
                        guard let dragged = items.first else { return false }
                        withAnimation(.easeOut(duration: 0.2)) {
                            HomePins.shared.move(dragged, onto: pin.id)
                        }
                        return true
                    } isTargeted: { dropTargeted = $0 }
                    #endif
                    .accessibilityAction(named: "Unpin from Home") { HomePins.shared.unpin(pin.id) }
                    .accessibilityAction(named: "Move Earlier") { HomePins.shared.move(pin.id, by: -1) }
                    .accessibilityAction(named: "Move Later") { HomePins.shared.move(pin.id, by: 1) }
            case .recent(let card):
                if let videoId = card.videoId, !videoId.isEmpty {
                    Button {
                        controller.playRadio(QueueEntry.youtube(
                            videoId: videoId, title: card.title, artist: card.subtitle ?? "",
                            thumbnailUrl: card.thumbnailUrl, isExplicit: card.isExplicit
                        ), context: "Recents")
                    } label: { tile }
                    .buttonStyle(DSPressScale(scale: 0.97))
                    .shelfCardContextMenu(card)
                } else if let browseId = card.browseId, !browseId.isEmpty {
                    PushLink(destination: DetailView(browseId: browseId, initialTitle: card.title)) { tile }
                        .buttonStyle(DSPressScale(scale: 0.97))
                        .shelfCardContextMenu(card, roundArtwork: item.isArtist)
                } else {
                    tile
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityAddTraits(.isButton)
    }

    private var tile: some View {
        HStack(spacing: 0) {
            ArtworkView(url: item.artworkUrl, data: nil, side: art)
                .playlistCover(item.id)
                .frame(width: art, height: art)
                .clipShape(item.isArtist
                    ? AnyShape(.circle)
                    : AnyShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous)))
                .padding(item.isArtist ? 4 : 0)
            Text(item.title)
                .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                .foregroundStyle(isCurrent ? DS.Palette.accent : DS.Palette.textPrimary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(DS.Palette.accent)
                    .rotationEffect(.degrees(45))
                    .padding(.trailing, 8)
                    .accessibilityHidden(true)
            } else if isCurrent {
                Image(systemName: controller.isPlaying ? "waveform" : "speaker.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.Palette.accent)
                    .padding(.trailing, 10)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: max(art, 44), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(hovering ? DS.Palette.press : DS.Palette.highlight)
        }
        #if os(macOS)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(DS.Palette.accent, lineWidth: 2)
            }
        }
        #endif
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(item.title)
    }

    @ViewBuilder
    private func pinMenu(_ pin: HomePin) -> some View {
        let pins = HomePins.shared
        Button("Unpin from Home", systemImage: "pin.slash") {
            withAnimation(.easeOut(duration: 0.2)) { pins.unpin(pin.id) }
        }
        Button("Move Earlier", systemImage: "arrow.left") {
            withAnimation(.easeOut(duration: 0.2)) { pins.move(pin.id, by: -1) }
        }
        .disabled(!pins.canMove(pin.id, by: -1))
        Button("Move Later", systemImage: "arrow.right") {
            withAnimation(.easeOut(duration: 0.2)) { pins.move(pin.id, by: 1) }
        }
        .disabled(!pins.canMove(pin.id, by: 1))
    }
}
