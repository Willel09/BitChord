import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import BitChordShared
import UniformTypeIdentifiers

/// Dedicated Downloads destination with Songs, Albums, Artists, and Local
/// Music tabs. Downloads is the primary experience; Local Music (scanned
/// folders) is kept accessible as a segment when folders are configured.
///
/// The screen leads with a hero header (artwork tile, title, and the
/// play/shuffle/sort/search/more controls), a segmented pill bar with live
/// counts, and a polished empty-state card when nothing is downloaded yet.
struct DownloadsView: View {
    @Environment(PlaybackController.self) private var controller
    @Environment(AppModel.self) private var appModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(macOS)
    /// Settings is a scene on the Mac, not an in-app cover.
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var store = DownloadStore.shared
    @State private var local = LocalLibrary.shared
    @State private var selectedTab: Tab = .playlists
    @State private var searchQuery: String = ""
    @State private var searchActive = false
    @State private var sort: SortOption = .titleAsc
    /// Hold-to-select multi-delete (upstream's selection mode): a tap on a row
    /// while selecting toggles it instead of playing.
    @State private var selecting = false
    @State private var selectedPaths: Set<String> = []
    @State private var confirmDelete = false
    @State private var confirmDeleteAll = false
    @State private var webDavStore = WebDavStore.shared
    @State private var uploadingSelection = false
    @State private var showUploadSummary = false
    @State private var uploadSummary = ""
    @State private var showDownloadManager = false
    @State private var pickingFolder = false

    enum Tab: String, CaseIterable, Identifiable {
        case playlists = "Playlists"
        case songs = "Songs"
        case albums = "Albums"
        case artists = "Artists"
        case local = "Local"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .playlists: String(localized: "Playlists")
            case .songs: String(localized: "Songs")
            case .albums: String(localized: "Albums")
            case .artists: String(localized: "Artists")
            case .local: String(localized: "Local")
            }
        }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case titleAsc = "Title (A–Z)"
        case titleDesc = "Title (Z–A)"
        case artist = "Artist"
        case album = "Album"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .titleAsc: String(localized: "Title (A–Z)")
            case .titleDesc: String(localized: "Title (Z–A)")
            case .artist: String(localized: "Artist")
            case .album: String(localized: "Album")
            }
        }
    }

    private var compact: Bool { sizeClass == .compact }

    private var localTracks: [LocalTrack] { Self.tracks(store.items) }
    /// The Songs tab: what was not saved as part of a playlist.
    private var singleTracks: [LocalTrack] { Self.tracks(store.singleItems) }

    private static func tracks(_ items: [DownloadedTrack]) -> [LocalTrack] {
        items.map { t in
            LocalTrack(
                path: t.path,
                title: t.title,
                artist: t.artist,
                album: t.album,
                durationSeconds: 0,
                artwork: t.artwork,
                trackNumber: 0,
                dateAdded: nil,
                dateModified: nil,
                artworkURL: t.artworkURL
            )
        }
    }

    private var filteredAndSortedTracks: [LocalTrack] { filtered(localTracks) }
    private var filteredSingles: [LocalTrack] { filtered(singleTracks) }

    private func filtered(_ tracks: [LocalTrack]) -> [LocalTrack] {
        var result = tracks
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let q = searchQuery.lowercased()
            result = result.filter {
                $0.title.lowercased().contains(q) ||
                $0.artist.lowercased().contains(q) ||
                $0.album.lowercased().contains(q)
            }
        }
        switch sort {
        case .titleAsc:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .titleDesc:
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedDescending }
        case .artist:
            result.sort { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .album:
            result.sort { $0.album.localizedCaseInsensitiveCompare($1.album) == .orderedAscending }
        }
        return result
    }

    private var albumGroups: [(name: String, artist: String, tracks: [LocalTrack])] {
        let grouped = Dictionary(grouping: filteredAndSortedTracks) { $0.album.isEmpty ? String(localized: "Unknown Album") : $0.album }
        return grouped.map { name, tracks in
            (name: name, artist: tracks.first?.artist ?? String(localized: "Unknown artist"), tracks: tracks)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var artistGroups: [(name: String, tracks: [LocalTrack])] {
        let grouped = Dictionary(grouping: filteredAndSortedTracks) { $0.artist.isEmpty ? String(localized: "Unknown Artist") : $0.artist }
        return grouped.map { name, tracks in
            (name: name, tracks: tracks)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Live pill counts, independent of the search filter.
    private var albumCount: Int {
        Dictionary(grouping: localTracks) { $0.album.isEmpty ? String(localized: "Unknown Album") : $0.album }.count
    }

    private var artistCount: Int {
        Dictionary(grouping: localTracks) { $0.artist.isEmpty ? String(localized: "Unknown Artist") : $0.artist }.count
    }

    /// The queue section surfaces unfinished work: queued, running, failed.
    private var activeJobs: [DownloadStore.Job] {
        store.jobs.filter { $0.status == .queued || $0.status == .running || $0.status == .failed }
    }

    var body: some View {
        VStack(spacing: 0) {
            heroHeader
            segmentPillBar
            if searchActive, selectedTab != .local {
                inlineSearchField
            }
            tabContent
        }
        .navigationTitle("Downloads")
        #if os(iOS)
        // The hero header carries the page title; the bar stays out of its way.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            TopBarLeadingItems()
            ToolbarItem(placement: .topBarTrailing) {
                TopBarAccountButton()
            }
        }
        #endif
        .onAppear {
            store.refresh()
            local.restoreViewPreferences()
        }
        // Online, saved playlists follow their source (added, removed, moved).
        .task { await store.syncCollections() }
        .sheet(isPresented: $showDownloadManager) { DownloadManagerView() }
        #if os(iOS)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Manage downloads", systemImage: "arrow.down.circle") { showDownloadManager = true } } }
        #endif
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                local.scanPicked(url)
            }
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All Downloads", role: .destructive) {
                store.clearDownloads()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will download again when played.")
        }
    }

    // MARK: - Hero header

    private var heroHeader: some View {
        Group {
            if compact {
                compactHeroHeader
            } else {
                regularHeroHeader
            }
        }
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    /// Regular width (Mac, iPad): tile on the left, title column on the right
    /// with the action bar pushed down to the tile's bottom edge.
    private var regularHeroHeader: some View {
        HStack(alignment: .bottom, spacing: 24) {
            heroArtworkTile(side: 200)
            VStack(alignment: .leading, spacing: 6) {
                heroTitleColumn
                    .padding(.top, 18)
                Spacer(minLength: 12)
                heroActionBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 200)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Compact width (iPhone): stacked header, tile beside the title, action
    /// bar on its own row below.
    private var compactHeroHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                heroArtworkTile(side: 140)
                heroTitleColumn
            }
            heroActionBar
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heroTitleColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Downloads")
                .font(DS.Typeface.hero)
                .foregroundStyle(DS.Palette.textPrimary)
            Text("Offline Library")
                .font(.title3.weight(.medium))
                .foregroundStyle(DS.Palette.accent)
            Text("\(store.items.count) songs")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func heroArtworkTile(side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.25, green: 0.14, blue: 0.16),
                            Color(red: 0.12, green: 0.09, blue: 0.10)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                Circle()
                    .stroke(Color.white.opacity(0.16), lineWidth: 1)
                Image(systemName: "arrow.down")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.white)
            }
            .frame(width: 56, height: 56)
        }
        .frame(width: side, height: side)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var heroActionBar: some View {
        let tracks = selectedTab == .songs ? filteredSingles : filteredAndSortedTracks
        let empty = tracks.isEmpty
        let row = HStack(spacing: 8) {
            PlaybackModeCircles()
                .disabled(empty)
                .opacity(empty ? 0.4 : 1)

            Button {
                controller.togglePlaybackContext(tracks.map(QueueEntry.from), title: String(localized: "Downloads"), contextID: "downloads:songs")
            } label: {
                Label(controller.isPlaybackContextPlaying("downloads:songs") ? "Pause" : "Play",
                      systemImage: controller.isPlaybackContextPlaying("downloads:songs") ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Palette.onAccent)
                    .frame(width: 116, height: 44)
                    .background(DS.Palette.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(empty)
            .opacity(empty ? 0.4 : 1)
            .accessibilityLabel("Play downloads")

            Spacer(minLength: 8)

            sortMenuButton
            searchToggleButton
            moreMenuButton
        }
        // Reflow: scroll sideways rather than squeeze when the row doesn't fit.
        return ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
    }

    private var sortMenuButton: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(SortOption.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Sort downloads")
    }

    private var searchToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                searchActive.toggle()
                if !searchActive { searchQuery = "" }
            }
        } label: {
            Image(systemName: searchActive ? "xmark" : "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(searchActive ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(searchActive ? "Close search" : "Search downloads")
    }

    private var moreMenuButton: some View {
        Menu {
            Button("Manage Downloads…") { showDownloadManager = true }
            Button("Downloads Settings") { openDownloadsSettings() }
            Button("Scan Local Folder…") { pickFolder() }
            if !store.items.isEmpty {
                Button("Delete All Downloads", role: .destructive) { confirmDeleteAll = true }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More downloads actions")
    }

    /// Opens the Downloads & Storage settings group. The request key is the
    /// same one `SettingsDeepLink.handle` writes for `bitchord://settings`
    /// URLs, so SettingsView lands on the Downloads section on both platforms.
    private func openDownloadsSettings() {
        PlatformSettings.shared.putString(key: SettingsDeepLink.requestKey, value: SettingsView.SettingsSection.downloads.rawValue)
        #if os(macOS)
        openSettings()
        #else
        appModel.settingsPresented = true
        #endif
    }

    // MARK: - Segmented pill bar

    /// The tabs shown in the picker: Local only appears when a folder is scanned.
    private var visibleTabs: [Tab] {
        local.scanned ? Tab.allCases : Tab.allCases.filter { $0 != .local }
    }

    private func count(for tab: Tab) -> Int {
        switch tab {
        case .playlists: return store.collections.count
        case .songs: return store.singleItems.count
        case .albums: return albumCount
        case .artists: return artistCount
        case .local: return local.tracks.count
        }
    }

    private var segmentPillBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(visibleTabs) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { selectedTab = tab }
                    } label: {
                        Text("\(tab.title) \(count(for: tab))")
                            .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(selectedTab == tab ? Color.primary : Color.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                            .background(
                                selectedTab == tab ? Color.primary.opacity(0.14) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.bottom, 12)
        .onChange(of: local.scanned) { _, scanned in
            if !scanned, selectedTab == .local { selectedTab = .playlists }
        }
    }

    private var inlineSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Filter downloads", text: $searchQuery)
                .textFieldStyle(.plain)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: Capsule())
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.bottom, 10)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Tab content

    @ViewBuilder
    private var tabContent: some View {
        if selectedTab != .local, store.items.isEmpty, store.collections.isEmpty {
            ScrollView {
                VStack(spacing: 20) {
                    downloadQueueSection
                    emptyDownloadsCard
                }
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        } else {
            switch selectedTab {
            case .playlists:
                playlistsContent
            case .songs:
                songsContent
            case .albums:
                albumsContent
            case .artists:
                artistsContent
            case .local:
                localContent
            }
        }
    }

    /// Active and failed downloads, with progress and a link to the manager.
    @ViewBuilder
    private var downloadQueueSection: some View {
        if !activeJobs.isEmpty {
            VStack(spacing: 12) {
                ForEach(activeJobs) { job in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(job.title).lineLimit(1)
                            Text(store.activity(for: job)?.label ?? job.status.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let activity = store.activity(for: job) {
                            DownloadProgressIndicator(activity: activity)
                        }
                    }
                }
                Button("Manage downloads") { showDownloadManager = true }
                    .buttonStyle(.bordered)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, compact ? 16 : 24)
        }
    }

    /// The empty state for the Songs, Albums, and Artists tabs when nothing
    /// is downloaded yet.
    private var emptyDownloadsCard: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.08))
                Image(systemName: "arrow.down")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 52, height: 52)

            Text("No Downloaded Songs")
                .font(.title3.weight(.bold))

            Text("Download individual tracks from any … menu or save an entire album using Download all.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                Button { openDownloadsSettings() } label: {
                    Text("Downloads Settings")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(highContrastForeground)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.primary, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button { pickFolder() } label: {
                    Label("Scan Folder", systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 56)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, compact ? 16 : 24)
    }

    /// The text color that contrasts with a `Color.primary` fill.
    private var highContrastForeground: Color {
        #if os(macOS)
        return Color(NSColor.windowBackgroundColor)
        #else
        return Color(UIColor.systemBackground)
        #endif
    }

    private var noResultsNote: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
            Text("No downloads match your search.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var localContent: some View {
        Group {
            if local.scanned {
                LocalMusicView(title: String(localized: "Local Music"), onPickFolder: { pickFolder() })
            } else {
                LibraryEmptyState(
                    icon: Image(.bchLibrary),
                    title: "No local music",
                    subtitle: "Scan a folder to see your own files here.",
                    buttonTitle: "Scan a Folder"
                ) { pickFolder() }
            }
        }
    }

    private func pickFolder() {
        #if os(macOS)
        local.chooseFolder()
        #else
        pickingFolder = true
        #endif
    }

    // MARK: - Songs tab

    private var selectEntryRow: some View {
        HStack {
            Spacer(minLength: 8)
            Button {
                selecting = true
            } label: {
                Label("Select", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select downloads")
        }
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.vertical, 6)
    }

    private var songsContent: some View {
        VStack(spacing: 0) {
            if selecting {
                // Upstream's selection bar (LocalFolder.kt:687), with the
                // WebDAV batch action added alongside delete.
                HStack(spacing: 6) {
                    Button("Done") {
                        selecting = false
                        selectedPaths = []
                    }
                    .buttonStyle(.bordered)
                    Text("\(selectedPaths.count) selected")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Button("Select All") {
                        selectedPaths = Set(filteredSingles.map(\.path))
                    }
                    .buttonStyle(.bordered)
                    Button(action: uploadSelectedDownloads) {
                        if uploadingSelection {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "icloud.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(selectedPaths.isEmpty || uploadingSelection || !webDavStore.isConfigured)
                    .help("Upload selected to WebDAV")
                    .accessibilityLabel("Upload selected to WebDAV")
                    Button("Delete", role: .destructive) {
                        confirmDelete = true
                    }
                    .buttonStyle(LibraryPillButtonStyle(horizontalPadding: 16))
                    .disabled(selectedPaths.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            } else if !filteredSingles.isEmpty {
                selectEntryRow
            }
            downloadQueueSection
            if singleTracks.isEmpty {
                Text("No single songs. Downloaded playlists are under Playlists.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
            } else if filteredSingles.isEmpty {
                noResultsNote
            } else {
                List {
                    ForEach(Array(filteredSingles.enumerated()), id: \.element.id) { index, track in
                        SongRow(
                            entry: QueueEntry.from(track),
                            play: {
                                if selecting {
                                    toggleSelection(track.path)
                                } else {
                                    controller.play(filteredSingles.map(QueueEntry.from), at: index, context: "Downloads", contextID: "downloads:songs")
                                }
                            },
                            playNext: { controller.playNext(QueueEntry.from(track)) },
                            addToQueue: { controller.addToQueue(QueueEntry.from(track)) }
                        )
                        .opacity(selectedPaths.contains(track.path) ? 0.55 : 1)
                        .listRowInsets(EdgeInsets(top: 2, leading: 24, bottom: 2, trailing: 24))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .dsPageBackground()
            }
        }
        .confirmationDialog("Delete the selected downloads?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(selectedPaths.count) downloads", role: .destructive) {
                let doomed = selectedPaths
                selectedPaths = []
                selecting = false
                for path in doomed { DownloadStore.shared.delete(path) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They will download again when played.")
        }
        .alert("WebDAV upload", isPresented: $showUploadSummary) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uploadSummary)
        }
    }

    private func toggleSelection(_ path: String) {
        if selectedPaths.contains(path) {
            selectedPaths.remove(path)
        } else {
            selectedPaths.insert(path)
        }
        Haptics.play(.select)
    }

    @MainActor
    private func uploadSelectedDownloads() {
        let selected = filteredAndSortedTracks.filter { selectedPaths.contains($0.path) }
        guard !selected.isEmpty, webDavStore.isConfigured, !uploadingSelection else { return }
        uploadingSelection = true
        Task { @MainActor in
            var uploaded = 0
            var failed = 0
            var firstFailure: String?
            for track in selected {
                do {
                    _ = try await webDavStore.upload(
                        path: track.path,
                        title: track.title,
                        artist: track.artist,
                        refreshAfterUpload: false
                    )
                    uploaded += 1
                } catch {
                    failed += 1
                    if firstFailure == nil { firstFailure = error.localizedDescription }
                }
            }
            if uploaded > 0 { await webDavStore.load(force: true) }
            uploadingSelection = false
            var summary = String(localized: "Uploaded \(uploaded) of \(selected.count) selected downloads.")
            if failed > 0 {
                summary += String(localized: " Failed: \(failed).")
                if let firstFailure { summary += " \(firstFailure)" }
            }
            uploadSummary = summary
            showUploadSummary = true
        }
    }

    // MARK: - Playlists tab

    private var visiblePlaylists: [DownloadStore.Owner] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.collections }
        return store.collections.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var playlistsContent: some View {
        VStack(spacing: 0) {
            downloadQueueSection
            if store.collections.isEmpty {
                Text("No downloaded playlists. Use Download All on a playlist or album.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(32)
            } else if visiblePlaylists.isEmpty {
                noResultsNote
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(visiblePlaylists) { owner in
                            PushLink {
                                DownloadedPlaylistPage(ownerId: owner.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: store.coverFallback(owner), data: store.coverData(owner), side: 160)
                                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                    Text(owner.title)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text(store.progress(owner))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 160, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete Download", systemImage: "trash", role: .destructive) {
                                    store.removeOwner(owner.id)
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    // MARK: - Albums and Artists tabs

    private var albumsContent: some View {
        Group {
            if albumGroups.isEmpty {
                noResultsNote
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 18)], spacing: 22) {
                        ForEach(albumGroups, id: \.name) { group in
                            PushLink {
                                LocalGroupPage(
                                    title: group.name,
                                    subtitle: "\(group.artist.shownArtist) • " + String(localized: "\(group.tracks.count) songs"),
                                    artwork: group.tracks.first?.artwork,
                                    tracks: group.tracks,
                                    contextID: "local-album:\(group.artist):\(group.name)",
                                    showsTrackNumbers: true
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: group.tracks.first?.artworkURL, data: group.tracks.first?.artwork, side: 160)
                                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                                    Text(group.name)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text("\(group.artist.shownArtist) • " + String(localized: "\(group.tracks.count) songs"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var artistsContent: some View {
        Group {
            if artistGroups.isEmpty {
                noResultsNote
            } else {
                List {
                    ForEach(artistGroups, id: \.name) { group in
                        ArtistGroupRow(group: group)
                            .listRowInsets(EdgeInsets(top: 4, leading: 24, bottom: 4, trailing: 24))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .dsPageBackground()
            }
        }
    }
}

/// A saved playlist, in its own order; works with no network.
struct DownloadedPlaylistPage: View {
    let ownerId: String
    @Environment(PlaybackController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var store = DownloadStore.shared
    @State private var confirmDelete = false

    var body: some View {
        if let owner = store.collections.first(where: { $0.id == ownerId }) {
            content(owner)
        } else {
            Text("This download was removed.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ owner: DownloadStore.Owner) -> some View {
        let songs = store.songs(in: owner)
        let playable = songs.filter(\.saved).map(\.entry)
        // Position of each saved row in the play queue, so a repeated song
        // starts from the row that was tapped.
        var positions: [Int: Int] = [:]
        for song in songs where song.saved { positions[song.id] = positions.count }
        let contextID = "downloads:playlist:\(owner.id)"
        let playing = controller.isPlaybackContextPlaying(contextID)
        return List {
            VStack(spacing: 12) {
                ArtworkView(url: store.coverFallback(owner), data: store.coverData(owner), side: 200)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                Text(owner.title)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                Text(store.progress(owner))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    PlaybackModeCircles()
                    Button {
                        controller.togglePlaybackContext(playable, title: owner.title, contextID: contextID)
                    } label: {
                        Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DS.Palette.onAccent)
                            .frame(width: 116, height: 44)
                            .background(DS.Palette.accent, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button("Delete Download", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 44, height: 44)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More downloads actions")
                }
                .disabled(playable.isEmpty)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowSeparator(.hidden)

            ForEach(songs) { song in
                SongRow(
                    entry: song.entry,
                    play: {
                        guard let position = positions[song.id] else { return }
                        controller.play(playable, at: position, context: owner.title, contextID: contextID)
                    },
                    playNext: { controller.playNext(song.entry) },
                    addToQueue: { controller.addToQueue(song.entry) }
                )
                .opacity(song.saved ? 1 : 0.45)
                .disabled(!song.saved)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .dsPageBackground()
        .navigationTitle(owner.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if let browseId = owner.browseId { await store.syncIfOwned(browseId: browseId) } }
        .confirmationDialog("Delete the download?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Download", role: .destructive) {
                store.removeOwner(owner.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
