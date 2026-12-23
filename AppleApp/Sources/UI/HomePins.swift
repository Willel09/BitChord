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

// MARK: - Home grid

/// The pinned tiles at the top of Home: two columns of compact tiles (three
/// or four on a wide window), each a 56pt sleeve and the title. Hidden when
/// nothing is pinned.
struct HomePinnedGrid: View {
    var inset: CGFloat = 0
    @State private var width: CGFloat = 0

    var body: some View {
        let pins = HomePins.shared.pins
        if !pins.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(pins) { pin in
                    HomePinTile(pin: pin)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .task { await HomePins.shared.refreshStaleIfNeeded() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Pinned")
            .padding(.horizontal, inset)
            .padding(.top, 12)
        }
    }

    private var columns: [GridItem] {
        let count = width >= 1100 ? 4 : (width >= 720 ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }
}

private struct HomePinTile: View {
    let pin: HomePin
    @State private var hovering = false
    #if os(macOS)
    @State private var dropTargeted = false
    #endif

    private let art: CGFloat = 56

    var body: some View {
        PushLink(destination: DetailView(browseId: pin.id, initialTitle: pin.title)) {
            tileContent
        }
        .buttonStyle(DSPressScale(scale: 0.98))
        .contextMenu { menu }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(pin.title), \(pin.kind.label)"))
        .accessibilityHint("Pinned to Home")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Unpin from Home") { HomePins.shared.unpin(pin.id) }
        .accessibilityAction(named: "Move Left") { HomePins.shared.move(pin.id, by: -1) }
        .accessibilityAction(named: "Move Right") { HomePins.shared.move(pin.id, by: 1) }
    }

    private var tileContent: some View {
        HStack(spacing: 10) {
            ArtworkView(url: pin.artworkUrl, data: nil, side: art)
                .playlistCover(pin.id)
                .frame(width: art, height: art)
                .clipShape(pin.kind == .artist
                    ? AnyShape(.circle)
                    : AnyShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous)))
                .padding(.leading, pin.kind == .artist ? 4 : 0)
            Text(pin.title)
                .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                .foregroundStyle(DS.Palette.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "pin.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DS.Palette.accent)
                .rotationEffect(.degrees(45))
                .padding(.trailing, 8)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: max(art, 44), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                .fill(hovering ? DS.Palette.press : DS.Palette.highlight)
        }
        #if os(macOS)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                    .strokeBorder(DS.Palette.accent, lineWidth: 2)
            }
        }
        #endif
        .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(pin.title)
    }

    @ViewBuilder
    private var menu: some View {
        let pins = HomePins.shared
        Button("Unpin from Home", systemImage: "pin.slash") {
            withAnimation(.easeOut(duration: 0.2)) { pins.unpin(pin.id) }
        }
        Button("Move Left", systemImage: "arrow.left") {
            withAnimation(.easeOut(duration: 0.2)) { pins.move(pin.id, by: -1) }
        }
        .disabled(!pins.canMove(pin.id, by: -1))
        Button("Move Right", systemImage: "arrow.right") {
            withAnimation(.easeOut(duration: 0.2)) { pins.move(pin.id, by: 1) }
        }
        .disabled(!pins.canMove(pin.id, by: 1))
    }
}
