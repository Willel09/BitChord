import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import BitChordShared
import UniformTypeIdentifiers

/// The iPhone's unified Library landing page:
/// 1. Replay hero banner
/// 2. Swipeable horizontal shelves for every Library section (each with a
///    "Show all" header navigating to the full section), ordered consistently
///    with Mac and iPad:
///    Recently Played, Artists, Albums, Songs, Subscriptions, Made for You,
///    Downloads, On Device, Playlists, and conditional WebDAV and SMB.
/// The category chips on the Library landing page.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, playlists, albums, artists, songs, downloads, onDevice
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .playlists: String(localized: "Playlists")
        case .artists: String(localized: "Artists")
        case .albums: String(localized: "Albums")
        case .songs: String(localized: "Songs")
        case .downloads: String(localized: "Downloads")
        case .onDevice: String(localized: "On Device")
        }
    }
}

struct LibraryLandingView: View {
    @Environment(\.openLibraryShelf) private var openShelf

    @ViewBuilder
    private func shelfLink<Destination: View, Label: View>(
        _ tab: AppModel.Tab, destination: @escaping () -> Destination,
        @ViewBuilder label: () -> Label
    ) -> some View {
        if let openShelf {
            Button { openShelf(tab) } label: { label() }
        } else {
            PushLink(destination: destination, label: label)
        }
    }

    var onPickFolder: () -> Void
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(PlaybackController.self) private var controller
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var downloadStore = DownloadStore.shared
    @State private var local = LocalLibrary.shared
    @State private var shelves: [FeedShelf] = []
    @State private var historySongs: [YouTubeSong] = []
    @State private var librarySongs: [YouTubeSong] = []
    @State private var madeForYouCards: [ShelfCard] = []
    @State private var dataGeneration: Int64?
    @State private var loading = true
    @State private var error: String?
    @State private var filter: LibraryFilter = .all

    /// 16pt on a phone, 24pt on iPad/Mac — the page inset headings and the
    /// first tile of every row share, so the left edges line up.
    private var inset: CGFloat { shelfWidth >= 700 || sizeClass == .regular ? 24 : 16 }

    /// Gap between tiles in a horizontal row.
    private var tileGap: CGFloat { 12 }

    /// The shelf's own width, measured for adaptive tile sizing.
    @State private var shelfWidth: CGFloat = 430

    /// Adaptive shelf-card side: 160 on a phone, growing on iPad/Mac so the
    /// row shows a partial next tile at the trailing edge.
    private var cardSide: CGFloat {
        guard shelfWidth >= 700 else { return min(160, max(132, (shelfWidth * 0.35).rounded())) }
        let quarter = (shelfWidth - inset * 2 - tileGap * 3) / 4
        return min(200, max(160, quarter.rounded(.down)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                libraryHeader

                // iPhone: playlists one tap from the Library tab, before anything else.
                if sizeClass != .regular, shows(.playlists) {
                    playlistQuickStrip
                }

                // 1. Replay hero: cards when there is listening data, banner before.
                if filter == .all {
                    ReplayHeroSection(inset: inset) { page in appModel.openReplay(at: page) }
                }

                // 2. Signed-out prompt or Signed-in Library shelves
                if !auth.signedIn {
                    signedInPrompt
                        .padding(.horizontal, inset)
                    if shows(.downloads) { downloadsShelf }
                    if shows(.onDevice) { onDeviceShelf }
                    if shows(.playlists) { playlistsShelf(FeedShelf(title: "Playlists", items: [])) }
                    if filter == .all, WebDavStore.shared.isConfigured {
                        webDavShelf
                    }
                    if filter == .all, !SMBStore.shared.shares.isEmpty {
                        smbShelf
                    }
                } else if loading && shelves.isEmpty && historySongs.isEmpty && librarySongs.isEmpty && madeForYouCards.isEmpty {
                    FeedSkeleton(padded: false)
                        .padding(.horizontal, inset)
                    if shows(.downloads) { downloadsShelf }
                    if shows(.onDevice) { onDeviceShelf }
                    if filter == .all, WebDavStore.shared.isConfigured {
                        webDavShelf
                    }
                    if filter == .all, !SMBStore.shared.shares.isEmpty {
                        smbShelf
                    }
                } else if let error, shelves.isEmpty && historySongs.isEmpty && librarySongs.isEmpty && madeForYouCards.isEmpty {
                    LibraryEmptyState(
                        icon: Image(.bchLibrary),
                        title: "Library couldn't load",
                        subtitle: error,
                        buttonTitle: "Retry"
                    ) { Task { await loadShelves() } }
                    .padding(.horizontal, inset)
                    if shows(.downloads) { downloadsShelf }
                    if shows(.onDevice) { onDeviceShelf }
                    if filter == .all, WebDavStore.shared.isConfigured {
                        webDavShelf
                    }
                    if filter == .all, !SMBStore.shared.shares.isEmpty {
                        smbShelf
                    }
                } else {
                    signedInShelves
                }
            }
            .padding(.vertical, 16)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shelfWidth = $0 }
        .pageRefreshable {
            downloadStore.refresh()
            await loadShelves(force: true)
        }
        .task(id: auth.sessionEpoch) {
            downloadStore.refresh()
            await loadShelves()
        }
        .onChange(of: NetworkQuality.shared.connected) { _, connected in
            guard connected, error != nil else { return }
            Task { await loadShelves(force: true) }
        }
    }

    // MARK: - Playlist quick strip (iPhone)

    private struct QuickPlaylist: Identifiable {
        let id: String
        let title: String
        let artworkUrl: String?
        let pinned: Bool
        let liked: Bool
    }

    /// Home-pinned playlists first, then Liked Music, then the rest of the
    /// listener's playlists, de-duplicated.
    private var quickPlaylists: [QuickPlaylist] {
        var seen = Set<String>()
        var out: [QuickPlaylist] = []
        func add(_ item: QuickPlaylist) {
            let key = item.id.hasPrefix("VL") ? String(item.id.dropFirst(2)) : item.id
            guard !item.id.isEmpty, seen.insert(key).inserted else { return }
            out.append(item)
        }
        for pin in HomePins.shared.pins where pin.kind == .playlist {
            add(QuickPlaylist(id: pin.id, title: pin.title, artworkUrl: pin.artworkUrl, pinned: true, liked: false))
        }
        if auth.signedIn {
            add(QuickPlaylist(id: "VLLM", title: String(localized: "Liked Music"), artworkUrl: nil, pinned: false, liked: true))
        }
        let shelf = pinnedShelves(shelves).first { isPlaylistsShelf($0) }
        for card in shelf.map(displayPlaylistItems) ?? [] {
            guard let id = card.browseId else { continue }
            add(QuickPlaylist(id: id, title: card.title, artworkUrl: card.thumbnailUrl, pinned: false, liked: false))
        }
        return out
    }

    /// Two rows of compact playlist tiles (Spotify-style quick access) that
    /// open the playlist directly, with "Show all" to the full Playlists page.
    @ViewBuilder
    private var playlistQuickStrip: some View {
        let items = quickPlaylists
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                shelfHeader(.libraryPlaylists, title: String(localized: "Your playlists")) {
                    SavedPlaylistsView()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(56), spacing: 8), count: items.count > 2 ? 2 : 1),
                              spacing: 8) {
                        ForEach(items) { item in quickTile(item) }
                    }
                    .padding(.vertical, 2)
                }
                .contentMargins(.horizontal, inset, for: .scrollContent)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Your playlists")
        }
    }

    private func quickTile(_ item: QuickPlaylist) -> some View {
        PushLink(destination: DetailView(browseId: item.id, initialTitle: item.title)) {
            HStack(spacing: 10) {
                Group {
                    if item.liked {
                        LikedMusicArtwork(side: 56, cornerRadius: 0)
                    } else {
                        ArtworkView(url: item.artworkUrl, data: nil, side: 56)
                    }
                }
                .frame(width: 56, height: 56)
                .clipped()
                Text(item.title)
                    .scaledFont(size: 13, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                        .rotationEffect(.degrees(45))
                        .accessibilityHidden(true)
                }
            }
            .padding(.trailing, 10)
            .frame(width: min(220, max(170, shelfWidth * 0.48)), height: 56, alignment: .leading)
            .background(DS.Palette.highlight, in: RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        }
        .buttonStyle(DSPressScale(scale: 0.98))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityHint(item.pinned ? Text("Pinned playlist") : Text("Playlist"))
        .accessibilityAddTraits(.isButton)
    }

    private var signedInPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in for your library")
                .scaledFont(size: 24, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
            Text("Liked playlists, albums and artists you save show up here.")
                .scaledFont(size: 14)
                .foregroundStyle(DS.Palette.textSubdued)
            Button("Sign In") {
                auth.loginPresented = true
            }
            .buttonStyle(LibraryPillButtonStyle(prominent: true))
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Metrics.cardRadius, style: .continuous))
    }

    // MARK: - Header

    private func shows(_ f: LibraryFilter) -> Bool { filter == .all || filter == f }

    /// "Your Library" title and the category chips. The chips only narrow
    /// which shelves are shown here; every section stays reachable from "All".
    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Library")
                .font(DS.Typeface.hero)
                .foregroundStyle(DS.Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, inset)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryFilter.allCases) { f in
                        DSChip(title: f.title, isSelected: filter == f) { filter = f }
                            .frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, inset)
            }
        }
    }

    private var signedInShelves: some View {
        let sorted = pinnedShelves(shelves)
        let artistsShelf = sorted.first { normalizedTitle($0) == "artists" }
        let albumsShelf = sorted.first { normalizedTitle($0) == "albums" }
        let subscriptionsShelf = sorted.first { normalizedTitle($0) == "subscriptions" }
        let playlists = sorted.first { isPlaylistsShelf($0) } ?? FeedShelf(title: "Playlists", items: [])

        return VStack(alignment: .leading, spacing: 26) {
            // 1. Recently Played
            if filter == .all, !historySongs.isEmpty {
                songPreviewShelf(.libraryYouTube,
                    title: String(localized: "Recently Played"),
                    songs: Array(historySongs.prefix(10)),
                    queue: Array(historySongs.prefix(20)),
                    context: "Recently Played",
                    contextID: "library:history"
                ) {
                    YoutubeLibraryView()
                }
            }

            // 2. Artists
            if shows(.artists), let artistsShelf, !artistsShelf.items.isEmpty {
                cardPreviewShelf(.libraryArtists, title: String(localized: "Artists"), items: Array(artistsShelf.items.prefix(10)), circular: true) {
                    UnifiedArtistsView()
                }
            } else if filter == .artists {
                emptyCategory(.libraryArtists, title: String(localized: "Artists"), message: "Artists you follow show up here.") {
                    UnifiedArtistsView()
                }
            }

            // 3. Albums
            if shows(.albums), let albumsShelf, !albumsShelf.items.isEmpty {
                cardPreviewShelf(.libraryAlbums, title: String(localized: "Albums"), items: Array(albumsShelf.items.prefix(10))) {
                    UnifiedAlbumsView()
                }
            } else if filter == .albums {
                emptyCategory(.libraryAlbums, title: String(localized: "Albums"), message: "Albums you save show up here.") {
                    UnifiedAlbumsView()
                }
            }

            // 4. Songs
            if shows(.songs), !librarySongs.isEmpty {
                songPreviewShelf(.librarySongs,
                    title: String(localized: "Songs"),
                    songs: Array(librarySongs.prefix(10)),
                    queue: Array(librarySongs.prefix(20)),
                    context: "Songs",
                    contextID: "library:songs"
                ) {
                    UnifiedSongsView()
                }
            } else if filter == .songs {
                emptyCategory(.librarySongs, title: String(localized: "Songs"), message: "Songs you add to your library show up here.") {
                    UnifiedSongsView()
                }
            }

            // 5. Subscriptions
            if filter == .all, let subscriptionsShelf, !subscriptionsShelf.items.isEmpty {
                cardPreviewShelf(.librarySubscriptions, title: String(localized: "Subscriptions"), items: Array(subscriptionsShelf.items.prefix(10)), circular: true) {
                    SavedShelfView(
                        shelfName: "Subscriptions",
                        title: String(localized: "Subscriptions"),
                        emptySubtitle: "Channels you subscribe to show up here."
                    )
                }
            }

            // 6. Made for You
            if filter == .all, !madeForYouCards.isEmpty {
                cardPreviewShelf(.libraryMadeForYou, title: String(localized: "Made for You"), items: Array(madeForYouCards.prefix(10))) {
                    MadeForYouView()
                }
            }

            // 7. Downloads
            if shows(.downloads) { downloadsShelf }

            // 8. On Device
            if shows(.onDevice) { onDeviceShelf }

            // 9. Playlists
            if shows(.playlists) { playlistsShelf(playlists) }

            // 10. WebDAV (conditional)
            if filter == .all, WebDavStore.shared.isConfigured {
                webDavShelf
            }

            // 11. SMB (conditional)
            if filter == .all, !SMBStore.shared.shares.isEmpty {
                smbShelf
            }
        }
    }

    // MARK: - Shelf builders

    private func shelfHeader<Destination: View>(
        _ tab: AppModel.Tab,
        title: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        HStack {
            Text(title)
                .scaledFont(size: 22, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            shelfLink(tab, destination: destination) {
                Text("Show all")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, inset)
    }

    /// A category chosen from the chips whose preview data is empty: still
    /// shows the heading and its "Show all" route, with a line of copy.
    private func emptyCategory<Destination: View>(
        _ tab: AppModel.Tab,
        title: String,
        message: LocalizedStringKey,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            shelfHeader(tab, title: title, destination: destination)
            Text(message)
                .scaledFont(size: 14)
                .foregroundStyle(DS.Palette.textSubdued)
                .padding(.horizontal, inset)
        }
    }

    private func cardPreviewShelf<Destination: View>(
        _ tab: AppModel.Tab,
        title: String,
        items: [ShelfCard],
        circular: Bool = false,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            shelfHeader(tab, title: title, destination: destination)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    ForEach(items) { card in
                        if circular {
                            circularArtistTile(card: card)
                        } else {
                            ShelfCardView(card: card, artworkSide: cardSide)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    private func circularArtistTile(card: ShelfCard) -> some View {
        ShelfCardTap(card: card) {
            VStack(spacing: 8) {
                ArtworkView(url: card.thumbnailUrl, data: nil, side: cardSide, fill: true)
                    .frame(width: cardSide, height: cardSide)
                    .clipShape(Circle())
                    VStack(spacing: 2) {
                    Text(card.title)
                        .scaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                    if let subtitle = card.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .scaledFont(size: 13)
                            .foregroundStyle(DS.Palette.textSubdued)
                            .lineLimit(1)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .frame(width: cardSide)
            .contentShape(.rect)
        }
        .shelfCardContextMenu(card)
    }

    private func songPreviewShelf<Destination: View>(
        _ tab: AppModel.Tab,
        title: String,
        songs: [YouTubeSong],
        queue: [YouTubeSong],
        context: String,
        contextID: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            shelfHeader(tab, title: title, destination: destination)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        songTile(
                            title: song.title,
                            subtitle: song.artist.shownArtist,
                            artworkURL: song.thumbnailUrl,
                            artworkData: nil
                        ) {
                            let entries = queue.map {
                                QueueEntry(
                                    id: $0.videoId, title: $0.title, artist: $0.artist,
                                    source: "yt:\($0.videoId)", thumbnailUrl: $0.thumbnailUrl,
                                    durationText: $0.durationText, albumName: $0.albumName,
                                    artworkData: nil, isLocal: false, isExplicit: $0.isExplicit
                                )
                            }
                            controller.play(entries, at: index, context: context, contextID: contextID)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    private var downloadsShelf: some View {
        let tracks = Array(downloadStore.items.prefix(10))
        return VStack(alignment: .leading, spacing: 10) {
            shelfHeader(.libraryDownloads, title: String(localized: "Downloads")) {
                DownloadsView()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    if tracks.isEmpty {
                        destinationHeroTile(.libraryDownloads,
                            title: String(localized: "Downloads"),
                            subtitle: String(localized: "Offline library"),
                            symbol: "arrow.down",
                            colors: [
                                Color(red: 0.24, green: 0.14, blue: 0.18),
                                Color(red: 0.12, green: 0.09, blue: 0.12),
                            ]
                        ) {
                            DownloadsView()
                        }
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            songTile(
                                title: track.title,
                                subtitle: track.artist.shownArtist,
                                artworkURL: track.artworkURL,
                                artworkData: track.artwork
                            ) {
                                let entries = downloadStore.items.map { item in
                                    QueueEntry(
                                        id: item.path,
                                        title: item.title.isEmpty ? URL(fileURLWithPath: item.path).deletingPathExtension().lastPathComponent : item.title,
                                        artist: item.artist,
                                        source: item.path,
                                        thumbnailUrl: item.artworkURL,
                                        durationText: nil,
                                        albumName: item.album.isEmpty ? nil : item.album,
                                        artworkData: item.artwork,
                                        isLocal: true
                                    )
                                }
                                controller.play(
                                    entries,
                                    at: index,
                                    context: "Downloads",
                                    contextID: "downloads:songs"
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    private var onDeviceShelf: some View {
        let tracks = Array(local.visibleTracks.prefix(10))
        return VStack(alignment: .leading, spacing: 10) {
            shelfHeader(.libraryOnDevice, title: String(localized: "On Device")) {
                OnDeviceView()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    if tracks.isEmpty {
                        destinationHeroTile(.libraryOnDevice,
                            title: String(localized: "On Device"),
                            subtitle: String(localized: "Local music"),
                            symbol: "music.note.house",
                            colors: [
                                Color(red: 0.12, green: 0.22, blue: 0.20),
                                Color(red: 0.08, green: 0.12, blue: 0.14),
                            ]
                        ) {
                            OnDeviceView()
                        }
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            songTile(
                                title: track.title,
                                subtitle: track.artist.shownArtist,
                                artworkURL: track.artworkURL,
                                artworkData: track.artwork
                            ) {
                                controller.play(
                                    local.visibleTracks.map(QueueEntry.from),
                                    at: index,
                                    context: "On Device",
                                    contextID: "local:songs"
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    private func playlistsShelf(_ shelf: FeedShelf) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            shelfHeader(.libraryPlaylists, title: String(localized: "Playlists")) {
                SavedPlaylistsView()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    if auth.signedIn {
                        LikedMusicTile(side: cardSide)
                    } else {
                        NewPlaylistTile(side: cardSide) { auth.loginPresented = true }
                    }
                    ForEach(displayPlaylistItems(shelf)) { card in
                        ShelfCardView(card: card, artworkSide: cardSide)
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    private var webDavShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            shelfHeader(.libraryWebDav, title: "WebDAV") {
                WebDavLibraryView()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    destinationHeroTile(.libraryWebDav,
                        title: "WebDAV",
                        subtitle: String(localized: "Remote library"),
                        symbol: "cloud",
                        colors: [
                            Color(red: 0.14, green: 0.18, blue: 0.26),
                            Color(red: 0.09, green: 0.11, blue: 0.16),
                        ]
                    ) {
                        WebDavLibraryView()
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    /// The SMB shelf: one tile per configured share, each opening the SMB
    /// page. Unlike the WebDAV shelf it links with `PushLink` rather than a
    /// sidebar tab — `AppModel.Tab` has no SMB case, and that enum lives
    /// outside this file.
    private var smbShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SMB")
                    .scaledFont(size: 22, weight: .bold)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PushLink { SMBLibraryView() } label: {
                    Text("Show all")
                        .scaledFont(size: 13, weight: .bold)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, inset)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: tileGap) {
                    ForEach(SMBStore.shared.shares) { share in
                        smbShareTile(share)
                    }
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
        }
    }

    /// One share on the landing shelf: a gradient tile with the share's name
    /// and state, opening the SMB page.
    private func smbShareTile(_ share: SMBShare) -> some View {
        PushLink { SMBLibraryView() } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.20, blue: 0.16),
                                    Color(red: 0.10, green: 0.12, blue: 0.10),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Circle()
                        .fill(.white.opacity(0.08))
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                        .frame(width: 52, height: 52)
                    Image(systemName: "server.rack")
                        .scaledFont(size: 22, weight: .medium)
                        .foregroundStyle(.white)
                }
                .frame(width: cardSide, height: cardSide)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.06), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(share.name)
                        .scaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                    Text(share.stateLabel)
                        .scaledFont(size: 13)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .lineLimit(1)
                }
            }
            .frame(width: cardSide, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func songTile(
        title: String,
        subtitle: String,
        artworkURL: String?,
        artworkData: Data?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkView(url: artworkURL, data: artworkData, side: cardSide, fill: true)
                    .frame(width: cardSide, height: cardSide)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .scaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .scaledFont(size: 13)
                            .foregroundStyle(DS.Palette.textSubdued)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: cardSide, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func destinationHeroTile<Destination: View>(
        _ tab: AppModel.Tab,
        title: String,
        subtitle: String,
        symbol: String,
        colors: [Color],
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        shelfLink(tab, destination: destination) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: colors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Circle()
                        .fill(.white.opacity(0.08))
                        .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1))
                        .frame(width: 52, height: 52)
                    Image(systemName: symbol)
                        .scaledFont(size: 22, weight: .medium)
                        .foregroundStyle(.white)
                }
                .frame(width: cardSide, height: cardSide)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.06), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .scaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .scaledFont(size: 13)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .lineLimit(1)
                }
            }
            .frame(width: cardSide, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers & Loading

    private func pinnedShelves(_ shelves: [FeedShelf]) -> [FeedShelf] {
        let pinned = PlaylistPinning.pinnedIds()
        return shelves.map { shelf in
            guard isPlaylistsShelf(shelf) else { return shelf }
            let items = shelf.items.sorted { a, b in
                let ap = pinned.contains(a.browseId ?? "")
                let bp = pinned.contains(b.browseId ?? "")
                if ap == bp { return false }
                return ap && !bp
            }
            return FeedShelf(title: shelf.title, items: items, subtitle: shelf.subtitle)
        }
    }

    private func displayPlaylistItems(_ shelf: FeedShelf) -> [ShelfCard] {
        Array(shelf.items.filter { !["LM", "VLLM"].contains($0.browseId ?? "") }.prefix(8))
    }

    private func normalizedTitle(_ shelf: FeedShelf) -> String {
        shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func isPlaylistsShelf(_ shelf: FeedShelf) -> Bool {
        normalizedTitle(shelf) == "playlists"
    }

    private func loadShelves(force: Bool = false) async {
        guard auth.signedIn else {
            loading = false
            shelves = []
            historySongs = []
            librarySongs = []
            madeForYouCards = []
            return
        }
        let generation = PageSession.generation()
        if dataGeneration != generation {
            shelves = []
            historySongs = []
            librarySongs = []
            madeForYouCards = []
            dataGeneration = generation
        }
        loading = shelves.isEmpty && historySongs.isEmpty && librarySongs.isEmpty && madeForYouCards.isEmpty
        error = nil

        async let libraryTask = Result { try await InnertubeFeed.shared.library(force: force) }
        async let historyTask = Result { try await InnertubeFeed.shared.history(force: force) }
        async let songsTask = Result { try await InnertubeFeed.shared.librarySongs(force: force) }
        async let mixesTask = Result { try await InnertubeFeed.shared.moodGenreShelves(browseId: "FEmusic_mixed_for_you", params: nil) }

        let (libResult, histResult, songsResult, mixesResult) = await (libraryTask, historyTask, songsTask, mixesTask)
        guard generation == PageSession.generation(), !Task.isCancelled else { return }

        switch libResult {
        case .success(let value):
            shelves = value
        case .failure(let err):
            AuthController.reportIfSessionExpired(err)
            if shelves.isEmpty { error = err.localizedDescription }
        }

        if case .success(let value) = histResult {
            historySongs = value
        }
        if case .success(let value) = songsResult {
            librarySongs = value
        }
        if case .success(let mixShelves) = mixesResult {
            var seen = Set<String>()
            var flattened: [ShelfCard] = []
            for shelf in mixShelves {
                for card in shelf.items {
                    if let bid = card.browseId, ["LM", "VLLM"].contains(bid) { continue }
                    let key = card.browseId ?? card.videoId ?? card.id
                    if seen.insert(key).inserted {
                        flattened.append(card)
                    }
                }
            }
            madeForYouCards = flattened
        }

        loading = false
    }
}

// MARK: - Liked Music tile

struct LikedMusicArtwork: View {
    let side: CGFloat
    var cornerRadius: CGFloat = 10
    var symbolScale: CGFloat = 0.42

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(LinearGradient(
                colors: [
                    Color(red: 0.62, green: 0.42, blue: 0.96),
                    Color(red: 0.96, green: 0.38, blue: 0.70),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: "hand.thumbsup.fill")
                    .scaledFont(size: side * symbolScale, weight: .semibold)
                    .foregroundStyle(.white)
            }
    }
}

/// The Liked Music tile that heads the Playlists row: YouTube's purple-to-pink
/// gradient with a white thumbs-up, opening the LM browse page.
struct LikedMusicTile: View {
    var side: CGFloat = 160

    var body: some View {
        PushLink {
            DetailView(browseId: "VLLM", initialTitle: String(localized: "Liked Music"))
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                LikedMusicArtwork(side: side)

                Text("Liked Music")
                    .scaledFont(size: 15, weight: .semibold)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)

                Text("Playlist • Songs you liked")
                    .scaledFont(size: 13)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .lineLimit(1)
            }
            .frame(width: side, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .modifier(MacCardHoverLift())
        .accessibilityLabel("Liked Music")
    }
}

extension EnvironmentValues {
    @Entry var openLibraryShelf: ((AppModel.Tab) -> Void)? = nil
}


// MARK: - Shared Library pieces

/// Pill button for the Library's calls to action. `prominent` is the white pill
/// with black text used on empty states; otherwise a green pill with black text.
struct LibraryPillButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var horizontalPadding: CGFloat = 24
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        // Black on white, black on the green accent, black on the red:
        // never `onAccent` over a white fill (it is white in Light mode).
        configuration.label
            .scaledFont(size: 14, weight: .bold)
            .foregroundStyle(prominent && !destructive ? Color.black : (destructive ? LibraryColors.onDanger : DS.Palette.onAccent))
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: 44)
            .background(Capsule().fill(
                destructive ? LibraryColors.danger : (prominent ? Color.white : DS.Palette.accent)
            ))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
    }
}

/// Colours the design system doesn't carry that Library screens need.
enum LibraryColors {
    /// Text on `danger` fills: white on the dark-red light value, black on the pink dark value.
    static let onDanger: Color = {
        #if os(iOS)
        Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? .white : .black })
        #else
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? .white : .black
        })
        #endif
    }()
    /// Error red that holds contrast on both the dark and light page.
    static let danger: Color = {
        #if os(iOS)
        Color(uiColor: UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: 0xC4283A) : UIColor(hex: 0xF15E6C) })
        #else
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? NSColor(hex: 0xC4283A) : NSColor(hex: 0xF15E6C)
        })
        #endif
    }()
}

/// The Library's empty state: big bold title, subdued text, white pill button.
/// Same inputs as `EmptyStateView`.
struct LibraryEmptyState: View {
    var icon: Image
    var title: LocalizedStringKey
    var subtitle: LocalizedStringKey
    var verbatimSubtitle: String?
    var buttonTitle: LocalizedStringKey?
    var action: (() -> Void)?

    init(icon: Image, title: LocalizedStringKey, subtitle: LocalizedStringKey,
         buttonTitle: LocalizedStringKey? = nil, action: (() -> Void)? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.verbatimSubtitle = nil
        self.buttonTitle = buttonTitle
        self.action = action
    }

    @_disfavoredOverload
    init<S: StringProtocol>(icon: Image, title: LocalizedStringKey, subtitle: S,
                            buttonTitle: LocalizedStringKey? = nil, action: (() -> Void)? = nil) {
        self.icon = icon
        self.title = title
        self.subtitle = ""
        self.verbatimSubtitle = FailureText.readable(String(subtitle))
        self.buttonTitle = buttonTitle
        self.action = action
    }

    private var subtitleLabel: Text {
        verbatimSubtitle.map { Text(verbatim: $0) } ?? Text(subtitle)
    }

    var body: some View {
        VStack(spacing: 10) {
            icon
                .resizable()
                .scaledToFit()
                .frame(width: 40)
                .foregroundStyle(DS.Palette.textSubdued)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(title)
                .scaledFont(size: 24, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
                .multilineTextAlignment(.center)
            subtitleLabel
                .scaledFont(size: 14)
                .foregroundStyle(DS.Palette.textSubdued)
                .multilineTextAlignment(.center)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .buttonStyle(LibraryPillButtonStyle(prominent: true))
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
