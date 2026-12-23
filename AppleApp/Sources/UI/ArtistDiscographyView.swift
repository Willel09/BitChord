import SwiftUI

/// An artist's releases in one place: the Albums and Singles & EPs shelves of
/// the artist page, each loaded in full, newest first, with a filter.
struct ArtistDiscographyView: View {
    let artist: String
    let shelves: [FeedShelf]

    enum Filter: String, CaseIterable, Identifiable {
        case all, albums, singles
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: String(localized: "All")
            case .albums: String(localized: "Albums")
            case .singles: String(localized: "Singles & EPs")
            }
        }
    }

    @State private var filter: Filter = .all
    @State private var loaded: [String: [ShelfCard]] = [:]
    @State private var loading = false
    @State private var failed = false

    /// The shelves a discography is made of, by their (English) titles.
    static func releaseShelves(_ sections: [FeedShelf]) -> [FeedShelf] {
        sections.filter { kind(of: $0) != nil && !$0.items.isEmpty }
    }

    static func kind(of shelf: FeedShelf) -> Filter? {
        let title = shelf.title.lowercased()
        if title.contains("single") || title == "eps" { return .singles }
        if title == "albums" || title.hasPrefix("albums") { return .albums }
        return nil
    }

    private var cards: [ShelfCard] {
        var seen = Set<String>()
        let chosen = shelves.filter { filter == .all || Self.kind(of: $0) == filter }
        let all = chosen.flatMap { loaded[$0.id] ?? $0.items }.filter { seen.insert($0.id).inserted }
        // Newest first; cards without a year keep YouTube's order at the end.
        return all.enumerated().sorted { a, b in
            let ya = Self.year(a.element), yb = Self.year(b.element)
            if ya != yb { return (ya ?? 0) > (yb ?? 0) }
            return a.offset < b.offset
        }.map(\.element)
    }

    static func year(_ card: ShelfCard) -> Int? {
        guard let subtitle = card.subtitle else { return nil }
        return subtitle.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            .first { $0 >= 1900 && $0 <= 2200 }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 40)
            let count = max(2, Int((width + 16) / 166))
            let side = max(1, (width - CGFloat(count - 1) * 16) / CGFloat(count))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 420)
                    if loading && loaded.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    if failed {
                        HStack {
                            Text("Some releases couldn’t load.")
                                .foregroundStyle(DS.Palette.textSubdued)
                            Button("Retry") { Task { await load() } }
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 16, alignment: .top), count: count),
                              alignment: .leading, spacing: 20) {
                        ForEach(cards) { card in
                            ShelfCardView(card: card, artworkSide: side)
                        }
                    }
                }
                .padding(20)
                .padding(.bottom, 90)
            }
        }
        .navigationTitle(String(localized: "Discography"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if loaded.isEmpty { await load() } }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        let generation = PageSession.generation()
        for shelf in shelves where shelf.hasCollection && loaded[shelf.id] == nil {
            guard let id = shelf.moreBrowseId else { continue }
            do {
                let page = try await InnertubeFeed.shared.collection(browseId: id, params: shelf.moreParams, token: nil)
                guard !Task.isCancelled, generation == PageSession.generation() else { return }
                let items = page.shelves.flatMap(\.items)
                if !items.isEmpty { loaded[shelf.id] = items }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }
}

struct DiscographyRequest: Hashable {
    let artist: String
    let shelves: [FeedShelf]
}
