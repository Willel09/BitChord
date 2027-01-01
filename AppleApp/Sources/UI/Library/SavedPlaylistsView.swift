import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import BitChordShared
import UniformTypeIdentifiers

/// A saved-collections grid straight from one signed-in library shelf
/// (Subscriptions, Podcasts). Cards navigate to their detail pages like
/// every other shelf grid.
struct SavedShelfView: View {
    var shelfName = "Subscriptions"
    var title = String(localized: "Subscriptions")
    var emptySubtitle: LocalizedStringKey = "Channels you subscribe to show up here."
    @Environment(AuthController.self) private var auth
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var shelves: [FeedShelf] = []
    @State private var dataGeneration: Int64?
    @State private var loading = true
    @State private var error: String?

    /// The page inset: 24pt on the Mac and on regular-width iPad, 16pt on a
    /// phone, so the adaptive grid still fits two columns on a compact width.
    private var inset: CGFloat {
        #if os(macOS)
        24
        #else
        sizeClass == .regular ? 24 : 16
        #endif
    }

    private var items: [ShelfCard] {
        libraryShelf(titled: shelfName, in: shelves)?.items ?? []
    }

    var body: some View {
        Group {
            if !auth.signedIn {
                LibraryEmptyState(
                    icon: Image(.bchLibrary),
                    title: "Sign in for your library",
                    subtitle: emptySubtitle,
                    buttonTitle: "Sign In"
                ) { auth.loginPresented = true }
            } else if loading {
                ScrollView { SkeletonGrid() }
            } else if let error, items.isEmpty {
                LibraryEmptyState(
                    icon: Image(.bchLibrary),
                    title: "\(title) couldn't load",
                    subtitle: error,
                    buttonTitle: "Retry"
                ) { Task { await load() } }
            } else if items.isEmpty {
                LibraryEmptyState(
                    icon: Image(.bchLibrary),
                    title: "Nothing here yet",
                    subtitle: emptySubtitle,
                    buttonTitle: nil, action: nil
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        #if os(macOS)
                        Text(title)
                            .font(DS.Typeface.hero)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .padding(.horizontal, inset)
                        #endif
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 215), spacing: 18)], spacing: 24) {
                            ForEach(items) { card in
                                MadeForYouGridCard(card: card)
                            }
                        }
                        .padding(.horizontal, inset)
                    }
                    .padding(.vertical, 20)
                }
                .pageRefreshable { await load(force: true) }
            }
        }
        .dsPageBackground()
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            TopBarLeadingItems()
            ToolbarItem(placement: .topBarTrailing) {
                TopBarAccountButton()
            }
        }
        #endif
        .task(id: auth.sessionEpoch) { await load() }
    }

    private func load(force: Bool = false) async {
        guard auth.signedIn else {
            loading = false
            shelves = []
            return
        }
        let generation = PageSession.generation()
        if dataGeneration != generation { shelves = []; dataGeneration = generation }
        loading = shelves.isEmpty
        error = nil
        do {
            let result = try await InnertubeFeed.shared.library(force: force)
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            shelves = result
        } catch {
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            AuthController.reportIfSessionExpired(error)
            self.error = error.localizedDescription
        }
        loading = false
    }
}

/// The Playlists row: the signed-in Playlists shelf with Liked Music leading
/// and a New Playlist action in the toolbar, like the library landing's
/// playlist row but full-page.
struct SavedPlaylistsView: View {
    var title = String(localized: "Playlists")
    var hostsWindowControls: Bool = false
    @Environment(AuthController.self) private var auth
    @Environment(AppModel.self) private var appModel
    @Environment(ToastCenter.self) private var toast
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var shelves: [FeedShelf] = []
    @State private var dataGeneration: Int64?
    @State private var loading = true
    @State private var error: String?
    @State private var showSpotifyImport = false
    // The file import, moved here from the old LocalPlaylistsView: the same
    // CSV/TSV/M3U flow, next to the Spotify link import it complements.
    @State private var showImportPicker = false
    @State private var importDraft: PlaylistImportDraft?
    @State private var matchingImport = false
    @State private var importProgress = 0
    @State private var importTotal = 0
    @State private var importTask: Task<Void, Never>?
    @State private var activeImportID: UUID?
    @State private var showImportMessage = false
    @State private var importMessage = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var local = LocalLibrary.shared
    @State private var m3uPlaylists: [LocalM3uPlaylist] = []
    @State private var m3uScan: Task<[LocalM3uPlaylist], Never>?

    /// The page inset: 24pt on the Mac and on regular-width iPad, 16pt on a
    /// phone, so the adaptive grid still fits two columns on a compact width.
    private var inset: CGFloat {
        #if os(macOS)
        24
        #else
        sizeClass == .regular ? 24 : 16
        #endif
    }

    private var items: [ShelfCard] {
        libraryShelf(titled: "playlists", in: shelves)?.items ?? []
    }

    /// Playlists kept on this device: Spotify imports saved locally, file
    /// imports, and the scanned folder's .m3u files. They show signed out too:
    /// they are this device's, not the account's.
    private var devicePlaylists: [ImportedPlaylist] {
        ImportedPlaylistStore.shared.playlists
    }

    var body: some View {
        Group {
            if loading && auth.signedIn {
                ScrollView { SkeletonGrid() }
            } else if let error, items.isEmpty, devicePlaylists.isEmpty {
                LibraryEmptyState(
                    icon: Image(.bchLibrary),
                    title: "Playlists couldn't load",
                    subtitle: error,
                    buttonTitle: "Retry"
                ) { Task { await load() } }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        #if os(macOS)
                        Text(title)
                            .font(DS.Typeface.hero)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .padding(.horizontal, inset)
                        #endif
                        if auth.signedIn {
                            let hasLiked = items.contains { $0.browseId == "LM" || $0.browseId == "VLLM" }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165, maximum: 215), spacing: 18)], spacing: 24) {
                                if !hasLiked {
                                    LikedMusicTile()
                                }
                                ForEach(items) { card in
                                    MadeForYouGridCard(card: card)
                                }
                            }
                            .padding(.horizontal, inset)
                        } else {
                            signedOutPrompt
                                .padding(.horizontal, inset)
                        }
                        if !devicePlaylists.isEmpty || !m3uPlaylists.isEmpty {
                            deviceSection
                                .padding(.horizontal, inset)
                        } else if items.isEmpty {
                            localPlaylistOnboarding
                                .padding(.horizontal, inset)
                        }
                    }
                    .padding(.vertical, 20)
                }
                .pageRefreshable {
                    await load(force: true)
                    await rescanM3u()
                }
            }
        }
        .dsPageBackground()
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            TopBarLeadingItems()
            ToolbarItemGroup(placement: .topBarTrailing) {
                // Actions first, the account last: the profile is the
                // trailing item on every page, so it stays put here too.
                if auth.signedIn {
                    newPlaylistButton
                    spotifyImportButton
                }
                importFileButton
                TopBarAccountButton()
            }
        }
        #else
        .toolbar {
            if !appModel.nowPlayingPresented {
                if auth.signedIn {
                    ToolbarItem(placement: .primaryAction) { newPlaylistButton }
                    ToolbarItem(placement: .primaryAction) { spotifyImportButton }
                }
                ToolbarItem(placement: .primaryAction) { importFileButton }
                if hostsWindowControls {
                    MacWindowControls()
                }
            }
        }
        #endif
        .sheet(isPresented: $showSpotifyImport) {
            SpotifyLibraryView()
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            prepareImport(result)
        }
        .sheet(item: $importDraft) { draft in
            PlaylistImportReviewView(draft: draft) { importError in
                importMessage = importError ?? String(localized: "Playlist saved to BitChord. Reimporting this file will update the same playlist.")
                showImportMessage = true
            }
        }
        .overlay {
            if matchingImport {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView(value: Double(importProgress), total: Double(max(importTotal, 1)))
                        Text("Matching \(importProgress) of \(importTotal) tracks")
                            .accessibilityLabel("Matching \(importProgress) of \(importTotal) tracks")
                        Button("Cancel Matching", role: .cancel) { cancelImportMatching() }
                    }
                    .padding(20)
                    .frame(minWidth: 240)
                    .background(DS.Palette.elevated, in: RoundedRectangle(cornerRadius: DS.Metrics.panelRadius))
                }
            }
        }
        .alert("Playlist Import", isPresented: $showImportMessage) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage)
        }
        .task(id: auth.sessionEpoch) { await load() }
        .onAppear {
            local.restoreViewPreferences()
            // The Mac's File menu switches to this page and asks for an import; the
            // request can already be pending when the page appears.
            openPendingImport()
        }
        .task { await rescanM3u() }
        .onDisappear { m3uScan?.cancel() }
        .onChange(of: appModel.spotifyImportPresented) { _, _ in openPendingImport() }
        .onChange(of: appModel.playlistFileImportPresented) { _, _ in openPendingImport() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsChanged)) { _ in
            Task { await load(force: true) }
        }
    }

    /// Opens whichever import the shell asked for (File ▸ Import), consuming the
    /// request so it fires once.
    private func openPendingImport() {
        if appModel.spotifyImportPresented {
            appModel.spotifyImportPresented = false
            showSpotifyImport = true
        }
        if appModel.playlistFileImportPresented {
            appModel.playlistFileImportPresented = false
            showImportPicker = true
        }
    }

    /// What the signed-out page shows instead of the account grid: the same
    /// sign-in offer the library landing uses, over the device playlists that
    /// are here regardless.
    private var signedOutPrompt: some View {
        VStack(spacing: 10) {
            Text("Sign in for your playlists")
                .scaledFont(size: 24, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
            Text("Playlists you save on YouTube Music show up here. Imports stay on this device either way.")
                .scaledFont(size: 14)
                .foregroundStyle(DS.Palette.textSubdued)
                .multilineTextAlignment(.center)
            Button("Sign In") { auth.loginPresented = true }
                .buttonStyle(LibraryPillButtonStyle(prominent: true))
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var localPlaylistOnboarding: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.largeTitle)
                .foregroundStyle(DS.Palette.textSubdued)
                .accessibilityHidden(true)
            Text("No playlists on this device yet")
                .scaledFont(size: 24, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
                .multilineTextAlignment(.center)
            Text("Import a CSV or TSV playlist, or add a music folder to discover local M3U playlists.")
                .scaledFont(size: 14)
                .foregroundStyle(DS.Palette.textSubdued)
                .multilineTextAlignment(.center)
            let actions = Group {
                Button("Import Playlist File", systemImage: "doc.badge.plus") { showImportPicker = true }
                    .buttonStyle(LibraryPillButtonStyle(prominent: true))
                PushLink { LocalMusicView() } label: {
                    Label("Browse Local Music", systemImage: "folder")
                        .scaledFont(size: 14, weight: .bold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(DS.Palette.highlight))
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressScale())
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) { actions }
                } else {
                    HStack { actions }
                }
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .accessibilityElement(children: .contain)
    }

    /// A 64pt library row: square art tile, title, subdued subtitle.
    private func deviceRow(title: String, subtitle: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                    .fill(DS.Palette.highlight)
                Image(systemName: "music.note.list")
                    .scaledFont(size: 22)
                    .foregroundStyle(DS.Palette.textSubdued)
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .scaledFont(size: 16)
                    .foregroundStyle(DS.Palette.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .scaledFont(size: 13)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 4)
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .dsHover(rest: .clear)
    }

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On This Device")
                .scaledFont(size: 22, weight: .bold)
                .foregroundStyle(DS.Palette.textPrimary)
            VStack(spacing: 0) {
                ForEach(devicePlaylists) { playlist in
                    PushLink {
                        ImportedPlaylistDetailView(playlist: playlist)
                    } label: {
                        deviceRow(
                            title: playlist.title,
                            subtitle: "Playlist • \(playlist.matchedCount) of \(playlist.tracks.count) tracks · \(playlist.sourceName)"
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Playlist", systemImage: "trash", role: .destructive) {
                            // Same confirmation as a YouTube playlist delete; this one only
                            // removes the copy kept on this device.
                            toast.requestConfirmation(ConfirmationRequest(
                                title: String(localized: "Delete this playlist?"),
                                message: String(localized: "“\(playlist.title)” will be removed from this device. This cannot be undone."),
                                confirm: String(localized: "Delete Playlist")
                            ) {
                                ImportedPlaylistStore.shared.remove(playlist)
                                NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
                            })
                        }
                    }
                }
                ForEach(m3uPlaylists) { playlist in
                    PushLink {
                        LocalM3uDetailView(playlist: playlist)
                    } label: {
                        deviceRow(
                            title: playlist.name,
                            subtitle: playlist.tracks.count == 1 ? "Playlist • 1 song" : "Playlist • \(playlist.tracks.count) songs"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var newPlaylistButton: some View {
        Button("New Playlist", systemImage: "music.note.list") {
            appModel.playlistPicker = PlaylistPickerRequest(videoId: "", title: "")
        }
        .help("Create a new playlist")
    }

    private var spotifyImportButton: some View {
        Button("Import from Spotify", systemImage: "square.and.arrow.down") {
            showSpotifyImport = true
        }
        .help("Browse Spotify or import a playlist by link")
    }

    private var importFileButton: some View {
        Button("Import Playlist File", systemImage: "doc.badge.plus") {
            showImportPicker = true
        }
        .help("Import a CSV, TSV or M3U playlist file")
    }

    private func load(force: Bool = false) async {
        guard auth.signedIn else {
            loading = false
            shelves = []
            return
        }
        let generation = PageSession.generation()
        if dataGeneration != generation { shelves = []; dataGeneration = generation }
        loading = shelves.isEmpty
        error = nil
        do {
            let result = try await InnertubeFeed.shared.library(force: force)
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            shelves = result
        } catch {
            guard generation == PageSession.generation(), !Task.isCancelled else { return }
            AuthController.reportIfSessionExpired(error)
            self.error = error.localizedDescription
        }
        loading = false
    }

    /// Reads the picked CSV/TSV/M3U, matches its rows to YouTube Music and
    /// hands the draft to the review sheet — the old LocalPlaylistsView's
    /// flow, which nothing else reached.
    private func prepareImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let importError):
            importMessage = importError.localizedDescription
            showImportMessage = true
        case .success(let urls):
            guard let url = urls.first else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let parsed = try PlaylistFileImport.parse(data: Data(contentsOf: url), filename: url.lastPathComponent)
                importProgress = 0
                importTotal = parsed.rows.count
                importTask?.cancel()
                let requestID = UUID()
                activeImportID = requestID
                importTask = Task {
                    matchingImport = true
                    defer {
                        if activeImportID == requestID {
                            matchingImport = false
                            activeImportID = nil
                            importTask = nil
                        }
                    }
                    let matched = await PlaylistFileImport.match(parsed) { completed, total in
                        Task { @MainActor in
                            guard activeImportID == requestID else { return }
                            importProgress = completed
                            importTotal = total
                        }
                    }
                    guard PlaylistFileImport.mayPresentResult(
                        requestID: requestID,
                        activeRequestID: activeImportID,
                        isCancelled: Task.isCancelled
                    ) else { return }
                    importDraft = matched
                }
            } catch {
                importMessage = error.localizedDescription
                showImportMessage = true
            }
        }
    }

    private func cancelImportMatching() {
        importTask?.cancel()
        importTask = nil
        activeImportID = nil
        matchingImport = false
    }

    private func rescanM3u() async {
        guard !Task.isCancelled else { return }
        m3uScan?.cancel()
        let stored = PlatformSettings.shared.getString(key: "local_library_path", default: "")
        let scan = Task.detached(priority: .utility) { [tracks = local.tracks] in
            Self.m3uPlaylists(bookmark: stored, tracks: tracks)
        }
        m3uScan = scan
        let playlists = await scan.value
        guard !scan.isCancelled else { return }
        m3uScan = nil
        guard !Task.isCancelled else { return }
        m3uPlaylists = playlists
    }

    /// Reads `.m3u`/`.m3u8` files from the scanned folder and resolves their
    /// entries against the scanned tracks by absolute path, then by filename.
    nonisolated private static func m3uPlaylists(bookmark: String, tracks: [LocalTrack]) -> [LocalM3uPlaylist] {
        guard !tracks.isEmpty, !Task.isCancelled, let folder = libraryFolder(bookmark) else { return [] }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var m3uURLs: [URL] = []
        for case let url as URL in enumerator {
            guard !Task.isCancelled else { return [] }
            if ["m3u", "m3u8"].contains(url.pathExtension.lowercased()) {
                m3uURLs.append(url)
            }
        }
        guard !m3uURLs.isEmpty else { return [] }
        let byPath = Dictionary(tracks.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let byName = Dictionary(
            tracks.map { (URL(fileURLWithPath: $0.path).lastPathComponent.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return m3uURLs.compactMap { url in
            guard !Task.isCancelled, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let base = url.deletingLastPathComponent()
            var resolved: [LocalTrack] = []
            for line in text.components(separatedBy: .newlines) {
                guard !Task.isCancelled else { return nil }
                let entry = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty, !entry.hasPrefix("#") else { continue }
                let candidate: URL = entry.hasPrefix("/")
                    ? URL(fileURLWithPath: entry)
                    : base.appendingPathComponent(entry)
                let standardized = candidate.standardized.path
                if let track = byPath[standardized] ?? byPath[candidate.path] {
                    resolved.append(track)
                } else if let track = byName[candidate.lastPathComponent.lowercased()] {
                    resolved.append(track)
                }
            }
            guard !resolved.isEmpty else { return nil }
            return LocalM3uPlaylist(
                id: url.path,
                name: url.deletingPathExtension().lastPathComponent,
                tracks: resolved
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The scanned folder, resolved from the persisted bookmark — the same
    /// bookmark `LocalLibrary` restores, read here because the store does not
    /// expose the folder itself.
    nonisolated private static func libraryFolder(_ stored: String) -> URL? {
        guard !stored.isEmpty, let data = Data(base64Encoded: stored) else { return nil }
        var stale = false
        #if os(macOS)
        if let scoped = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) {
            return scoped
        }
        #endif
        guard let url = try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &stale
        ) else { return nil }
        return url
    }
}

/// The signed-in library shelf coined under this title by the shared bridge
/// (`LibraryBridge` fetches Playlists/Albums/Artists/Subscriptions in
/// parallel). Titles are matched case-insensitively like the Playlists shelf.
func libraryShelf(titled name: String, in shelves: [FeedShelf]) -> FeedShelf? {
    let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return shelves.first {
        $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
    }
}
