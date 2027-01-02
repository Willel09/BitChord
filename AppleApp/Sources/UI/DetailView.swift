import SwiftUI
import BitChordShared

/// Detail page for an album / artist / playlist browseId.
///
/// Port of upstream `DetailScreen.kt`:
/// Three-layer architecture:
/// 1. Page background: Artwork wash tint + edge-to-edge hero sleeve/photo cropped across top.
/// 2. MergeBand: Glass blur across the artwork foot, dissolving the cover into the wash.
/// 3. Scrollable content: Centered title, accent credit, metadata, and a clean action row
///    of circular controls (Save/Subscribe, Shuffle, Play pill, Search, More), followed
///    by the search filter, track list, and playtime summary.
struct DetailView: View {
    let browseId: String
    let initialTitle: String
    /// The second half of YouTube's browse target, when the shelf that opened
    /// this page carried one (e.g. a category or "More" link).
    var params: String? = nil
    @Environment(PlaybackController.self) private var controller
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var page: DetailPageModel?
    @State private var error: String?
    @State private var loading = true
    @State private var headerArt: Data?
    @State private var filter = ""
    /// Owned-playlist reordering. A real mode with a control, not a forced
    /// `.active` — see `NowPlayingView.UpNextPane`.
    ///
    /// iOS-only, like `EditMode` itself. On macOS the list is reordered by
    /// click-to-move instead, which is the platform's own idiom.
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #else
    /// The Mac's reorder mode. The reorderable List is not lazy (scroll
    /// disabled, full height inside the page's scroll view): it hosts and lays
    /// out every row at once, which made long playlists stutter on every
    /// scroll, hover and track change. So it is only up while reordering.
    @State private var macReordering = false
    #endif
    @State private var saved = false
    @State private var saving = false
    @State private var continuation: String?
    /// Whether a continuation fetch is in flight; the token stays put until it
    /// succeeds, so this is what keeps duplicate requests out.
    @State private var loadingMore = false
    @State private var loadMoreTask: Task<Void, Never>?
    /// Set when reading the remaining pages for filter/sort failed.
    @State private var pagingFailed = false
    @State private var pagingAttempt = 0
    @State private var removingDuplicates = false
    @State private var selectingAll = false
    @State private var pageRequestID = UUID()
    @State private var suggested: [DetailPageModel.SongPayload] = []
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast
    @State private var subscriptionOverride: Bool?
    @State private var subscribing = false
    @State private var renameTitle = ""
    @State private var renamePresented = false
    /// Set after a privacy change this session; otherwise read from the page.
    @State private var privacyOverride: String?
    @State private var privacyPresented = false
    @State private var canvasURL: URL?
    @State private var canvasFallbackURL: URL?
    @State private var pinned = false
    @State private var scrolledPastHeader = false
    /// Narrows the track list in place, like upstream's search circle in the
    /// release header. Off until tapped, so a long list reads as a list first.
    @State private var searching = false
    /// Playlist track order (Sort menu); remembered per playlist.
    @State private var sort: PlaylistSort = .custom
    /// Selected row ids while selecting songs; nil when not selecting.
    @State private var selection: Set<String>?
    @State private var bulkPlaylistRequest: QueuePlaylistPickerRequest?
    /// Library state of the promoted latest release, read lazily (upstream's
    /// `releaseLibrary`) so its save circle reflects the truth without loading
    /// the whole release page up front.
    @State private var latestReleaseLibraryId: String?
    @State private var latestReleaseSaved = false
    @State private var savingLatestRelease = false
    /// The artist shelf whose "Show all" grid is pushed, if any. A stored value
    /// rather than a NavigationLink in the header, because the header's button
    /// is shared with Library rows that don't push (upstream's
    /// `onActiveShelfChange`). The pushed grid keeps its own scroll state, and
    /// popping back restores this page's shelf run underneath it.
    @State private var showAllGrid: ShowAllGrid?
    @State private var discography: DiscographyRequest?
    @State private var artistSignature: ArtistSignature?
    /// The measured page width (Mac: picks the compact header when narrow).
    @State private var pageWidth: CGFloat = 1000

    /// Whether the window is wide enough for the roomier header controls.
    ///
    /// A size class, not an idiom: an iPad in a narrow split view is a compact
    /// window, and a Mac window can be narrowed to the same width.
    private var isWide: Bool {
        #if os(macOS)
        // A narrow Mac page (small window plus sidebar and side panel) gets
        // the compact header, so its controls wrap instead of being cut off.
        pageWidth >= 620
        #else
        sizeClass == .regular
        #endif
    }

    /// The page's side margin: the desktop panel's 24, the phone's 16.
    #if os(macOS)
    /// Records the width from the layout pass without writing state during
    /// it, and only when it crosses the compact threshold.
    private static func notePageWidth(_ width: CGFloat, into binding: Binding<CGFloat>) {
        guard width > 0, (width >= 620) != (binding.wrappedValue >= 620) else { return }
        DispatchQueue.main.async { binding.wrappedValue = width }
    }
    #endif

    private var pagePadding: CGFloat {
        isWide ? DS.Metrics.pagePaddingMac : DS.Metrics.pagePadding
    }

    /// How wide the column of tracks and shelves may grow. The Mac panel is
    /// a left-aligned page like a desktop client's; a phone or iPad centres it.
    private var contentMaxWidth: CGFloat {
        #if os(macOS)
        1400
        #else
        860
        #endif
    }

    var body: some View {
        Group {
            if loading {
                // The page as it is about to be, from the id alone — the same
                // kind fallback `kind(of:)` uses when the payload is absent —
                // so opening a detail moves nothing but the artwork and words
                // arriving (upstream `detailSkeleton(isArtist:)`).
                DetailSkeleton(
                    isArtist: preLoadKind == .artist,
                    wide: isWide
                )
            } else if let error {
                EmptyStateView(icon: Image(.bchMusicNote), title: "Couldn't load", subtitle: error, buttonTitle: "Retry") {
                    Task { await load() }
                }
            } else if let page {
                loadedPage(page)
            }
        }
        .pageRefreshable { await load(force: true) }
        // Song menus are ephemeral, so the song-info sheet their rows raise is
        // hosted here rather than off a menu item.
        .navigationTitle(scrolledPastHeader ? (page?.title.isEmpty == false ? page!.title : initialTitle) : "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                detailActionsMenu(page: page)
                TopBarAccountButton()
            }
        }
        #endif
        .alert("Rename Playlist", isPresented: $renamePresented) {
            TextField("Title", text: $renameTitle)
            Button("Save") {
                let name = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task {
                    if let failure = await LibraryActions.renamePlaylist(playlistId: browseId, title: name) {
                        toast.show(String(localized: "Couldn't rename it — \(failure)"), kind: .failure)
                    } else {
                        toast.show(String(localized: "Renamed to \(name)"))
                        // Sidebars and the Playlists grid show the new name too.
                        NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
                        await load(force: true)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Playlist privacy", isPresented: $privacyPresented, titleVisibility: .visible) {
            Button("Private") { Task { await setPrivacy("PRIVATE") } }
            Button("Unlisted") { Task { await setPrivacy("UNLISTED") } }
            Button("Public") { Task { await setPrivacy("PUBLIC") } }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: auth.sessionEpoch) {
            // Coming back to a page shows it as it was at once; the network
            // copy then changes only the rows that changed (rows are keyed
            // by their playlist row id), instead of the whole list being
            // rebuilt from a loading skeleton on every visit.
            page = DetailPageMemory.page(memoryKey)
            continuation = page?.continuation; headerArt = nil
            saving = false; subscribing = false; subscriptionOverride = nil
            pinned = PlaylistPinning.pinnedIds().contains(browseId)
            await load()
        }
        .onAppear {
            mirrorPlaybackContext()
            sort = PlaylistSort.stored(for: browseId)
        }
        .onDisappear { if let page { DetailPageMemory.store(page, for: memoryKey) } }
        .onChange(of: sort) { _, value in PlaylistSort.store(value, for: browseId) }
        .sheet(item: $bulkPlaylistRequest) { request in
            QueuePlaylistPickerSheet(entries: request.entries)
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryActions.playlistItemRemoved)) { note in
            guard note.object as? String == browseId, let id = note.userInfo?["setVideoId"] as? String else { return }
            page?.songs.removeAll { $0.setVideoId == id }
        }
        .onChange(of: controller.playbackContextRevision) { _, _ in mirrorPlaybackContext() }
        // Filtering and sorting look at every song, so read all the pages.
        .task(id: allPagesKey) {
            guard needsAllSongs, !loading else { return }
            pagingFailed = false
            let complete = await loadAllPages()
            if !Task.isCancelled { pagingFailed = !complete }
        }
        .task(id: signatureLookupKey) {
            await loadArtistSignature()
        }
        // The shelf's "Show all" grid is a normal push, so the grid keeps its
        // own scroll state and popping back restores this page's carousels
        // underneath it (upstream's `parentShelf` restore).
        .navigationDestination(item: $showAllGrid) { grid in
            LibraryGridView(title: grid.title, items: grid.items)
        }
        .navigationDestination(item: $discography) { request in
            ArtistDiscographyView(artist: request.artist, shelves: request.shelves)
        }
    }

    /// The kind before the page loads, from the id alone.
    private var preLoadKind: Kind {
        if browseId.hasPrefix("UC") { return .artist }
        if browseId.hasPrefix("MPREb") || browseId.hasPrefix("OLAK") { return .album }
        if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") { return .playlist }
        return .other
    }

    private var signatureLookupKey: String {
        let enabled = PlatformSettings.shared.getBoolean(key: "artist_signatures_enabled", default: true)
        let endpoint = PlatformSettings.shared.getString(key: "artist_signatures_wikimedia_url", default: "")
        return "\(browseId)|\(page?.title ?? initialTitle)|\(enabled)|\(endpoint)"
    }

    private func loadArtistSignature() async {
        artistSignature = nil
        guard PlatformSettings.shared.getBoolean(key: "artist_signatures_enabled", default: true),
              let page, kind(of: page) == .artist else { return }
        let endpoint = PlatformSettings.shared.getString(key: "artist_signatures_wikimedia_url", default: "")
        let title = page.title.isEmpty ? initialTitle : page.title
        for delaySeconds in [0, 5, 15, 30] {
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            switch await ArtistSignatureRepository.shared.signature(for: title, endpointOverride: endpoint) {
            case .found(let found):
                artistSignature = found
                return
            case .notFound:
                return
            case .failed:
                continue
            }
        }
    }

    private func loadedPage(_ page: DetailPageModel) -> some View {
        let tint = ArtworkPalette.pageTint(from: headerArt, seed: page.title.hashValue, dark: colorScheme == .dark)
        let isArtist = kind(of: page) == .artist

        return GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            #if os(macOS)
            let _ = Self.notePageWidth(width, into: $pageWidth)
            #endif
            // Upstream's ARTIST_PHOTO_RATIO = 0.95, capped against the window
            // height so the tracks aren't buried under a portrait hero.
            let artHeight = min(width / 0.95, height * 0.55)
            // Where the title takes over the navigation bar. The release header
            // is a stack rather than a fixed box, so its height is estimated from
            // the sleeve it just laid out.
            let headerHeight = isArtist ? artHeight : (isWide ? releaseSleeve(width) + 40 : releaseSleeve(width) + 90)

            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 0) {
                    if isArtist {
                        artistHeader(page, tint: tint, artHeight: artHeight)
                    } else {
                        releaseHeader(page, tint: tint, width: width)
                    }

                    if isArtist, let shelf = latestReleaseShelf(page), let card = shelf.items.first {
                        latestReleaseCard(card)
                            .padding(.horizontal, pagePadding)
                            .padding(.bottom, 10)
                            .task(id: card.browseId) {
                                await loadLatestReleaseLibrary(card)
                            }
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        if !page.songs.isEmpty {
                            if searching {
                                searchField(tint: tint)
                            }
                            if !isArtist, page.songs.count > 1 {
                                playlistTools(page)
                                    .padding(.horizontal, pagePadding - 8)
                            }
                            trackList(page, width: width)
                                .padding(.horizontal, pagePadding - 8)

                            if !isArtist {
                                Text(playtimeSummary(page.songs))
                                    .scaledFont(size: 13, relativeTo: .footnote)
                                    .foregroundStyle(DS.Palette.textSubdued)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, pagePadding)
                                    .padding(.top, 16)
                                    .padding(.bottom, 8)
                            }
                        } else if page.sections.isEmpty {
                            if kind(of: page) == .playlist, page.playlistOwned == true, auth.signedIn {
                                // An empty playlist of one's own: deleting it is
                                // the likeliest thing to want, so it is a button
                                // here rather than only a row in the menu.
                                EmptyStateView(
                                    icon: Image(.bchMusicNote),
                                    title: "No tracks",
                                    subtitle: "This playlist is empty.",
                                    buttonTitle: "Delete Playlist",
                                    action: { confirmDelete(page) }
                                )
                            } else {
                                EmptyStateView(icon: Image(.bchMusicNote), title: "No tracks", subtitle: "This page has no playable tracks.", buttonTitle: nil, action: nil)
                            }
                        }

                        let visibleSuggested = visibleSuggestions(page)
                        if !visibleSuggested.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                DSSectionHeader(title: String(localized: "Suggested"), subtitle: nil, showAll: nil)
                                    .padding(.horizontal, pagePadding)
                                    .padding(.top, 28)
                                    .padding(.bottom, 6)
                                ForEach(visibleSuggested, id: \.videoId) { song in
                                    suggestedRow(song, page: page)
                                }
                            }
                        }

                        if !isArtist {
                            aboutSection(page, isArtist: false)
                        }

                        if isArtist {
                            let releases = ArtistDiscographyView.releaseShelves(page.sections)
                            if !releases.isEmpty {
                                discographyRow(artist: page.title, shelves: releases)
                                    .padding(.horizontal, pagePadding)
                                    .padding(.top, 28)
                            }
                        }

                        ForEach(page.sections) { shelf in
                            let cards = carouselItems(shelf, page: page)
                            if !cards.isEmpty {
                                // An artist shelf stops at five cards and offers
                                // the rest as a grid (upstream ARTIST_ROW_MAX_ITEMS);
                                // a release page has no such shelf to cap.
                                let canShowAll = isArtist && cards.count > 5
                                ShelfCarousel(
                                    shelf: shelf,
                                    items: canShowAll ? Array(cards.prefix(5)) : cards,
                                    onShowAll: canShowAll
                                        ? { showAllGrid = ShowAllGrid(title: shelf.title, items: cards) }
                                        : nil,
                                    inset: pagePadding
                                )
                                .padding(.horizontal, pagePadding)
                                .padding(.top, 32)
                            }
                        }

                        // On an artist page About closes the page, after the
                        // shelves, with the counts under the text (upstream).
                        if isArtist {
                            aboutSection(page, isArtist: true)
                        }
                    }
                    .frame(maxWidth: contentMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
                }
                .padding(.bottom, 36)
            }
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y > (headerHeight - 50)
            } action: { _, isScrolled in
                if scrolledPastHeader != isScrolled {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scrolledPastHeader = isScrolled
                    }
                }
            }
            #if os(iOS)
            // Only the artist's hero runs under the status bar; a release header
            // is a centred stack, and it starts below the navigation bar.
            .ignoresSafeArea(edges: isArtist ? .top : [])
            #endif
            .background {
                pageWash(tint: tint)
            }
            // Jumps to the playing track in a long list; only when it is in the loaded rows.
            .overlay(alignment: .bottomTrailing) {
                if !isArtist {
                    PlayingSongJumpButton(
                        songs: shownSongs(page),
                        fallbackArt: page.thumbnailUrl,
                        scroller: scroller
                    )
                    .padding(.trailing, pagePadding)
                    .padding(.bottom, 16)
                }
            }
            }
        }
        .task(id: "\(page.thumbnailUrl ?? "")|\(PlaylistCovers.shared.revision(browseId) ?? 0)") {
            // A pinned item keeps its Home tile current from the page itself.
            HomePins.shared.refresh(
                browseId: browseId, title: page.title,
                subtitle: page.subtitle, artworkUrl: page.thumbnailUrl
            )
            // A custom playlist cover is the header art (and so the page's tint).
            if let cover = PlaylistCovers.shared.data(for: browseId) { headerArt = cover } else { headerArt = await loadHeaderArt(page.thumbnailUrl) }
            await loadCanvas(page)
        }
    }

    @ViewBuilder
    private func detailActionsMenu(page: DetailPageModel?) -> some View {
        if let page {
            Menu {
                if let urlString = page.url, let url = URL(string: urlString) {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    if kind(of: page) == .artist {
                        Link(destination: url) {
                            Label("Open in YouTube Music", systemImage: "arrow.up.right.square")
                        }
                    }
                }
                if auth.signedIn, libraryId(page) != nil {
                    Button {
                        Task { await toggleSave(page) }
                    } label: {
                        Label(saved ? "Remove from Library" : "Add to Library",
                              systemImage: saved ? "checkmark.circle.fill" : "plus.circle")
                    }
                    .disabled(saving)
                }
                // Library pins hold playlists only.
                if kind(of: page) == .playlist, !pinned {
                    Button {
                        if PlaylistPinning.toggle(browseId: browseId) {
                            pinned = true
                        } else {
                            appModel.pinLimitAlert = true
                        }
                    } label: {
                        Label("Pin to Library", systemImage: "pin")
                    }
                } else if kind(of: page) == .playlist {
                    Button {
                        if PlaylistPinning.toggle(browseId: browseId) {
                            pinned = false
                        }
                    } label: {
                        Label("Unpin from Library", systemImage: "pin.slash")
                    }
                }
                homePinRow(page)
                if kind(of: page) == .playlist, page.playlistOwned == true {
                    Button {
                        renameTitle = page.title
                        renamePresented = true
                    } label: {
                        Label("Rename Playlist", systemImage: "pencil")
                    }
                    PlaylistCoverMenuItems(playlistId: browseId, title: page.title)
                    Button {
                        privacyPresented = true
                    } label: {
                        Label("Playlist Privacy…", systemImage: "lock")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .chromeGlass(in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
            }
            .buttonStyle(ProfileCircleButtonStyle())
            .accessibilityLabel("More Options")
        }
    }

    /// The artist page's hero: the photo edge to edge, fading into the page
    /// at its foot, with the name set huge over the bottom-left of it, and the
    /// action row beneath.
    ///
    /// Upstream's `ArtistHeader` plus `PageBackground`: an artist's picture is
    /// the page's colour story rather than a framed sleeve, which is what tells
    /// an artist page apart from a release at a glance.
    private func artistHeader(
        _ page: DetailPageModel,
        tint: ArtworkPalette.PageTint,
        artHeight: CGFloat
    ) -> some View {
        let title = page.title.isEmpty ? initialTitle : page.title
        let listeners = page.monthlyListenerCount.flatMap { $0.isEmpty ? nil : $0 }
            .map { $0.components(separatedBy: " ").first ?? $0 }

        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                // Clipped here rather than on the whole stack, so the glass
                // band below can run past the picture's foot.
                Color.clear
                    .frame(height: artHeight)
                    .frame(maxWidth: .infinity)
                    .overlay { heroImage(url: page.thumbnailUrl, data: headerArt, height: artHeight) }
                    .clipped()

                if let canvasURL {
                    CanvasPlayer(url: canvasURL, fallbackURL: canvasFallbackURL, isPlaying: true)
                        .frame(height: artHeight)
                        .clipped()
                }

                // The foot of the picture settles into the page so the name
                // reads on any photo.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.3),
                        // A dark foot in either appearance: the name is
                        // white and must keep 4.5:1 over any photo.
                        .init(color: .black.opacity(0.4), location: 0.65),
                        .init(color: .black.opacity(0.7), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: artHeight)
                .allowsHitTesting(false)

                // Upstream's glass across the picture's foot, under the name.
                mergeBand
                    .frame(height: 80)
                    .frame(maxWidth: .infinity)
                    .offset(y: 20)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 6) {
                    if let signature = artistSignature, signature.artistName == title {
                        VStack(alignment: .leading, spacing: 3) {
                            AsyncImage(url: signature.imageURL) { image in
                                image.resizable()
                                    .renderingMode(.template)
                                    .scaledToFit()
                                    .foregroundStyle(.white)
                            } placeholder: {
                                Text(title).font(DS.Typeface.display)
                            }
                            .frame(maxWidth: 320, maxHeight: 84, alignment: .leading)
                            .accessibilityLabel("Artist signature for \(title)")
                            Text("Signed by \(title)")
                                .font(DS.Typeface.micro)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    } else {
                        Text(title)
                            .font(DS.Typeface.display)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.5)
                            .shadow(color: .black.opacity(0.3), radius: 12, y: 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let listeners {
                        Text("\(listeners) monthly listeners")
                            .scaledFont(size: 14, relativeTo: .subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, pagePadding)
                .padding(.bottom, 14)
                .frame(maxWidth: contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                // A scrim sized to the text itself, so the white name keeps
                // at least 4.5:1 over a white photo however short the hero
                // is (a landscape window included).
                .background(alignment: .bottom) {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.6), location: 0.35),
                            .init(color: .black.opacity(0.78), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .padding(.top, -56)
                    .allowsHitTesting(false)
                }
                .environment(\.colorScheme, .dark)
            }
            .frame(height: artHeight)
            .frame(maxWidth: .infinity)

            // Upstream's header is the name (or its logo) alone: the
            // subscriber and listener counts also close the page, in About.
            if !page.songs.isEmpty {
                actionRow(page, tint: tint, isArtist: true)
                    .padding(.horizontal, pagePadding)
                    .padding(.vertical, 12)
                    .frame(maxWidth: contentMaxWidth, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
    }

    /// A release header, as a streaming client draws it: on a wide window the
    /// sleeve sits left with the type label, a huge title and the meta line
    /// beside it; on a phone the sleeve is centred (and shrinks away as the
    /// page scrolls) with the title and meta left-aligned under it. The
    /// action row follows either way.
    private func releaseHeader(
        _ page: DetailPageModel,
        tint: ArtworkPalette.PageTint,
        width: CGFloat
    ) -> some View {
        let lines = headerLines(page)
        // Only an album borrows its first track's artist when the header names
        // nobody: a playlist's first song is not its author.
        let borrowsCredit = lines.credit.isEmpty && kind(of: page) == .album
        let credit = borrowsCredit ? (page.songs.first?.artist ?? "") : lines.credit
        let artistId = kind(of: page) == .album ? page.songs.first?.artistId : nil
        let sleeve = releaseSleeve(width)
        let info = releaseInfoLine(page)
        let title = page.title.isEmpty ? initialTitle : page.title

        return VStack(alignment: .leading, spacing: isWide ? 24 : 14) {
            if isWide {
                HStack(alignment: .bottom, spacing: 24) {
                    releaseCover(page, side: sleeve)
                    VStack(alignment: .leading, spacing: 8) {
                        if let label = typeLabel(page) {
                            Text(label)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(DS.Palette.textPrimary)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(title)
                                .font(.system(size: 72, weight: .black))
                                .tracking(-1.5)
                                .foregroundStyle(DS.Palette.textPrimary)
                                .lineLimit(2)
                                .minimumScaleFactor(0.4)
                                .accessibilityAddTraits(.isHeader)
                            if page.isExplicit == true {
                                ExplicitMark(color: DS.Palette.textSubdued, size: 18)
                            }
                        }
                        metaLine(credit: credit, artistId: artistId, info: info)
                    }
                    .padding(.bottom, 4)
                }
            } else {
                releaseCover(page, side: sleeve)
                    .frame(maxWidth: .infinity)
                    .modifier(CollapsingCover(enabled: !reduceMotion))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(title)
                            .scaledFont(size: 24, weight: .bold, relativeTo: .title2)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                            .accessibilityAddTraits(.isHeader)
                        if page.isExplicit == true {
                            ExplicitMark(color: DS.Palette.textSubdued, size: 15)
                        }
                    }
                    metaLine(credit: credit, artistId: artistId, info: info)
                }
            }

            if !page.songs.isEmpty {
                actionRow(page, tint: tint, isArtist: false)
            } else if kind(of: page) == .playlist {
                // Nothing to play, but an empty playlist is still one to
                // rename or delete — and empty is when that is usually wanted.
                releaseMoreMenu(page)
            }
        }
        .frame(maxWidth: contentMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        .padding(.horizontal, pagePadding)
        .padding(.top, isWide ? 32 : 10)
        .padding(.bottom, 8)
    }

    /// The sleeve with its deep drop shadow, and the album's motion art over
    /// it when there is one.
    private func releaseCover(_ page: DetailPageModel, side: CGFloat) -> some View {
        ZStack {
            ArtworkView(url: page.thumbnailUrl, data: headerArt, side: side)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                .playlistCoverDropTarget(browseId, title: page.title, enabled: page.playlistOwned == true)
            if let canvasURL {
                CanvasPlayer(url: canvasURL, fallbackURL: canvasFallbackURL, isPlaying: true)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
    }

    /// "Artist • 2023 • 12 songs, 48 minutes": the credit bold (and a link to
    /// the artist when the album names one), the rest subdued.
    @ViewBuilder
    private func metaLine(credit: String, artistId: String?, info: String) -> some View {
        HStack(spacing: 0) {
            if !credit.isEmpty {
                if let artistId {
                    PushLink(destination: DetailView(browseId: artistId, initialTitle: credit)) {
                        Text(credit)
                            .scaledFont(size: 14, weight: .bold, relativeTo: .subheadline)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .lineLimit(1)
                            // The whole line's height is the target, not
                            // just the glyphs.
                            #if os(iOS)
                            .frame(minHeight: 44)
                            #else
                            .frame(minHeight: 32)
                            #endif
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(credit)
                        .scaledFont(size: 14, weight: .bold, relativeTo: .subheadline)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                }
            }
            if !info.isEmpty {
                Text(credit.isEmpty ? info : " • \(info)")
                    .scaledFont(size: 14, relativeTo: .subheadline)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .lineLimit(1)
            }
        }
    }

    /// YouTube's word for a release, in the app's language.
    private static func localizedKind(_ word: String) -> String {
        switch word.lowercased() {
        case "album": String(localized: "Album")
        case "playlist": String(localized: "Playlist")
        case "podcast": String(localized: "Podcast")
        case "episode": String(localized: "Episode")
        case "song": String(localized: "Song")
        default: word == word.uppercased() ? word : word.capitalized
        }
    }

    /// The small label above a release title: "Album", "Single", "Playlist".
    private func typeLabel(_ page: DetailPageModel) -> String? {
        let kinds = ["album", "single", "ep", "playlist", "podcast", "episode", "song", "video"]
        let word = page.subtitle
            .split(whereSeparator: { $0 == "•" || $0 == "·" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { kinds.contains($0.lowercased()) }
        if let word { return Self.localizedKind(word) }
        switch kind(of: page) {
        case .album: return String(localized: "Album")
        case .playlist: return String(localized: "Playlist")
        default: return nil
        }
    }

    /// The header's controls, the streaming client's action row: the big
    /// green Play, Shuffle, Save, Download and More. A wide window lines them
    /// up from the left behind Play; a phone puts the glyphs left and Shuffle
    /// with Play on the right, under the thumb. The artist page keeps Play,
    /// Shuffle and Subscribe (Follow's equivalent).
    private func actionRow(
        _ page: DetailPageModel,
        tint: ArtworkPalette.PageTint,
        isArtist: Bool
    ) -> some View {
        let isPlaying = controller.isPlaybackContextPlaying(browseId)
        return HStack(spacing: isWide ? 20 : 8) {
            if isArtist {
                DSPlayButton(isPlaying: isPlaying, size: 56) {
                    let entries = page.songs.map { toEntry($0, fallbackArt: fallbackArt(page)) }
                    controller.togglePlaybackContext(
                        entries, title: page.title, contextID: browseId,
                        shuffleRequested: controller.shuffleEnabled,
                        continuationToken: handoffContinuation(page)
                    )
                }
                .help(isPlaying ? "Pause" : "Play")

                shuffleControl

                // A guest sees Subscribe dimmed rather than missing, so the row
                // keeps its shape (upstream's disabled star).
                let subscription = auth.signedIn ? page.subscription : nil
                let isSub = subscription.map { subscriptionOverride ?? $0.subscribed } ?? false
                SubscribeCapsule(
                    subscribed: isSub,
                    disabled: subscription == nil || subscribing
                ) {
                    if let subscription {
                        Task { await toggleSubscription(subscription, artistName: page.title) }
                    }
                }
                CircleMenuButton(label: String(localized: "More actions")) {
                    homePinRow(page)
                }
                Spacer(minLength: 0)
            } else if isWide {
                DSPlayButton(isPlaying: isPlaying, size: 56) { playContext(page) }
                    .help(isPlaying ? "Pause" : "Play")
                shuffleControl
                releaseSecondaryControls(page, tint: tint)
                Spacer(minLength: 0)
            } else {
                // A phone row is six controls wide. It keeps its gaps when
                // they fit, closes them on a narrow screen, and at the very
                // narrowest (or at large text) breaks onto a second line, so
                // every control stays on screen.
                ViewThatFits(in: .horizontal) {
                    compactReleaseRow(page, tint: tint, spacing: 8, isPlaying: isPlaying)
                    compactReleaseRow(page, tint: tint, spacing: 0, isPlaying: isPlaying)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 0) {
                            releaseSecondaryControls(page, tint: tint)
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            compactPlayControls(page, isPlaying: isPlaying)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactReleaseRow(
        _ page: DetailPageModel,
        tint: ArtworkPalette.PageTint,
        spacing: CGFloat,
        isPlaying: Bool
    ) -> some View {
        HStack(spacing: spacing) {
            releaseSecondaryControls(page, tint: tint)
            Spacer(minLength: 0)
            compactPlayControls(page, isPlaying: isPlaying)
        }
    }

    @ViewBuilder
    private func compactPlayControls(_ page: DetailPageModel, isPlaying: Bool) -> some View {
        shuffleControl
        DSPlayButton(isPlaying: isPlaying, size: 56) { playContext(page) }
    }

    /// Save, Download, Search and More: the same controls in either layout.
    @ViewBuilder
    private func releaseSecondaryControls(_ page: DetailPageModel, tint: ArtworkPalette.PageTint) -> some View {
        if auth.signedIn, libraryId(page) != nil {
            CircleIconButton(
                icon: Image(systemName: saved ? "checkmark.circle.fill" : "plus.circle"),
                label: saved ? String(localized: "Remove from Library") : String(localized: "Add to Library"),
                active: saved,
                disabled: saving
            ) {
                Task { await toggleSave(page) }
            }
        }

        downloadMenu(page)

        CircleIconButton(
            icon: Image(systemName: searching ? "xmark" : "magnifyingglass"),
            label: searching ? String(localized: "Close search") : String(localized: "Search this list"),
            active: searching
        ) {
            withAnimation(.easeInOut(duration: 0.2)) {
                if searching { filter = "" }
                searching.toggle()
            }
        }

        releaseMoreMenu(page)
    }

    /// The collection's download state as the row's arrow, opening the same
    /// download rows the More menu carries.
    private func downloadMenu(_ page: DetailPageModel) -> some View {
        CollectionDownloadButton(browseId: browseId, title: page.title)
    }

    private var shuffleControl: some View {
        CircleIconButton(icon: Image(.bchShuffle), label: controller.shuffleLabel, active: controller.shuffleEnabled) {
            controller.cycleShuffle()
        }
        .modifier(SmartShuffleBadge(shown: controller.shuffleState == .smart))
    }

    private func playContext(_ page: DetailPageModel) {
        controller.togglePlaybackContext(
            page.songs.map { toEntry($0, fallbackArt: fallbackArt(page)) }, title: page.title,
            contextID: browseId, continuationToken: handoffContinuation(page)
        )
    }

    /// An artist's overflow: the page's own actions, none of which belong in the
    /// top bar because the bar is about the page and this is about the artist.
    /// A release's overflow: the queue rows upstream's page-level sheet keeps
    /// (MainActivity.kt:3855, `fromCard = false` — play next and add to queue
    /// without taking over playback), the collection's download state, and
    /// for a playlist of one's own the management rows.
    private func releaseMoreMenu(_ page: DetailPageModel) -> some View {
        CircleMenuButton(label: String(localized: "More actions")) {
            Button("Play Next") {
                controller.playNext(page.songs.map { toEntry($0, fallbackArt: fallbackArt(page)) })
                toast.queueNotice(String(localized: "Playing next: \(page.title)"))
            }
            .disabled(page.songs.isEmpty)
            Button("Add to Queue") {
                for entry in page.songs.map({ toEntry($0, fallbackArt: fallbackArt(page)) }) {
                    controller.addToQueue(entry)
                }
                toast.queueNotice(String(localized: "Added \(page.songs.count) tracks to the queue"))
            }
            .disabled(page.songs.isEmpty)
            if auth.signedIn, libraryId(page) != nil {
                Button(saved ? "Remove from Library" : "Add to Library",
                       systemImage: saved ? "checkmark.circle.fill" : "plus.circle") {
                    Task { await toggleSave(page) }
                }
                .disabled(saving)
            }
            if kind(of: page) == .playlist {
                Button(pinned ? "Unpin from Library" : "Pin to Library") {
                    if PlaylistPinning.toggle(browseId: browseId) {
                        pinned.toggle()
                    } else {
                        appModel.pinLimitAlert = true
                    }
                }
            }
            homePinRow(page)
            CollectionDownloadActions(browseId: browseId, title: page.title)
            if kind(of: page) == .playlist, page.playlistOwned == true {
                // Reordering is EditMode's drag, which is iOS-only; the Mac
                // list reorders by click-to-move and needs no door to it.
                #if os(iOS)
                Button("Reorder Songs") {
                    editMode = .active
                }
                .disabled(page.songs.isEmpty)
                #else
                Button("Reorder Songs") {
                    macReordering = true
                }
                .disabled(page.songs.count < 2)
                #endif
                Button("Rename Playlist…") {
                    renameTitle = page.title
                    renamePresented = true
                }
                PlaylistCoverMenuItems(playlistId: browseId, title: page.title)
                Button("Privacy: \(currentPrivacy(page).capitalized)") {
                    privacyPresented = true
                }
                Button("Remove Duplicates") {
                    Task { await removeDuplicates() }
                }
                Button("Delete Playlist", role: .destructive) {
                    confirmDelete(page)
                }
            }
        }
    }

    /// Pin to / Unpin from Home for this page's playlist, album or artist.
    private func homePinRow(_ page: DetailPageModel) -> some View {
        HomePinMenuButton(
            browseId: browseId,
            title: page.title.isEmpty ? initialTitle : page.title,
            subtitle: page.subtitle,
            artworkUrl: page.thumbnailUrl
        )
    }

    private func confirmDelete(_ page: DetailPageModel) {
        toast.requestConfirmation(ConfirmationRequest(
            title: String(localized: "Delete this playlist?"),
            message: String(localized: "“\(page.title)” will be removed from your YouTube Music account. This cannot be undone."),
            confirm: String(localized: "Delete Playlist")
        ) {
            Task { await deletePlaylist(page) }
        })
    }

    /// Deletes an owned playlist and leaves the dead page behind it.
    private func deletePlaylist(_ page: DetailPageModel) async {
        if let failure = await LibraryActions.deletePlaylist(playlistId: browseId) {
            toast.show(String(localized: "Couldn't delete it — \(failure)"), kind: .failure)
            return
        }
        NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
        // The Mac's split view has no stack to pop: its detail column keeps the
        // deleted page unless the shell moves the sidebar selection. Carry the
        // id so only the page that was deleted is replaced.
        NotificationCenter.default.post(
            name: .playlistDeleted, object: nil, userInfo: ["browseId": browseId]
        )
        toast.show(String(localized: "Deleted \(page.title)"))
        dismiss()
    }

    /// Sleek inline filter bar displayed when searching is toggled on.
    private func searchField(tint: ArtworkPalette.PageTint) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(DS.Palette.textSubdued)
                .frame(width: 16, height: 16)
            TextField("Search this list", text: $filter)
                .textFieldStyle(.plain)
            if !filter.isEmpty {
                Button {
                    filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DS.Palette.textSubdued)
                        #if os(iOS)
                        .frame(width: 44, height: 44)
                        #else
                        .frame(width: 32, height: 32)
                        #endif
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .scaledFont(size: 14, relativeTo: .callout)
        .foregroundStyle(DS.Palette.textPrimary)
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(DS.Palette.highlight, in: RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        .frame(maxWidth: isWide ? 360 : .infinity, alignment: .leading)
        .padding(.horizontal, pagePadding)
        .padding(.bottom, 12)
    }

    /// "About the artist" / "About the album". An artist's section also holds
    /// the subscriber and listener counts, so a page with no blurb still gets
    /// it; the signature goes here only when the header could not show it.
    @ViewBuilder
    private func aboutSection(_ page: DetailPageModel, isArtist: Bool) -> some View {
        let desc = page.description.flatMap { $0.isEmpty ? nil : $0 }
        let hasStats = isArtist && (page.subscriberCountText != nil || page.monthlyListenerCount != nil)
        let title = page.title.isEmpty ? initialTitle : page.title
        let footerSignature = isArtist ? artistSignature.flatMap { $0.artistName == title ? nil : $0 } : nil
        if kind(of: page) != .playlist, desc != nil || hasStats || footerSignature != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text(isArtist ? "About the artist" : "About the album")
                    .font(DS.Typeface.section)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let desc {
                    Text(desc)
                        .scaledFont(size: 14, relativeTo: .callout)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .textSelection(.enabled)
                }
                if hasStats {
                    artistStatsRow(page: page)
                        .padding(.top, 2)
                }
                if let signature = footerSignature {
                    AsyncImage(url: signature.imageURL) { image in
                        image.resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .foregroundStyle(.primary)
                    } placeholder: {
                        Color.clear
                    }
                    .frame(maxWidth: 260, maxHeight: 100, alignment: .leading)
                    .accessibilityLabel("Artist signature for \(signature.artistName)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Metrics.pagePadding)
            .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Metrics.panelRadius, style: .continuous))
            .padding(.horizontal, pagePadding)
            .padding(.top, 32)
        }
    }

    /// Upstream's `ArtistStatsRow`: the two counts stacked and left-aligned
    /// with the About text above them. YouTube's count already says
    /// "1.2M subscribers", so only the number is kept and the label re-said.
    private func artistStatsRow(page: DetailPageModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let sub = page.subscriberCountText, !sub.isEmpty {
                let text = sub.components(separatedBy: " ").first ?? sub
                statChip(icon: "person.2.fill", text: String(localized: "\(text) subscribers"))
            }
            if let monthly = page.monthlyListenerCount, !monthly.isEmpty {
                let text = monthly.components(separatedBy: " ").first ?? monthly
                statChip(icon: "waveform", text: String(localized: "\(text) monthly listeners"))
            }
        }
    }

    private func statChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(DS.Palette.textSubdued)
            Text(text)
                .scaledFont(size: 13, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(DS.Palette.textPrimary)
        }
    }

    @ViewBuilder
    private func heroImage(url: String?, data: Data?, height: CGFloat) -> some View {
        Group {
            if let data, let image = PlatformImage(data: data) {
                #if os(iOS)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            } else if let url, let image = ArtworkCache.shared.get(url) {
                #if os(iOS)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                #else
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                #endif
            } else if let url, let imageURL = URL(string: SharedArtwork.sized(url, 720) ?? url) {
                AsyncImage(url: imageURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Rectangle().fill(DS.Palette.highlight)
                    }
                }
            } else {
                Rectangle().fill(DS.Palette.highlight)
            }
        }
        .frame(height: height)
        .clipped()
    }

    /// One pane of glass across the artwork/page join, masked to arrive from
    /// nothing and leave to nothing so neither of its own edges shows.
    /// Skipped with Reduce Motion's blur sibling (`reduce_dynamic_blur`), like
    /// upstream, leaving the gradient to settle the join on its own.
    @ViewBuilder
    private var mergeBand: some View {
        if PlatformSettings.shared.getBoolean(key: "reduce_dynamic_blur", default: false) {
            EmptyView()
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.5),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
    }

    /// The page behind everything: the base colour with the artwork's tint
    /// washing down from the top.
    private func pageWash(tint: ArtworkPalette.PageTint) -> some View {
        ZStack(alignment: .top) {
            DS.Palette.base
            DS.headerGradient(tint.wash, height: 460)
                .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }

    /// The sleeve size a release header uses at this window width.
    private func releaseSleeve(_ width: CGFloat) -> CGFloat {
        isWide ? 232 : min(250, max(160, width * 0.62))
    }

    /// "2023 · 12 songs · 48 minutes" — the line under a release's credit.
    ///
    /// The year comes from the subtitle YouTube already sends; the count and the
    /// length are this page's own rows, so a playlist shows its real running
    /// time rather than a catalogue figure (F10).
    private func releaseInfoLine(_ page: DetailPageModel) -> String {
        let songs = page.songs
        let partial = hasMoreSongs
        var pieces: [String] = []
        if let year = releaseYear(page) { pieces.append(year) }
        if !songs.isEmpty {
            // A long playlist arrives a page at a time. Until the last page has
            // landed, the count is "at least this many" and the length is a
            // fragment, so neither is presented as if it were the total.
            pieces.append(partial
                ? String(localized: "\(songs.count)+ songs")
                : String(localized: "\(songs.count) songs"))
            if !partial {
                let total = songs.reduce(0) { $0 + durationToSeconds($1.durationText) }
                if total > 0 { pieces.append(lengthText(total)) }
            }
        }
        return pieces.joined(separator: " · ")
    }

    /// Whether YouTube still has rows for this page that haven't been fetched.
    ///
    /// The detail page loads one page and asks for the next when the list is
    /// scrolled to its end, so the songs in memory are a window onto the
    /// playlist until this is false.
    private var hasMoreSongs: Bool {
        !(continuation ?? "").isEmpty
    }

    private var needsAllSongs: Bool {
        !filter.isEmpty || (page.map { activeSort($0) != .custom } ?? false) || removingDuplicates
            || selectingAll
    }

    private var allPagesKey: String {
        "\(needsAllSongs)|\(loading)|\(pageRequestID)|\(pagingAttempt)"
    }

    private func loadAllPages() async -> Bool {
        await PlaylistPaging.readAll(token: { continuation }) {
            requestMoreIfNeeded()
            await loadMoreTask?.value
        }
    }

    /// Shown while the list is filtered, sorted or de-duplicated and pages are
    /// still missing, so partial results do not read as the whole answer.
    @ViewBuilder
    private var allSongsStatus: some View {
        if needsAllSongs, hasMoreSongs {
            HStack(spacing: 8) {
                if pagingFailed {
                    Text("Couldn't load all songs")
                    Button("Try Again") { pagingAttempt += 1 }
                } else {
                    ProgressView().controlSize(.small)
                    Text("Loading all songs…")
                }
            }
            .scaledFont(size: 13, weight: .medium, relativeTo: .callout)
            .foregroundStyle(DS.Palette.textSubdued)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    /// The four-digit year in a page subtitle, when it has one.
    private func releaseYear(_ page: DetailPageModel) -> String? {
        page.subtitle
            .split(whereSeparator: { $0 == "•" || $0 == "·" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.count == 4 && $0.allSatisfy(\.isNumber) }
    }

    /// "48 minutes", or "1 hour 12 minutes" past the hour.
    private func lengthText(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 60 {
            return String(localized: "\(minutes) minutes")
        }
        let hours = minutes / 60
        let rest = minutes % 60
        let hourLabel = String(localized: "\(hours) hours")
        return rest == 0 ? hourLabel : "\(hourLabel) " + String(localized: "\(rest) minutes")
    }

    /// An artist's "Latest release" carousel, which the header promotes to a
    /// card of its own when there is one.
    private func latestReleaseShelf(_ page: DetailPageModel) -> FeedShelf? {
        page.sections.first {
            $0.title.localizedCaseInsensitiveContains("latest release") && !$0.items.isEmpty
        }
    }

    /// "Discography ›": every album, single and EP, newest first.
    private func discographyRow(artist: String, shelves: [FeedShelf]) -> some View {
        Button {
            discography = DiscographyRequest(artist: artist, shelves: shelves)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.stack.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(DS.Palette.highlight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Discography")
                        .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                        .foregroundStyle(DS.Palette.textPrimary)
                    Text("Albums, singles and EPs")
                        .scaledFont(size: 13, relativeTo: .footnote)
                        .foregroundStyle(DS.Palette.textSubdued)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DS.Palette.textSubdued)
            }
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(DSPressScale())
        .accessibilityHint("Shows every release by \(artist)")
    }

    /// The cards a shelf should draw.
    ///
    /// An artist's latest release is promoted to the card under the header, so
    /// its first card is not drawn twice — but only that card. The shelf itself
    /// keeps its title and the rest of its releases, which used to disappear
    /// with it.
    private func carouselItems(_ shelf: FeedShelf, page: DetailPageModel) -> [ShelfCard] {
        guard shelf.id == latestReleaseShelf(page)?.id else { return shelf.items }
        return Array(shelf.items.dropFirst())
    }

    /// The promoted latest release: sleeve, title, credit, tappable through to
    /// the release's own page.
    @ViewBuilder
    private func latestReleaseCard(_ card: ShelfCard) -> some View {
        HStack(spacing: 14) {
            if let id = card.browseId, !id.isEmpty {
                PushLink(destination: DetailView(browseId: id, initialTitle: card.title)) {
                    latestReleaseBody(card)
                }
                .buttonStyle(.plain)
            } else {
                latestReleaseBody(card)
            }

            // The save circle is a sibling of the link, never inside its label:
            // a Button nested in a NavigationLink label is unreliable (the tap
            // opens the release or is swallowed), so the circle sits beside it.
            if auth.signedIn, latestReleaseLibraryId != nil {
                CircleIconButton(
                    icon: Image(systemName: latestReleaseSaved ? "checkmark" : "plus"),
                    label: latestReleaseSaved ? String(localized: "Remove from Library") : String(localized: "Add to Library"),
                    size: 44,
                    active: latestReleaseSaved,
                    disabled: savingLatestRelease
                ) {
                    Task { await toggleLatestReleaseSave() }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: contentMaxWidth)
        .dsHover(radius: DS.Metrics.panelRadius, rest: DS.Palette.surface)
    }

    private func latestReleaseBody(_ card: ShelfCard) -> some View {
        HStack(spacing: 14) {
            ArtworkView(url: card.thumbnailUrl, data: nil, side: 72)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                .shapeShadow(RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous), color: .black.opacity(0.4), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text("Latest Release")
                    .font(DS.Typeface.micro)
                    .foregroundStyle(DS.Palette.textSubdued)
                Text(card.title)
                    .scaledFont(size: 16, weight: .bold, relativeTo: .headline)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                if let subtitle = card.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .scaledFont(size: 13, relativeTo: .subheadline)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(.bchChevronRight)
                .resizable()
                .scaledToFit()
                .frame(width: 12)
                .foregroundStyle(DS.Palette.textSubdued)
        }
        .contentShape(.rect)
    }

    /// Upstream's `playtimeSummary`: "16 songs, 48 minutes"
    private func playtimeSummary(_ songs: [DetailPageModel.SongPayload]) -> String {
        // Same rule as the header: a partial list gets a floor, not a total.
        if hasMoreSongs {
            return String(localized: "\(songs.count)+ songs")
        }
        let count = String(localized: "\(songs.count) songs")
        let totalSeconds = songs.reduce(0) { sum, s in
            sum + durationToSeconds(s.durationText)
        }
        let minutes = totalSeconds / 60
        guard minutes > 0 else { return count }
        if minutes < 60 {
            return "\(count), " + String(localized: "\(minutes) minutes")
        } else {
            let hours = minutes / 60
            let rest = minutes % 60
            let hourLabel = String(localized: "\(hours) hours")
            return rest == 0 ? "\(count), \(hourLabel)" : "\(count), \(hourLabel) " + String(localized: "\(rest) minutes")
        }
    }

    private func durationToSeconds(_ text: String?) -> Int {
        guard let text else { return 0 }
        let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        switch parts.count {
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return 0
        }
    }

    /// Sorting applies to playlists only; albums keep their track order.
    private func activeSort(_ page: DetailPageModel) -> PlaylistSort {
        kind(of: page) == .playlist ? sort : .custom
    }

    private func orderedSongs(_ page: DetailPageModel) -> [DetailPageModel.SongPayload] {
        activeSort(page).apply(page.songs)
    }

    /// The rows the track list shows: the sort, narrowed by the in-page search.
    private func shownSongs(_ page: DetailPageModel) -> [DetailPageModel.SongPayload] {
        let ordered = orderedSongs(page)
        guard !filter.isEmpty else { return ordered }
        return ordered.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.artist.localizedCaseInsensitiveContains(filter)
        }
    }

    private func toggleSelection(_ rowID: String) {
        guard var set = selection else { return }
        if set.contains(rowID) { set.remove(rowID) } else { set.insert(rowID) }
        selection = set
    }

    /// The selected songs in the order the list shows them.
    private func selectedSongs(_ page: DetailPageModel) -> [DetailPageModel.SongPayload] {
        guard let selection else { return [] }
        return orderedSongs(page).filter { selection.contains($0.rowID) }
    }

    private func playlistTools(_ page: DetailPageModel) -> some View {
        let fallback = page.thumbnailUrl
        let owned = kind(of: page) == .playlist && page.playlistOwned == true && auth.signedIn
        return PlaylistToolsBar(
            sort: $sort,
            sortable: kind(of: page) == .playlist,
            selection: $selection,
            allRowIDs: orderedSongs(page).map(\.rowID),
            canRemove: owned,
            hasMore: hasMoreSongs,
            selectAll: { Task { await selectAllSongs() } },
            play: {
                let entries = selectedSongs(page).map { toEntry($0, fallbackArt: fallback) }
                guard !entries.isEmpty else { return }
                controller.play(entries, at: 0, context: page.title, contextID: nil,
                                shuffleRequested: controller.shuffleEnabled, boundedContext: true)
                selection = nil
            },
            playNext: {
                let entries = selectedSongs(page).map { toEntry($0, fallbackArt: fallback) }
                controller.playNext(entries)
                toast.queueNotice(String(localized: "\(entries.count) songs play next"))
                selection = nil
            },
            addToQueue: {
                let entries = selectedSongs(page).map { toEntry($0, fallbackArt: fallback) }
                entries.forEach { controller.addToQueue($0) }
                toast.queueNotice(String(localized: "Added \(entries.count) songs to the queue"))
                selection = nil
            },
            addToPlaylist: {
                let entries = selectedSongs(page).map { toEntry($0, fallbackArt: fallback) }
                guard !entries.isEmpty else { return }
                bulkPlaylistRequest = QueuePlaylistPickerRequest(entries: entries)
                selection = nil
            },
            remove: { confirmRemoveSelected(page) }
        )
    }

    /// Select All means the whole playlist, so read the remaining pages first.
    private func selectAllSongs() async {
        guard !selectingAll else { return }
        let generation = PageSession.generation()
        selectingAll = true
        defer { selectingAll = false }
        let complete = await loadAllPages()
        guard generation == PageSession.generation(), !Task.isCancelled, selection != nil else { return }
        guard complete, let page else {
            toast.show(String(localized: "Couldn't load all songs"), kind: .failure)
            return
        }
        selection = Set(orderedSongs(page).map(\.rowID))
    }

    private func confirmRemoveSelected(_ page: DetailPageModel) {
        // Same ids the single-row Remove sends (ActionMenus.songContextMenu).
        let rows = selectedSongs(page).compactMap { song in song.setVideoId.map { ($0, song.removedVideoId ?? song.videoId) } }
        guard !rows.isEmpty else { return }
        let playlistId = browseId
        let count = rows.count
        toast.requestConfirmation(ConfirmationRequest(
            title: String(localized: "Remove \(count) songs?"),
            message: String(localized: "They will be removed from this playlist. This cannot be undone."),
            confirm: String(localized: "Remove from Playlist")
        ) {
            selection = nil
            Task {
                var failed = 0
                for (setVideoId, videoId) in rows {
                    if await LibraryActions.removeFromPlaylist(playlistId: playlistId, setVideoId: setVideoId, videoId: videoId) != nil {
                        failed += 1
                    }
                }
                if failed == 0 {
                    toast.show(String(localized: "Removed \(count) songs"))
                } else {
                    toast.show(String(localized: "Couldn't remove \(failed) of \(count) songs"), kind: .failure)
                }
            }
        })
    }

    @ViewBuilder
    private func trackList(_ page: DetailPageModel, width: CGFloat) -> some View {
        let fallback = page.thumbnailUrl
        let ordered = orderedSongs(page)
        let songs = filter.isEmpty ? ordered : ordered.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.artist.localizedCaseInsensitiveContains(filter)
        }
        // Reorder needs the playlist's own order, all rows and no selection.
        let owned = page.playlistOwned == true && filter.isEmpty && activeSort(page) == .custom && selection == nil
        // Smart Shuffle's picks live in the queue only: the playlist page
        // shows the playlist itself, nothing mixed in that looks part of it.

        allSongsStatus

        if kind(of: page) == .artist {
            VStack(alignment: .leading, spacing: 8) {
                Text("Top songs")
                    .font(DS.Typeface.section)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                artistTopSongs(page, songs: songs, width: width, fallback: fallback)
            }
        } else if owned, ownedListEditable {
                tableHeader(showsAlbum: kind(of: page) == .playlist)
                List {
                    ForEach(Array(songs.enumerated()), id: \.element.rowID) { index, song in
                        VStack(spacing: 0) {
                            SongRow(
                                entry: toEntry(song, fallbackArt: fallback),
                                play: {
                                    controller.play(
                                        page.songs.map { toEntry($0, fallbackArt: fallback) },
                                        at: index,
                                        context: page.title, contextID: browseId,
                                        shuffleRequested: controller.shuffleEnabled,
                                        boundedContext: true, continuationToken: handoffContinuation(page)
                                    )
                                },
                                playNext: { controller.playNext(toEntry(song, fallbackArt: fallback)) },
                                addToQueue: { controller.addToQueue(toEntry(song, fallbackArt: fallback)) },
                                playlistBrowseId: browseId,
                                playlistOwned: true,
                                index: tableIndex(index),
                                showsAlbum: kind(of: page) == .playlist
                            )
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                        .listRowBackground(Color.clear)
                        .id(song.rowID)
                        .onAppear {
                            if song.rowID == songs.last?.rowID {
                                requestMoreIfNeeded()
                            }
                        }
                    }
                    .onMove { source, dest in
                        Task { await reorder(from: source, to: dest) }
                    }
                    #if os(iOS)
                    // Edit mode's red minus: the quick way to clear out songs.
                    .onDelete { offsets in
                        guard auth.signedIn, let index = offsets.first, songs.indices.contains(index),
                              let setVideoId = songs[index].setVideoId else { return }
                        PlaylistRemoval.confirm(entry: toEntry(songs[index], fallbackArt: fallback),
                                                playlistBrowseId: browseId, setVideoId: setVideoId, toast: toast)
                    }
                    #endif
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                // A scroll-disabled List takes the height it is given; give it
                // more than the rows need, never less (rows drawn a little
                // taller than the estimate hid the last songs of long lists).
                .frame(minHeight: CGFloat(max(songs.count, 1)) * (DS.Metrics.rowHeight + 12) + 24)
                #if os(iOS)
                // Owned playlists are reorderable, so they get a real edit mode
                // with an explicit Reorder control rather than being permanently
                // in one — see the note in `NowPlayingView.UpNextPane`.
                .environment(\.editMode, $editMode)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !songs.isEmpty {
                        HStack {
                            Spacer()
                            Button(editMode == .active ? "Done" : "Edit") {
                                withAnimation {
                                    editMode = editMode == .active ? .inactive : .active
                                }
                            }
                            .scaledFont(size: 14, weight: .bold, relativeTo: .callout)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .frame(minHeight: 44)
                            .padding(.trailing, 16)
                            .padding(.bottom, 4)
                        }
                    }
                }
                #else
                .safeAreaInset(edge: .top, spacing: 0) {
                    HStack {
                        Spacer()
                        Button("Done") { macReordering = false }
                            .scaledFont(size: 14, weight: .bold, relativeTo: .callout)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .buttonStyle(.plain)
                            .frame(minHeight: 32)
                            .padding(.trailing, 16)
                            .padding(.bottom, 4)
                    }
                }
                #endif
                // ↑/↓ walk this page's tracks, so a release can be read without
                // reaching for the mouse: the keyboard focus follows the selection
                // and Return plays whatever the arrows landed on.
                .rowKeyboardNavigation(ids: songs.map { toEntry($0, fallbackArt: fallback).id })
            } else {
                #if os(iOS)
                if owned, !songs.isEmpty {
                    // The reorderable List builds every row (and so pages the
                    // whole playlist in); it is only used while reordering.
                    HStack {
                        Spacer()
                        Button("Edit") { withAnimation { editMode = .active } }
                            .scaledFont(size: 14, weight: .bold, relativeTo: .callout)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .frame(minHeight: 44)
                            .padding(.trailing, 16)
                    }
                }
                #else
                if owned, songs.count > 1 {
                    HStack {
                        Spacer()
                        Button("Reorder") { macReordering = true }
                            .scaledFont(size: 13, weight: .bold, relativeTo: .callout)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .buttonStyle(.plain)
                            .frame(minHeight: 32)
                            .padding(.trailing, 16)
                    }
                }
                #endif
                tableHeader(showsAlbum: kind(of: page) == .playlist)
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.rowID) { index, song in
                        let row = SongRow(
                            entry: toEntry(song, fallbackArt: fallback),
                            play: {
                                controller.play(
                                    ordered.map { toEntry($0, fallbackArt: fallback) },
                                    at: ordered.firstIndex(where: { $0.rowID == song.rowID }) ?? index,
                                    context: page.title, contextID: browseId,
                                    shuffleRequested: controller.shuffleEnabled,
                                    boundedContext: true, continuationToken: handoffContinuation(page)
                                )
                            },
                            playNext: { controller.playNext(toEntry(song, fallbackArt: fallback)) },
                            addToQueue: { controller.addToQueue(toEntry(song, fallbackArt: fallback)) },
                            playlistBrowseId: browseId,
                            playlistOwned: page.playlistOwned == true,
                            index: tableIndex(index),
                            showsAlbum: kind(of: page) == .playlist
                        )
                        Group {
                            if let selected = selection {
                                SelectableTrackRow(selected: selected.contains(song.rowID)) {
                                    toggleSelection(song.rowID)
                                } row: { row }
                            } else {
                                row
                            }
                        }
                        .id(song.rowID)
                        .onAppear {
                            if song.rowID == songs.last?.rowID {
                                requestMoreIfNeeded()
                            }
                        }
                    }
                }
                .rowKeyboardNavigation(ids: songs.map { toEntry($0, fallbackArt: fallback).id })
            }
    }

    /// Whether an owned playlist shows the reorderable List: on iOS only while
    /// reordering (a scroll-disabled List lays out every row at once, and its
    /// last row's onAppear then fetched page after page). The Mac drags rows
    /// in place, so it keeps the List.
    private var ownedListEditable: Bool {
        #if os(iOS)
        editMode == .active
        #else
        macReordering
        #endif
    }

    /// The Mac track table's row number; a phone row has none.
    private func tableIndex(_ offset: Int) -> Int? {
        #if os(macOS)
        offset + 1
        #else
        nil
        #endif
    }

    /// The Mac track table's column heads, matching `SongRow`'s table layout.
    @ViewBuilder
    private func tableHeader(showsAlbum: Bool) -> some View {
        #if os(macOS)
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Text(verbatim: "#").frame(width: DS.Metrics.trackIndexWidth, alignment: .trailing)
                Color.clear.frame(width: 40, height: 1)
                Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                if showsAlbum {
                    Text("Album").frame(maxWidth: .infinity, alignment: .leading)
                }
                Color.clear.frame(width: 60, height: 1)
                Image(systemName: "clock")
                    .frame(minWidth: 44, alignment: .trailing)
                    .accessibilityLabel("Duration")
                Color.clear.frame(width: 32, height: 1)
            }
            .font(.system(size: 14))
            .foregroundStyle(DS.Palette.textSubdued)
            .padding(.horizontal, 8)
            Rectangle()
                .fill(DS.Palette.divider)
                .frame(height: 1)
        }
        .padding(.bottom, 8)
        .accessibilityHidden(true)
        #endif
    }

    /// An artist's top songs as upstream lays them out: columns of four, at most
    /// twenty songs, in a carousel that snaps column by column. The next column
    /// peeks in at the edge so the reader can tell there is more. A tap plays
    /// the twenty in order from that song.
    private func artistTopSongs(
        _ page: DetailPageModel,
        songs: [DetailPageModel.SongPayload],
        width: CGFloat,
        fallback: String?
    ) -> some View {
        let top = Array(songs.prefix(20))
        let columns = stride(from: 0, to: top.count, by: 4).map { Array(top[$0..<min($0 + 4, top.count)]) }
        // One column fills the width minus a peek on a phone; wider layouts
        // fit as many 360 pt columns as there is room for.
        let columnWidth = min(max(width - 32 - 36, 260), isWide ? 420 : 360)
        let queue = top.map { toEntry($0, fallbackArt: fallback) }
        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, column in
                    VStack(spacing: 0) {
                        ForEach(Array(column.enumerated()), id: \.element.videoId) { rowIndex, song in
                            SongRow(
                                entry: toEntry(song, fallbackArt: fallback),
                                play: {
                                    controller.play(
                                        queue, at: columnIndex * 4 + rowIndex,
                                        context: page.title, contextID: browseId,
                                        shuffleRequested: controller.shuffleEnabled,
                                        boundedContext: true, continuationToken: handoffContinuation(page)
                                    )
                                },
                                playNext: { controller.playNext(toEntry(song, fallbackArt: fallback)) },
                                addToQueue: { controller.addToQueue(toEntry(song, fallbackArt: fallback)) },
                                index: tableIndex(columnIndex * 4 + rowIndex)
                            )
                        }
                    }
                    .frame(width: columnWidth, alignment: .top)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        // The track list is padded 16 on each side; the carousel runs to the
        // screen edge and insets its content instead, so columns scroll under
        // the margin rather than being clipped at it.
        .padding(.horizontal, -16)
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }

    private func toEntry(_ s: DetailPageModel.SongPayload, fallbackArt: String? = nil) -> QueueEntry {
        s.asEntry(fallbackArt: fallbackArt)
    }

    private func fallbackArt(_ page: DetailPageModel) -> String? {
        page.thumbnailUrl
    }

    /// The suggested tracks worth showing: nothing already on the playlist,
    /// and narrowed by the in-page search exactly as the track list is —
    /// upstream filters `suggestedSongs` with the same query.
    private func visibleSuggestions(_ page: DetailPageModel) -> [DetailPageModel.SongPayload] {
        let inPlaylist = Set(page.songs.map { $0.videoId })
        return suggested.filter { song in
            !inPlaylist.contains(song.videoId)
                && (filter.isEmpty
                    || song.title.localizedCaseInsensitiveContains(filter)
                    || song.artist.localizedCaseInsensitiveContains(filter))
        }
    }

    /// One row under "Suggested" — a track YouTube offers to round the playlist
    /// out but that was never added. On a playlist of the listener's own the
    /// trailing plus is the point of the row: it files the track onto the
    /// playlist (upstream's `SuggestedSongRow` / `addSuggestedSong`).
    @ViewBuilder
    private func suggestedRow(_ song: DetailPageModel.SongPayload, page: DetailPageModel) -> some View {
        let entry = toEntry(song, fallbackArt: fallbackArt(page))
        let canAdd = kind(of: page) == .playlist && page.playlistOwned == true && auth.signedIn
        HStack(spacing: 8) {
            SongRow(
                entry: entry,
                play: { controller.playRadio(entry) },
                playNext: { controller.playNext(entry) },
                addToQueue: { controller.addToQueue(entry) }
            )
            if canAdd {
                Button {
                    Task { await addSuggested(song, to: page) }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(DS.Palette.textSubdued)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(song.title) to \(page.title)")
            }
        }
        .padding(.horizontal, pagePadding - 8)
    }

    /// Adds one of the suggested tracks to this playlist: out of the Suggested
    /// section and into the track list above it. Both halves, because either
    /// alone is a worse answer than doing nothing — only removing it reads as
    /// the track having been discarded, and only adding it leaves YouTube
    /// suggesting a track that is now in the playlist.
    private func addSuggested(_ song: DetailPageModel.SongPayload, to page: DetailPageModel) async {
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        let failure = await LibraryActions.addToPlaylist(playlistId: playlistId, videoId: song.videoId)
        guard !Task.isCancelled else { return }
        if let failure {
            toast.show(String(localized: "Couldn't add it — \(failure)"), kind: .failure)
            return
        }
        suggested.removeAll { $0.videoId == song.videoId }
        var next = page
        if !next.songs.contains(where: { $0.videoId == song.videoId }) {
            next.songs.append(song)
        }
        self.page = next
        NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
        toast.show(String(localized: "Added to \(page.title)"))
    }

    /// Fills the Suggested section from YouTube Music's radio for this
    /// playlist's own tracks when the page brought no suggestions of its own —
    /// upstream's `suggestFor`. YouTube's own suggestions arrive after the last
    /// page of a long playlist, so a playlist still filling in is given the
    /// chance to bring them first; the radio fill waits for the last page.
    private func fillRadioSuggestionsIfNeeded() {
        guard let page,
              kind(of: page) == .playlist,
              page.playlistOwned == true,
              auth.signedIn,
              suggested.isEmpty,
              !page.songs.isEmpty,
              !hasMoreSongs else { return }
        let songs = page.songs
        let generation = PageSession.generation()
        let request = pageRequestID
        Task { @MainActor in
            let picks = await PlaylistSuggestions.pick(playlist: songs)
            guard generation == PageSession.generation(), pageRequestID == request,
                  !Task.isCancelled, suggested.isEmpty else { return }
            suggested = picks
        }
    }

    private enum Kind { case album, artist, playlist, other }

    /// One shelf's "Show all" destination: a snapshot of the same cards the
    /// carousel drew, so the promoted latest release is not repeated in the
    /// grid (the carousel drops it; the shelf itself still carries it).
    private struct ShowAllGrid: Hashable {
        let title: String
        let items: [ShelfCard]
    }

    private func kind(of page: DetailPageModel) -> Kind {
        switch page.type?.uppercased() {
        case "ALBUM": return .album
        case "ARTIST": return .artist
        case "PLAYLIST": return .playlist
        default:
            if browseId.hasPrefix("UC") { return .artist }
            if browseId.hasPrefix("MPREb") || browseId.hasPrefix("OLAK") { return .album }
            if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") { return .playlist }
            return .other
        }
    }

    /// Splits "Album • Artist • 2023" into the credit line and the metadata
    /// line Music shows under the title. Port of upstream `headerLines`.
    private func headerLines(_ page: DetailPageModel) -> (credit: String, meta: String) {
        let parts = page.subtitle
            .split(whereSeparator: { $0 == "•" || $0 == "·" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let kinds = Set(["album", "single", "ep", "playlist", "artist", "podcast", "episode", "song", "video"])
        let year = parts.last { $0.count == 4 && $0.allSatisfy(\.isNumber) }
        let kindWord = parts.first { kinds.contains($0.lowercased()) }
        // A playlist you own lists its privacy where others list an author;
        // it is not a name to credit or link.
        let privacy = Set(["private", "unlisted", "public"])
        let credit = parts
            .filter { $0 != year && $0 != kindWord && !privacy.contains($0.lowercased()) }
            .joined(separator: ", ")
        let kindLabel = kindWord.map(Self.localizedKind) ?? {
            switch kind(of: page) {
            case .album: return String(localized: "Album")
            case .playlist: return String(localized: "Playlist")
            case .artist: return String(localized: "Artist")
            case .other: return nil
            }
        }()
        let count = page.songs.count
        let countText = count > 0 ? String(localized: "\(count) songs") : nil
        let meta = [kindLabel, year, countText].compactMap { $0 }.joined(separator: "  ·  ")
        return (credit, meta)
    }

    private func loadHeaderArt(_ url: String?) async -> Data? {
        guard let url else { return nil }
        let sized = SharedArtwork.sized(url, 720) ?? url
        let headers = WebDavBridge.shared.playbackHeaders(fileUrl: sized)
        return await ArtworkRequests.shared.data(url: sized, headers: headers)
    }

    private func load(force: Bool = false) async {
        let request = UUID(); pageRequestID = request
        let generation = PageSession.generation()
        loading = page == nil
        error = nil
        subscriptionOverride = nil
        // Offline-first: a collection saved to this device opens from the
        // store before the network answers, and the network replaces it only
        // when it succeeds (upstream e99edae0). Without this, a saved
        // playlist opened offline was an error page over songs that are on
        // the disk.
        if page == nil, !browseId.hasPrefix("UC"),
           let downloaded = DetailPageModel.downloadedCopy(browseId: browseId, from: DownloadStore.shared) {
            page = downloaded
            // The Save button keeps whatever the last page said until the
            // network answers: guessing here flickers a wrong state in.
            continuation = nil
            suggested = []
            loading = false
        }
        do {
            if browseId.hasPrefix("UC") {
                let result = try await InnertubeDetail.shared.browseArtist(browseId: browseId, force: force)
                guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
                page = result
                if page?.songs.isEmpty == true {
                    let result = try await InnertubeDetail.shared.browse(browseId: browseId, params: params, force: force)
                guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
                page = result
                }
            } else {
                var result = try await InnertubeDetail.shared.browse(browseId: browseId, params: params, force: force)
                guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
                // Already showing more songs than the first page holds (a
                // remembered page): read the rest before swapping, so the
                // list does not shrink to one page and grow back.
                if let shown = page, shown.songs.count > result.songs.count {
                    result = await Self.withRemainingPages(result)
                    guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
                }
                page = result
            }
            saved = page?.librarySaved ?? false
            continuation = page?.continuation
            suggested = page?.suggestedSongs ?? []
        } catch {
            guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
            AuthController.reportIfSessionExpired(error)
            if page == nil { self.error = error.localizedDescription }
        }
        guard generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
        loading = false
        if let page, kind(of: page) == .playlist {
            OwnedPlaylistContexts.mark(browseId, owned: page.playlistOwned == true)
        }
        mirrorPlaybackContext()
        if let page { DetailPageMemory.store(page, for: memoryKey) }
        if error == nil { await DownloadStore.shared.syncIfOwned(browseId: browseId) }
        fillRadioSuggestionsIfNeeded()
    }

    private func loadMore() async {
        // The token is kept until a page actually arrives, because it is what the
        // retry and the "12+ songs" count both read. Clearing it before the await
        // made a slow page — and a failed one for ever — look like the end of the
        // playlist. `loadingMore` is what stops the last row asking twice.
        guard !loadingMore, !mirrorsPlayback,
              let token = continuation, !token.isEmpty else { return }
        loadingMore = true
        defer { loadingMore = false }
        let generation = PageSession.generation()
        let request = pageRequestID
        guard let extra = try? await InnertubeDetail.shared.more(token: token),
              generation == PageSession.generation(), !Task.isCancelled,
              pageRequestID == request, !mirrorsPlayback, var page else { return }
        var known = Set(page.songs.map(\.rowID))
        let additions = extra.songs.filter { known.insert($0.rowID).inserted }
        page.songs.append(contentsOf: additions)
        suggested.append(contentsOf: extra.suggestedSongs)
        continuation = extra.continuation == token || additions.isEmpty ? nil : extra.continuation
        page.continuation = continuation
        self.page = page
        DetailPageMemory.store(page, for: memoryKey)
        // The last page may have brought YouTube's own suggestions with it;
        // only a page still without any gets the radio fill.
        fillRadioSuggestionsIfNeeded()
    }

    private var memoryKey: String { "\(auth.sessionEpoch)|\(browseId)|\(params ?? "")" }

    /// The page with its continuation pages read in (at most 30), rows
    /// de-duplicated as `loadMore` does.
    private static func withRemainingPages(_ first: DetailPageModel) async -> DetailPageModel {
        var page = first
        var known = Set(page.songs.map(\.rowID))
        var seen: Set<String> = []
        while let token = page.continuation, !token.isEmpty, seen.count < 30, seen.insert(token).inserted, !Task.isCancelled {
            guard let extra = try? await InnertubeDetail.shared.more(token: token) else { break }
            let additions = extra.songs.filter { known.insert($0.rowID).inserted }
            page.songs.append(contentsOf: additions)
            page.continuation = extra.continuation == token || additions.isEmpty ? nil : extra.continuation
        }
        return page
    }

    private func requestMoreIfNeeded() {
        guard !mirrorsPlayback, loadMoreTask == nil else { return }
        loadMoreTask = Task { @MainActor in
            await loadMore()
            loadMoreTask = nil
        }
    }

    /// Only read-only pages hand paging over to the playback snapshot.
    private func handoffContinuation(_ page: DetailPageModel) -> String? {
        if page.playlistOwned == true { return continuation }
        loadMoreTask?.cancel()
        loadMoreTask = nil
        loadingMore = false
        return continuation
    }

    // The queue is a snapshot. Replaying it over an editable page restores
    // deleted rows and can replace the original playlist IDs with playback IDs.
    private var mirrorsPlayback: Bool {
        page?.playlistOwned != true && !needsAllSongs && controller.ownsPlaybackContextWindow(browseId)
    }

    private func mirrorPlaybackContext() {
        guard mirrorsPlayback, var page else { return }
        // Filtering or Select All may have read further than playback has:
        // never drop rows the page already shows.
        let entries = controller.playbackContextEntries
        guard entries.count >= page.songs.count else { return }
        page.songs = entries.compactMap { entry in
            guard let videoId = entry.videoId else { return nil }
            return DetailPageModel.SongPayload(
                videoId: videoId,
                title: entry.title,
                artist: entry.artist,
                thumbnailUrl: entry.thumbnailUrl,
                durationText: entry.durationText,
                albumName: entry.albumName,
                isVideo: entry.isVideo,
                artistId: entry.artistId,
                albumId: entry.albumId,
                setVideoId: entry.setVideoId,
                isExplicit: entry.isExplicit
            )
        }
        continuation = controller.playbackContextContinuation
        page.continuation = continuation
        self.page = page
    }

    /// What "Add to Library" saves. The page names it for albums; someone
    /// else's playlist did not always carry it, and the playlist's own id is
    /// what the library call wants. One's own playlists are already in the
    /// library, and Liked Music is not a playlist to save.
    private func libraryId(_ page: DetailPageModel) -> String? {
        if let id = page.libraryPlaylistId { return id }
        guard kind(of: page) == .playlist, page.playlistOwned != true else { return nil }
        let id = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        return id.isEmpty || id == "LM" ? nil : id
    }

    private func toggleSave(_ page: DetailPageModel) async {
        guard let pid = libraryId(page) else { return }
        guard !saving else { return }
        let generation = PageSession.generation()
        saving = true
        defer { saving = false }
        let wasSaved = saved
        let next = !wasSaved
        // Optimistic, like the subscribe button beside it: flip now so the
        // control answers instantly, and roll back if the server refuses.
        // Waiting on the network made the two library toggles disagree in feel.
        saved = next
        let failure = await LibraryActions.ratePlaylist(playlistId: pid, saved: next)
        guard generation == PageSession.generation(), !Task.isCancelled else { return }
        if let failure {
            saved = wasSaved
            toast.show(String(localized: "Couldn’t update library: \(failure)"), kind: .failure)
        }
    }

    /// Reads the latest release's library id + saved state by fetching its page,
    /// the same way upstream's `releaseLibraryState(browseId)` does. The full
    /// page is cached, so this costs nothing extra if the release is opened.
    private func loadLatestReleaseLibrary(_ card: ShelfCard) async {
        guard let browseId = card.browseId, !browseId.isEmpty else { return }
        let generation = PageSession.generation()
        let request = pageRequestID
        guard let result = try? await InnertubeDetail.shared.browse(browseId: browseId, force: false),
              generation == PageSession.generation(), pageRequestID == request, !Task.isCancelled else { return }
        latestReleaseLibraryId = result.libraryPlaylistId
        latestReleaseSaved = result.librarySaved ?? false
    }

    private func toggleLatestReleaseSave() async {
        guard let pid = latestReleaseLibraryId, !savingLatestRelease else { return }
        let generation = PageSession.generation()
        savingLatestRelease = true
        defer { savingLatestRelease = false }
        let wasSaved = latestReleaseSaved
        let next = !wasSaved
        latestReleaseSaved = next
        let failure = await LibraryActions.ratePlaylist(playlistId: pid, saved: next)
        guard generation == PageSession.generation(), !Task.isCancelled else { return }
        if let failure {
            latestReleaseSaved = wasSaved
            toast.show(String(localized: "Couldn’t update library: \(failure)"), kind: .failure)
        }
    }

    private func toggleSubscription(_ subscription: ArtistSubscriptionPayload, artistName: String) async {
        guard !subscribing else { return }
        let generation = PageSession.generation()
        subscribing = true
        defer { subscribing = false }
        let wasSubscribed = subscriptionOverride ?? subscription.subscribed
        let next = !wasSubscribed
        subscriptionOverride = next
        let failure = await LibraryActions.setSubscribed(channelId: subscription.channelId, subscribed: next)
        guard generation == PageSession.generation(), !Task.isCancelled else { return }
        if let failure {
            subscriptionOverride = wasSubscribed
            toast.show(String(localized: "Couldn’t update subscription: \(failure)"), kind: .failure)
        } else {
            toast.show(next ? String(localized: "Subscribed to \(artistName)") : String(localized: "Unsubscribed from \(artistName)"))
        }
    }

    /// An owned playlist's subtitle names its privacy ("Private", "Unlisted",
    /// "Public"); the menu used to claim Private for every playlist.
    private func currentPrivacy(_ page: DetailPageModel) -> String {
        if let privacyOverride { return privacyOverride }
        let words = page.subtitle
            .split(whereSeparator: { $0 == "•" || $0 == "·" })
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        return words.first { ["PRIVATE", "UNLISTED", "PUBLIC"].contains($0) } ?? "PRIVATE"
    }

    private func setPrivacy(_ value: String) async {
        let previous = privacyOverride
        privacyOverride = value
        if let failure = await LibraryActions.setPlaylistPrivacy(playlistId: browseId, privacy: value) {
            privacyOverride = previous
            toast.show(String(localized: "Couldn't change privacy — \(failure)"), kind: .failure)
        }
    }

    private func removeDuplicates() async {
        guard !removingDuplicates else { return }
        let generation = PageSession.generation()
        removingDuplicates = true
        defer { removingDuplicates = false }
        let complete = await loadAllPages()
        guard generation == PageSession.generation(), !Task.isCancelled else { return }
        guard complete, let page else {
            toast.show(String(localized: "Couldn't load all songs"), kind: .failure)
            return
        }
        let pairs = page.songs.compactMap { song -> (setVideoId: String, videoId: String)? in
            guard let setVideoId = song.setVideoId else { return nil }
            return (setVideoId, song.removedVideoId ?? song.videoId)
        }
        let result = await LibraryActions.removeDuplicates(playlistId: browseId, songs: pairs)
        guard generation == PageSession.generation(), !Task.isCancelled else { return }
        if let failure = result.failure {
            toast.show(failure, kind: .failure)
        } else if result.removed == 0 {
            toast.show(String(localized: "No duplicates"))
        } else {
            toast.show(String(localized: "Removed \(result.removed) duplicates"))
        }
    }

    private func reorder(from source: IndexSet, to dest: Int) async {
        guard var page, source.count == 1, let from = source.first,
              page.songs.indices.contains(from), let setVideoId = page.songs[from].setVideoId else { return }
        page.songs.move(fromOffsets: source, toOffset: dest)
        let movedIndex = dest > from ? dest - 1 : dest
        guard movedIndex != from else { return }
        let successor = page.songs.indices.contains(movedIndex + 1) ? page.songs[movedIndex + 1].setVideoId : nil
        guard successor != nil || movedIndex == page.songs.count - 1 else { return }
        self.page = page
        let generation = PageSession.generation()
        if let failure = await LibraryActions.movePlaylistItem(playlistId: browseId, setVideoId: setVideoId, successorSetVideoId: successor),
           generation == PageSession.generation() {
            toast.show(failure, kind: .failure)
            await load(force: true)
        }
    }

    private func loadCanvas(_ page: DetailPageModel) async {
        // canvasAllowed also honours "Canvas over cellular" (off by default).
        guard kind(of: page) == .album, NetworkQuality.shared.canvasAllowed else {
            canvasURL = nil
            canvasFallbackURL = nil
            return
        }
        let credit = headerLines(page).credit.ifBlank { page.songs.first?.artist ?? "" }
        let title = page.title
        let json: String? = await withCheckedContinuation { cont in
            CanvasBridge.shared.lookupAlbum(album: title, artist: credit, callback: DetailCanvasCB { cont.resume(returning: $0) })
        }
        guard let json, let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = (obj["url"] as? String).flatMap(URL.init(string:)) else { return }
        canvasURL = url
        canvasFallbackURL = (obj["fallbackUrl"] as? String).flatMap(URL.init(string:))
    }
}

private extension String {
    func ifBlank(_ fallback: () -> String) -> String {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback() : self
    }
}

private final class DetailCanvasCB: CanvasBridgeCanvasCallback {
    let handler: (String?) -> Void
    init(_ handler: @escaping (String?) -> Void) { self.handler = handler }
    func onResult(json: String?) { handler(json) }
}

/// The loading detail page, shaped like the one coming (upstream
/// `detailSkeleton(isArtist:)`): the sleeve or hero block at its real size
/// (`releaseSleeve`'s and the artist hero's own formulas), the title lines,
/// the action row's controls and the song rows beneath.
private struct DetailSkeleton: View {
    var isArtist: Bool
    var wide: Bool

    private var padding: CGFloat { wide ? DS.Metrics.pagePaddingMac : DS.Metrics.pagePadding }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ScrollView {
                if isArtist {
                    artist(width: width, height: geo.size.height)
                } else {
                    release(width: width)
                }
            }
            #if os(iOS)
            .ignoresSafeArea(edges: isArtist ? .top : [])
            #endif
            .scrollDisabled(true)
        }
        .background(DS.Palette.base.ignoresSafeArea())
        .accessibilityElement()
        .accessibilityLabel("Loading")
    }

    /// `artistHeader`'s box: the hero at its real height with the name on its
    /// foot, the Play / Shuffle / Subscribe row, then "Top songs".
    private func artist(width: CGFloat, height: CGFloat) -> some View {
        let artHeight = min(width / 0.95, height * 0.55)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                SkeletonBlock(height: artHeight, cornerRadius: 0)
                SkeletonBlock(height: 40, cornerRadius: 6)
                    .frame(width: min(width * 0.5, 300))
                    .padding(.horizontal, padding)
                    .padding(.bottom, 16)
            }
            .frame(height: artHeight)
            actionRow
                .padding(.horizontal, padding)
                .padding(.vertical, 12)
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(height: 22, cornerRadius: 6).frame(width: 120)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                VStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { _ in SkeletonSongRow() }
                }
            }
            .padding(.horizontal, padding - 8)
        }
    }

    /// `releaseHeader`'s layout: sleeve beside the text on a wide window,
    /// above it on a phone, then the action row and rows.
    private func release(width: CGFloat) -> some View {
        let sleeve = wide ? 232 : min(250, max(160, width * 0.62))
        return VStack(alignment: .leading, spacing: wide ? 24 : 14) {
            if wide {
                HStack(alignment: .bottom, spacing: 24) {
                    SkeletonBlock(height: sleeve).frame(width: sleeve)
                    textLines(width: width)
                }
            } else {
                SkeletonBlock(height: sleeve).frame(width: sleeve)
                    .frame(maxWidth: .infinity)
                textLines(width: width)
            }
            actionRow
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { _ in SkeletonSongRow() }
            }
            .padding(.horizontal, -8)
        }
        .padding(.horizontal, padding)
        .padding(.top, wide ? 32 : 10)
    }

    private func textLines(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if wide { SkeletonBlock(height: 12, cornerRadius: 4).frame(width: 60) }
            SkeletonBlock(height: wide ? 48 : 24, cornerRadius: 6).frame(width: min(width * 0.55, wide ? 420 : 260))
            SkeletonBlock(height: 12, cornerRadius: 4).frame(width: min(width * 0.45, 240))
        }
    }

    private var actionRow: some View {
        HStack(spacing: 20) {
            Circle().fill(DS.Palette.highlight).frame(width: 56, height: 56)
            Circle().fill(DS.Palette.highlight).frame(width: 28, height: 28)
            Circle().fill(DS.Palette.highlight).frame(width: 28, height: 28)
            Circle().fill(DS.Palette.highlight).frame(width: 28, height: 28)
        }
    }
}

// MARK: - Action row controls

/// The phone release header's sleeve: it shrinks, fades and lags behind as
/// the page scrolls up, as a streaming client's does. Read from the scroll
/// position by `visualEffect`, so scrolling never re-renders the page.
private struct CollapsingCover: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.visualEffect { view, proxy in
                let scrolled = max(0, 10 - proxy.frame(in: .scrollView).minY)
                let progress = min(scrolled / 240, 1)
                // Shrinking from the top lifts the foot by this much; the lag
                // never exceeds it, so the cover can't slide onto the title.
                let shrink = 0.3 * progress
                let lag = min(scrolled * 0.25, proxy.size.height * shrink)
                return view
                    .scaleEffect(1 - shrink, anchor: .top)
                    .opacity(1 - progress)
                    .offset(y: lag)
            }
        } else {
            content
        }
    }
}

/// One of the action row's glyph buttons: a bare subdued glyph that turns
/// white on hover and green when on, in a hit area of at least 44pt (phone)
/// or 32pt (Mac). No filled disc, so nothing is ever white on green.
private struct CircleIconButton: View {
    let icon: Image
    let label: String
    var size: CGFloat = 44
    var active: Bool = false
    var activeColor: Color? = nil
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: min(26, size * 0.6), height: min(26, size * 0.6))
                .foregroundStyle(
                    active ? (activeColor ?? DS.Palette.accent)
                        : hovering ? DS.Palette.textPrimary : DS.Palette.textSubdued
                )
                .frame(width: size, height: size)
                .contentShape(.rect)
        }
        .buttonStyle(DSPressScale())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }
}

/// The artist page's Subscribe, drawn as the outlined Follow capsule.
private struct SubscribeCapsule: View {
    var subscribed: Bool
    var disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(subscribed ? "Subscribed" : "Subscribe")
                .scaledFont(size: 14, weight: .bold, relativeTo: .callout)
                .foregroundStyle(DS.Palette.textPrimary)
                .padding(.horizontal, 16)
                .frame(minHeight: 32)
                .background(Capsule().strokeBorder(
                    hovering ? DS.Palette.textPrimary : DS.Palette.textMuted, lineWidth: 1
                ))
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Capsule())
        }
        .buttonStyle(DSPressScale())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .accessibilityLabel(subscribed ? "Unsubscribe" : "Subscribe")
        .accessibilityAddTraits(subscribed ? .isSelected : [])
        .help(subscribed ? "Unsubscribe" : "Subscribe")
    }
}

/// The action row's download arrow. Its own view, so the download store is
/// read only here (and only as far as needed) rather than by the whole header.
private struct CollectionDownloadButton: View {
    let browseId: String
    let title: String

    var body: some View {
        let downloaded = isDownloaded
        CircleMenuButton(
            label: downloaded ? String(localized: "Downloaded") : String(localized: "Download"),
            systemImage: downloaded ? "arrow.down.circle.fill" : "arrow.down.circle",
            active: downloaded
        ) {
            CollectionDownloadActions(browseId: browseId, title: title)
        }
    }

    /// Every song of the collection saved. A collection never downloaded has
    /// no owner, so the saved-songs scan is skipped for it.
    private var isDownloaded: Bool {
        let store = DownloadStore.shared
        guard let owner = store.collections.first(where: { $0.browseId == browseId }),
              !owner.requests.isEmpty else { return false }
        return store.savedEntries(for: browseId).count == owner.requests.count
    }
}

/// A glyph that opens a menu: the row's "…", and the download arrow.
private struct CircleMenuButton<Content: View>: View {
    let label: String
    var systemImage: String = "ellipsis"
    var active: Bool = false
    var size: CGFloat = 44
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: systemImage == "ellipsis" ? 20 : 24, weight: systemImage == "ellipsis" ? .bold : .regular))
                .foregroundStyle(active ? DS.Palette.accent : DS.Palette.textSubdued)
                .frame(width: size, height: size)
                .contentShape(.rect)
        }
        #if os(macOS)
        // AppKit's borderless menu draws only a label's text and image, so
        // the glyph's frame was lost. The button style with a plain button
        // draws the label as built.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #else
        .buttonStyle(.plain)
        .menuStyle(.borderlessButton)
        #endif
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label)
    }
}

/// The last state of recently opened pages, for this session (see
/// DetailView's `.task`). Small: a few pages of song metadata.
@MainActor
enum DetailPageMemory {
    private static var pages: [String: DetailPageModel] = [:]
    private static var order: [String] = []

    static func page(_ key: String) -> DetailPageModel? { pages[key] }

    static func store(_ page: DetailPageModel, for key: String) {
        pages[key] = page
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 24 { pages[order.removeFirst()] = nil }
    }
}
