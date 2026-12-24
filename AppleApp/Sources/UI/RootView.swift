import SwiftUI
import BitChordShared
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Root navigation shell — one `TabView` with `.sidebarAdaptable` (UI spec §2):
/// bottom tab bar on iOS, Apple Music's leading sidebar on macOS, from a
/// single declaration. Five canonical tabs, upstream icons, search role pinned
/// trailing. `@SceneStorage` keeps the last tab across launches.
struct RootView: View {
    @SceneStorage("bitchord.selectedTab") private var selection: Int = AppModel.Tab.home.rawValue
    @Environment(PlaybackController.self) private var controller
    @Environment(AppModel.self) private var appModel
    @Environment(AuthController.self) private var auth
    @Environment(ToastCenter.self) private var toast
    @State private var updateChecker = UpdateChecker.shared
    @State private var whatsNew = WhatsNewCenter.shared
    #if os(macOS)
    /// Which side panel is open beside the library, if any (M4).
    @State private var macInspector: MacInspectorKind?
    /// What the sidebar has selected.
    /// The window's history: the sidebar row and the pages pushed on it.
    @State private var navigator = MacNavigator()
    /// The top bar's search field, live on every page (MacWindowSearch).
    @State private var windowSearch = MacWindowSearch()
    @State private var macColumns: NavigationSplitViewVisibility = .all
    @State private var columnsBeforePlayer: NavigationSplitViewVisibility = .all
    private var macSide: MacSide {
        get { navigator.side }
        nonmutating set { navigator.side = newValue }
    }
    /// Home's scroll position, owned here rather than by HomeView: the detail
    /// column rebuilds on every sidebar row switch, and the reader's place in
    /// the feed should not be one of the things that resets.
    @State private var homeScroll = ScrollPosition()
    /// The listener's own playlists, listed in the sidebar as Music lists them.
    @State private var macPlaylists: [UserPlaylistDTO] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif
    @State private var homeFeed = FeedLoader(.home)
    #if os(iOS)
    @Namespace private var nowPlayingZoom
    /// Regular width is the iPad layout — on any device. A Max phone turned
    /// sideways is a regular-width window too, and it has the room.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The listener's own playlists, listed in the iPad's sidebar as Music
    /// lists them.
    @State private var sidebarPlaylists: [UserPlaylistDTO] = []
    /// The sidebar playlist row being passed through to Library > Playlists.
    @State private var passingPlaylist: String?
    /// Each iPad tab's page history; a playlist chosen in the sidebar is pushed
    /// on Library > Playlists, so the tab bar shows Library rather than a tab
    /// of its own.
    @State private var pageHistories = PageHistories()
    @State private var sidebarGuard = SidebarSelectionGuard()
    /// The adaptable sidebar only honours a section's default visibility with
    /// customisation on, and it keeps the Playlists section out of the tab bar.
    @State private var tabCustomization = TabViewCustomization()
    /// The playlists' artwork for their sidebar rows, by playlist id. A sidebar
    /// row takes an image, not a view, so it is fetched ahead.
    @State private var sidebarArtwork: [String: UIImage] = [:]
    #endif
    @AppStorage(OnboardingView.doneKey) private var onboardingDone = false
    @State private var onboardingPresented = false
    @State private var loginAfterOnboarding = false

    private func onboardingDismissed() {
        guard loginAfterOnboarding else { return }
        loginAfterOnboarding = false
        auth.loginPresented = true
    }
    /// The one selected row in the window, shared by every list.
    @State private var rowSelection = RowSelection()

    @AppStorage("bitchord.signer") private var updateSigner = "ESign Reborn"
    @Environment(\.openURL) private var openUpdateURL
    @State private var updateDetails: AppReleaseUpdate?

    var body: some View {
        shell
        #if os(iOS)
        .songInfoSheetHost(active: !appModel.nowPlayingPresented)
        #else
        .songInfoSheetHost()
        #endif
        .environment(\.rowSelection, rowSelection)
        .task {
            // First run only. Someone upgrading — signed in, or with a queue
            // to come back to — has already onboarded themselves.
            guard !onboardingDone else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if auth.signedIn || !controller.queue.isEmpty {
                onboardingDone = true
            } else {
                onboardingPresented = true
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $onboardingPresented, onDismiss: onboardingDismissed) {
            OnboardingView { loginAfterOnboarding = true }
        }
        #else
        .sheet(isPresented: $onboardingPresented, onDismiss: onboardingDismissed) {
            OnboardingView { loginAfterOnboarding = true }
        }
        #endif
        .onChange(of: appModel.requestedTab) { _, requested in
            guard let requested else { return }
            selection = resolvedTab(requested).rawValue
            #if os(macOS)
            macSide = MacSide(tab: requested)
            #endif
            appModel.requestedTab = nil
        }
        .sheet(isPresented: Binding(
            get: { auth.loginPresented },
            set: { auth.loginPresented = $0 }
        )) {
            NavigationStack {
                YtMusicLoginView(
                    onCaptured: { session, done in
                        auth.accept(session) { accepted in
                            if accepted { auth.loginPresented = false }
                            done(accepted)
                        }
                    },
                    onDismiss: { auth.loginPresented = false }
                )
            }
            #if os(macOS)
            .frame(minWidth: 720, minHeight: 640)
            #endif
        }
        // Held back while the player is open: the player raises its own copy
        // (NowPlayingView), and two presenters on one item would fight.
        .sheet(item: Binding(
            get: { appModel.nowPlayingPresented ? nil : appModel.playlistPicker },
            set: { if !appModel.nowPlayingPresented { appModel.playlistPicker = $0 } }
        )) { req in
            PlaylistPickerView(request: req)
        }
        #if os(iOS)
        .sheet(isPresented: Binding(
            get: { appModel.downloadManagerPresented },
            set: { appModel.downloadManagerPresented = $0 }
        )) {
            DownloadManagerView()
        }
        #endif
        .sheet(isPresented: Binding(
            get: { appModel.replayPresented },
            set: { appModel.replayPresented = $0 }
        )) {
            ReplayView()
        }
        // Listen Together, presented over whatever the listener was doing. A party
        // invite is a request to look at a party, and the screen that answers it has
        // to be the one that arrives.
        .sheet(isPresented: Binding(
            get: { appModel.listenTogetherPresented },
            set: { appModel.listenTogetherPresented = $0 }
        )) {
            NavigationStack { ListenTogetherView() }
        }
        .sheet(isPresented: Binding(
            get: { appModel.partyMembersPresented },
            set: { appModel.partyMembersPresented = $0 }
        )) {
            PartyMembersSheet()
                .environment(PartyStore.shared)
        }
        // The first-run model offer. Its own sheet at the root, because it is the
        // one question the app asks before it has been used at all and it must not
        // be attached to a screen the listener might never open.
        .sheet(isPresented: Binding(
            get: { appModel.automixModelsPresented },
            set: { appModel.automixModelsPresented = $0 }
        )) {
            AutomixModelsSheet(onDecline: { appModel.declineAutomixModels() })
        }
        .sheet(item: Binding(
            get: { appModel.pendingDetail },
            set: { appModel.pendingDetail = $0 }
        )) { dest in
            NavigationStack {
                if case .detail(let id, let title) = dest {
                    DetailView(browseId: id, initialTitle: title)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { appModel.pendingDetail = nil }
                            }
                        }
                }
            }
            #if os(macOS)
            .frame(minWidth: 720, minHeight: 640)
            #endif
        }
        .alert("Only 5 playlists can be pinned", isPresented: Binding(
            get: { appModel.pinLimitAlert },
            set: { appModel.pinLimitAlert = $0 }
        )) {
            Button("OK", role: .cancel) {}
        }
        .alert("Rename Playlist", isPresented: Binding(
            get: { appModel.playlistRename != nil },
            set: { if !$0 { appModel.playlistRename = nil } }
        )) {
            RenamePlaylistAlert()
        }
        #if os(iOS)
        .alert("A BitChord update is available", isPresented: Binding(
            get: { updateChecker.available != nil },
            set: { if !$0 { updateChecker.dismiss() } }
        ), presenting: updateChecker.available) { release in
            if SelfRefreshManager.shared.canSelfUpdate(release), let offer = release.selfUpdate {
                // Self-signed install: it updates itself, no signer app needed.
                Button("Update") { SelfRefreshManager.shared.updateNow(offer, confirmed: true) }
            } else if let url = IOSUpdateLink.url(ipa: release.download?.url, signer: updateSigner) {
                Button("Update with " + updateSigner) {
                    // Without that signer app nothing opens, and a sheet set
                    // from this late callback is dropped while the alert is
                    // still closing. The release page always opens: the IPA
                    // and the Mac's BitChord iPhone Setup are there.
                    openUpdateURL(url) { accepted in
                        if !accepted { openUpdateURL(release.releaseUrl) }
                    }
                }
            } else {
                Button("Open Release Page") { openUpdateURL(release.releaseUrl) }
            }
            Button("View Update") { updateDetails = release }
            Button("Later", role: .cancel) {}
        } message: { release in
            if SelfRefreshManager.shared.canSelfUpdate(release) {
                Text("BitChord \(release.identity.label) is available. BitChord downloads it from GitHub and installs it over this copy, keeping your data. It closes once; open it again afterwards.")
            } else {
                Text("BitChord \(release.identity.label) is available. This copy can’t install it by itself: update with BitChord iPhone Setup on your Mac, or sign the IPA from the release page with the same team and bundle ID to keep your data.")
            }
        }
        .sheet(item: $updateDetails) { release in UpdateSheet(release: release) }
        #endif
        .sheet(isPresented: Binding(
            get: { !whatsNew.entries.isEmpty },
            set: { if !$0 { whatsNew.entries = [] } }
        )) {
            WhatsNewSheet(entries: whatsNew.entries)
        }
        .onChange(of: tabBinding.wrappedValue) { old, new in
            #if os(iOS)
            // A regular-width iPad's field is a button that opens into a pill
            // and moves the tab bar aside; arriving at the page must not do
            // that by itself. Re-tapping the tab, ⌘F and the intents still do.
            if new == .tab(.search), sizeClass != .regular { appModel.focusSearch = true }
            #else
            if new == .search { appModel.focusSearch = true }
            #endif
            _ = old
        }
        #if os(macOS)
        .frame(minWidth: 860, minHeight: 600)
        // A menu item that asks for the queue or the lyrics opens the inspector
        // — unless the full player is up, in which case it owns both panes and
        // answers the request itself.
        .onChange(of: appModel.queueRevealRequested) { _, requested in
            guard requested, !appModel.nowPlayingPresented else { return }
            macInspector = .queue
            appModel.queueRevealRequested = false
        }
        .onChange(of: appModel.lyricsRevealRequested) { _, requested in
            guard requested, !appModel.nowPlayingPresented else { return }
            macInspector = .lyrics
            appModel.lyricsRevealRequested = false
        }
        // A page opened from the player (an artist from the credit line, the
        // album from the title) is pushed on the window's browse stack with
        // the player as the step back: back, or ⌘[, reopens the player rather
        // than landing on whatever page the player had covered. The player
        // closes in the same update as the push, so nothing in between shows.
        .onChange(of: appModel.pendingArtistPage) { _, destination in
            guard case .detail(let browseId, let title) = destination else { return }
            appModel.pendingArtistPage = nil
            let route = PushRoute(id: UUID()) {
                AnyView(DetailView(browseId: browseId, initialTitle: title))
            }
            if appModel.nowPlayingPresented {
                navigator.pushFromPlayer(route)
                appModel.nowPlayingPresented = false
            } else {
                navigator.path.append(route)
            }
        }
        .onAppear {
            navigator.onReturnToPlayer = { [appModel] in appModel.nowPlayingPresented = true }
        }
        #endif
        .preferredColorScheme(appModel.preferredScheme)
        .environment(\.locale, appModel.appLanguage.isEmpty ? .autoupdatingCurrent : Locale(identifier: appModel.appLanguage))
        .overlay {
            // One host, at the top of the tree, so a notice raised from a sheet or
            // a context menu is never clipped by the view that raised it. Same
            // reason upstream puts `QueueActionNoticeHost` above everything else.
            #if os(iOS)
            ToastHost(active: !appModel.nowPlayingPresented)
            #else
            ToastHost()
            #endif
        }
        // Playback failures are reported here rather than as a banner inside each
        // feed. `lastError` is a *playback* error — "Audio engine failed to start"
        // has nothing to do with a feed that happened to be on screen — and it
        // used to be rendered as a hard-coded red bar at the top of Home,
        // Explore and Search results, which is both the wrong place and the wrong
        // severity for a transient failure.
        .onChange(of: controller.current?.videoId) { _, id in
            // A shelf video can end while the full player is dismissed.
            if VideoPlayback.shared.hasShelfRequest { VideoPlayback.shared.setTrack(id) }
        }
        .onChange(of: controller.lastError) { _, message in
            guard let message, !message.isEmpty else { return }
            toast.show(message, kind: .failure)
        }
    }

    @ViewBuilder
    private var shell: some View {
        #if os(macOS)
        macShell
        #else
        contentStack
        .task(id: "\(auth.sessionEpoch)-\(sizeClass == .regular)") { await loadSidebarPlaylists() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsChanged)) { _ in
            Task { await loadSidebarPlaylists() }
        }
        .environment(\.nowPlayingZoomNamespace, nowPlayingZoom)
        .modifier(NowPlayingTakeover(
            isPresented: Binding(
                get: { appModel.nowPlayingPresented },
                set: { appModel.nowPlayingPresented = $0 }
            ),
            zoomNamespace: nowPlayingZoom
        ))
        #endif
    }

    #if os(iOS)
    private var contentStack: some View {
        // Keep every tab and its navigation/scroll state mounted while Settings
        // covers it. Replacing tabShell recreates the feeds when returning.
        ZStack {
            tabShell
                .opacity(appModel.settingsPresented ? 0 : 1)
                .allowsHitTesting(!appModel.settingsPresented)
                .accessibilityHidden(appModel.settingsPresented)
            if appModel.settingsPresented {
                NavigationStack {
                    SettingsView(embedded: true)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { appModel.settingsPresented = false } label: {
                                    Label("Back", systemImage: "chevron.left")
                                }
                            }
                        }
                }
            }
        }
    }

    private func loadSidebarPlaylists() async {
        guard auth.signedIn, sizeClass == .regular else {
            sidebarPlaylists = []
            return
        }
        var seen = Set<String>()
        let owned = await LibraryActions.userPlaylists().filter { seen.insert($0.playlistId).inserted }
        // Liked Music heads the list, as it heads the Playlists page: YouTube's
        // own playlist of what was liked, which the account's list leaves out.
        sidebarPlaylists = (seen.contains(SidebarArtwork.likedMusicId) ? [] : [
            UserPlaylistDTO(playlistId: SidebarArtwork.likedMusicId, title: "Liked Music", subtitle: "", thumbnailUrl: nil)
        ]) + owned
        sidebarArtwork[SidebarArtwork.likedMusicId] = SidebarArtwork.likedMusic
        for playlist in sidebarPlaylists where sidebarArtwork[playlist.playlistId] == nil {
            guard let url = playlist.thumbnailUrl,
                  let art = await SidebarArtwork.load(url) else { continue }
            sidebarArtwork[playlist.playlistId] = art
        }
    }

    /// The tabs that are pages of the Library rather than tabs of their own.
    private static func isLibrarySection(_ tab: AppModel.Tab) -> Bool {
        tab != .radio && tab.rawValue >= AppModel.Tab.libraryYouTube.rawValue
    }

    private func librarySection(_ section: AppModel.Tab) -> some View {
        Group {
            switch section {
            case .libraryPlaylists: LibraryView(lockedSection: .playlists)
            case .librarySongs: LibraryView(lockedSection: .songs)
            case .libraryAlbums: LibraryView(lockedSection: .albums)
            case .libraryArtists: LibraryView(lockedSection: .artists)
            case .librarySubscriptions: LibraryView(lockedSection: .subscriptions)
            case .libraryMadeForYou: LibraryView(lockedSection: .madeForYou)
            case .libraryDownloads: LibraryView(lockedSection: .downloads)
            case .libraryOnDevice: LibraryView(lockedSection: .ondevice)
            case .libraryWebDav: LibraryView(lockedSection: .webdav)
            default: LibraryView(lockedSection: .youtube)
            }
        }
        .historyStack(pageHistories.navigator(RootPage.tab(section)))
        .modifier(iPadPlaybackChrome())
    }

    /// The sidebar's Library rows: the sections of the phone's one Library page.
    private static let librarySections: [(tab: AppModel.Tab, title: LocalizedStringKey, symbol: String)] = [
        (.libraryYouTube, "Recently Played", "clock"),
        (.libraryArtists, "Artists", "music.mic"),
        (.libraryAlbums, "Albums", "square.stack"),
        (.librarySongs, "Songs", "music.note"),
        (.librarySubscriptions, "Subscriptions", "bell"),
        (.libraryMadeForYou, "Made for You", "person.crop.square"),
        (.libraryDownloads, "Downloads", "arrow.down.circle"),
        (.libraryOnDevice, "On Device", "music.note.house"),
        (.libraryPlaylists, "Playlists", "music.note.list"),
    ]
    #endif

    #if os(macOS)
    /// The Mac window: a real sidebar, a detail column, and the full player over
    /// both.
    ///
    /// The sidebar is a `NavigationSplitView` rather than the adaptable
    /// `TabView` the iPad uses. That is not a style preference: a `TabView`'s
    /// sidebar is generated from its `Tab`s and cannot hold the listener's own
    /// playlists, which is exactly what Music puts there.
    private var macShell: some View {
        // Keep the split view mounted while the player covers the window:
        // removing it loses navigation paths, scroll offsets and local loaders.
        // The player is drawn in the split view's detail column with the
        // sidebar collapsed, not over the split view: over it, the window
        // toolbar kept the sidebar's column section and every player control
        // landed beside the traffic lights.
        macSplit
            .onChange(of: appModel.nowPlayingPresented) { _, presented in
                if presented {
                    columnsBeforePlayer = macColumns
                    macColumns = .detailOnly
                } else {
                    macColumns = columnsBeforePlayer
                }
            }
        .task(id: auth.sessionEpoch) { await loadMacPlaylists() }
        .onReceive(NotificationCenter.default.publisher(for: .libraryPlaylistsChanged)) { _ in
            Task { await loadMacPlaylists() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistDeleted)) { note in
            // A deleted playlist's detail page cannot dismiss itself here — the
            // split view's detail column is not a stack — so the shell moves the
            // sidebar to Playlists, where the deletion is visible.
            guard let deleted = note.userInfo?["browseId"] as? String else { return }
            if case .playlist(let shown, _) = macSide, shown == deleted {
                navigator.replaceSide(.playlists)
                selection = MacSide.playlists.tab.rawValue
            }
        }
        .onAppear {
            // Reopen the row the window was left on.
            navigator.replaceSide(MacSide(tab: resolvedTab(AppModel.Tab(rawValue: selection) ?? .home)))
        }
    }

    /// The desktop streaming layout: rounded panels on a black canvas — the
    /// library on the left, the page in the middle, lyrics or the queue on the
    /// right — over a full-width now-playing bar along the bottom.
    private var macSplit: some View {
        // The bar sits under the whole split view, so it spans the library
        // as well as the page and is the same on every pushed page.
        macSplitColumns
            .modifier(MacPillInset(isPlayerPresented: appModel.nowPlayingPresented, current: macSide))
            // Over the bar as well as the columns: the bar's Lyrics and Queue
            // buttons open and close the right panel through this binding.
            .environment(\.macInspectorSelection, $macInspector)
            .environment(\.macMainWindow, true)
            .environment(\.macWindowSearch, windowSearch)
            // The main window answers the app's requests for the search
            // field (⌘F, Up Next, intents); a browse window's Search never
            // takes them. The request is consumed by the field itself once it
            // is on screen, so the full player steps aside first.
            .onChange(of: appModel.focusSearch, initial: true) { _, focus in
                guard focus else { return }
                appModel.focusSearch = false
                requestSearchField()
            }
            .onChange(of: appModel.searchFocusTrigger) { _, _ in requestSearchField() }
            .onChange(of: macSide) { old, new in
                // Off Search the field goes back to its prompt, as the page's
                // own field did; pushed pages on Search keep it.
                if old == .search, new != .search, !windowSearch.isFocused { windowSearch.query = "" }
            }
            .onChange(of: windowSearch.query) { _, text in
                // Typing on any page shows its results; on a page pushed from
                // Search it returns to them.
                guard !text.isEmpty, windowSearch.isFocused else { return }
                if macSide != .search || !navigator.path.isEmpty { appModel.requestedTab = .search }
            }
            .background(DS.Palette.canvas.ignoresSafeArea())
            .containerBackground(DS.Palette.canvas, for: .window)
    }

    private var macSplitColumns: some View {
        NavigationSplitView(columnVisibility: $macColumns) {
            macSidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            ZStack {
            // The columns' widths are set from the space the detail column
            // really has. Left to the HStack, a page whose AppKit-hosted stack
            // reports a wide minimum (Home's shelves, Search, the library
            // grids) took the whole width and pushed the lyrics and queue
            // panel out of the window: its button went green and nothing
            // showed. Only the playlist page shrank enough to leave it room.
            GeometryReader { columns in
            let panel: CGFloat = 340
            let outer = DS.Metrics.panelGap + (macColumns == .detailOnly ? DS.Metrics.panelGap : 0)
            let pageWidth = max(0, columns.size.width - outer - (macInspector == nil ? 0 : panel + DS.Metrics.panelGap))
            HStack(spacing: DS.Metrics.panelGap) {
                // One stack for every row, bound to the window's history, so
                // back and forward cover a page opened on any of them.
                // While the player is up the stack is shown its root alone: a
                // pushed page is hosted above the rest of the detail column,
                // so it stayed on screen over the player, with the sidebar and
                // titlebar already hidden and no way back. The window's history
                // is untouched; the pages return when the player closes.
                NavigationStack(path: Binding(
                    get: { appModel.nowPlayingPresented ? [] : navigator.path },
                    set: { if !appModel.nowPlayingPresented { navigator.path = $0 } }
                )) {
                    macDetail
                        .navigationDestination(for: PushRoute.self) { route in
                            route.make()
                                // The titlebar's own back button is the way back.
                                .navigationBarBackButtonHidden(true)
                        }
                }
                .environment(\.inBrowseStack, true)
                // A wide page (playlist table, action row) must not push the
                // right panel out of the window: the page yields, the panel keeps 340 pt.
                .frame(width: pageWidth)
                .clipped()
                .dsPanel()
                .focusSection()
                // Lyrics and the queue sit beside the library as a plain
                // column. The system inspector vends toolbar items of its own,
                // and the window's toolbar fix-up answering them looped until
                // AppKit killed the app.
                if let kind = macInspector {
                    MacInspectorPane(kind: kind)
                        .frame(width: panel)
                        .layoutPriority(1)
                        .dsPanel()
                        .focusSection()
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.trailing, DS.Metrics.panelGap)
            .padding(.leading, macColumns == .detailOnly ? DS.Metrics.panelGap : 0)
            .padding(.top, DS.Metrics.panelGap)
            .frame(width: columns.size.width, height: columns.size.height, alignment: .topLeading)
            }
            .background(DS.Palette.canvas.ignoresSafeArea())
            .animation(Motion.once(reduceMotion, curve: .easeInOut(duration: 0.2)), value: macInspector)
            .environment(\.macInspectorSelection, $macInspector)
            // Kept mounted under the player: removing it loses navigation
            // paths, scroll offsets and local loaders. Hidden, it must not
            // animate either (side panel lyrics, bar, canvas).
            .transformEnvironment(\.playbackMotionAllowed) { if appModel.nowPlayingPresented { $0 = false } }
            .transformEnvironment(\.visualMotionAllowed) { if appModel.nowPlayingPresented { $0 = false } }
            .transformEnvironment(\.backdropMotionAllowed) { if appModel.nowPlayingPresented { $0 = false } }
            .opacity(appModel.nowPlayingPresented ? 0 : 1)
            .allowsHitTesting(!appModel.nowPlayingPresented)
            .accessibilityHidden(appModel.nowPlayingPresented)
            if appModel.nowPlayingPresented {
                NowPlayingView()
            }
            }
        }
        .navigationSplitViewStyle(.balanced)
        // The titlebar is the streaming app's dark top bar: the canvas colour
        // straight through, so the panels read as cards below it. The full
        // player keeps its own see-through titlebar.
        .toolbarBackground(appModel.nowPlayingPresented ? Color.clear : DS.Palette.canvas, for: .windowToolbar)
        .toolbarBackgroundVisibility(appModel.nowPlayingPresented ? .hidden : .visible, for: .windowToolbar)
        .overlay(alignment: .topLeading) {
            MacWindowToolbar(isPlayerPresented: appModel.nowPlayingPresented)
                .frame(width: 0, height: 0)
        }
        .toolbar {
            if !appModel.nowPlayingPresented {
                ToolbarItem(placement: .navigation) {
                    MacHistoryButtons(navigator: navigator)
                }
                // The global top bar, with the window's own search field.
                if #available(macOS 26.0, *) {
                    ToolbarItem(id: MacToolbarItemID.topBar, placement: .principal) { macTopBar }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(id: MacToolbarItemID.topBar, placement: .principal) { macTopBar }
                }
                if macSide == .search && navigator.path.isEmpty {
                    if #available(macOS 26.0, *) {
                        ToolbarItem(id: MacToolbarItemID.searchSource, placement: .principal) { macSearchSource }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(id: MacToolbarItemID.searchSource, placement: .principal) { macSearchSource }
                    }
                }
                // Pages with their own trailing primaryAction items append
                // MacWindowControls after them so Profile and Downloads stay
                // at the right-most end of the titlebar.
                if !macSide.hostsOwnToolbarControls || !navigator.path.isEmpty {
                    MacWindowControls()
                }
            }
        }
    }

    /// The top bar: Home, Radio, the window's search field and Explore.
    /// Focusing the field goes to Search.
    private var macTopBar: some View {
        MacTopBar(
            current: MacTopBarDestination(macSide),
            isSearchFocused: windowSearch.isFocused,
            onActivate: { windowSearch.wantsFocus = true }
        ) {
            MacWindowSearchField(search: windowSearch) {
                if macSide != .search { appModel.requestedTab = .search }
            }
        }
    }

    private var macSearchSource: some View {
        @Bindable var windowSearch = windowSearch
        return MacSearchSourceMenu(source: $windowSearch.source)
    }

    /// Search, with the cursor in the field: from a page pushed on Search,
    /// back to the results; from the full player, out of it first.
    private func requestSearchField() {
        if appModel.nowPlayingPresented { appModel.nowPlayingPresented = false }
        if macSide != .search || !navigator.path.isEmpty { appModel.requestedTab = .search }
        windowSearch.wantsFocus = true
    }

    /// One "Your Library" panel, as the streaming apps have it now that Home
    /// and Search live in the top bar: a header with New Playlist and the
    /// collapse button, the sections as filter chips, then one list of the
    /// remaining sections and the listener's playlists.
    private var macSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            macLibraryHeader
            macLibraryChips
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    macLibraryRow(.recent, "Recently Played", "clock")
                    macLibraryRow(.madeForYou, "Made for You", "person.crop.square")
                    macLibraryRow(.subscriptions, "Subscriptions", "bell")
                    if WebDavStore.shared.isConfigured {
                        macLibraryRow(.webdav, "WebDAV", "cloud")
                    }

                    // Music's own section. It is the reason this sidebar is a split view:
                    // the adaptable TabView could not draw it.
                    if auth.signedIn || !macPlaylists.isEmpty {
                        // Liked Music heads the list, as it heads the Playlists
                        // page and the iPad sidebar: YouTube's own playlist of
                        // what was liked, which the account's list leaves out.
                        if auth.signedIn {
                            macPlaylistRow(id: "VLLM", title: "Liked Music", subtitle: String(localized: "Playlist")) {
                                LikedMusicArtwork(side: DS.Metrics.rowArt, cornerRadius: DS.Metrics.artRadius, symbolScale: 0.42)
                            }
                        }
                        ForEach(macPlaylists) { playlist in
                            // Each playlist by its own artwork, as the iPad's
                            // sidebar shows them, rather than one shared glyph.
                            macPlaylistRow(
                                id: playlist.browseId,
                                title: playlist.title,
                                subtitle: playlist.subtitle.isEmpty ? String(localized: "Playlist") : playlist.subtitle,
                                artworkUrl: playlist.thumbnailUrl
                            ) {
                                ArtworkView(url: playlist.thumbnailUrl, data: nil, side: DS.Metrics.rowArt)
                                    .playlistCover(playlist.browseId)
                                    .frame(width: DS.Metrics.rowArt, height: DS.Metrics.rowArt)
                                    .clipShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous))
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dsPanel()
        .focusSection()
        .padding(.leading, DS.Metrics.panelGap)
        .padding(.trailing, DS.Metrics.panelGap)
        .padding(.top, DS.Metrics.panelGap)
        .background(DS.Palette.canvas.ignoresSafeArea())
        .navigationTitle("BitChord")
    }

    /// The library panel's title row, as the streaming apps head it: the
    /// title opens the library, "+" makes a playlist, and the last button
    /// folds the panel away (the toolbar's sidebar button brings it back).
    private var macLibraryHeader: some View {
        HStack(spacing: 4) {
            Button {
                macSideBinding.wrappedValue = .recent
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "books.vertical.fill")
                        .scaledFont(size: 18, weight: .semibold)
                    Text("Your Library")
                        .scaledFont(size: 16, weight: .bold)
                        .lineLimit(1)
                }
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(MacLibraryTitleStyle())
            .help("Your Library")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if auth.signedIn {
                MacPanelIconButton(title: "New Playlist", symbol: "plus") {
                    appModel.playlistPicker = PlaylistPickerRequest(videoId: "", title: "")
                }
                .help("Create a new playlist")
            }
            MacPanelIconButton(title: "Hide Your Library", symbol: "sidebar.left") {
                macColumns = .detailOnly
            }
            .help("Hide Your Library")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    /// The main sections as the streaming apps' filter chips: one tap opens
    /// the section, and the chip stays lit while you are in it.
    private var macLibraryChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(MacLibraryChips.primary) { chip in
                    DSChip(
                        title: String(localized: chip.title),
                        isSelected: MacLibraryChips.isSelected(chip.side, current: macSide)
                    ) {
                        macSideBinding.wrappedValue = chip.side
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.never)
        .padding(.bottom, 8)
    }

    /// A library section: a 48 pt tile holding its glyph, like a playlist's art.
    @ViewBuilder
    private func macLibraryRow(_ side: MacSide, _ title: LocalizedStringKey, _ icon: String) -> some View {
        let isSelected = macSide == side
        MacSidebarRow(
            isSelected: isSelected,
            title: Text(title),
            subtitle: nil,
            icon: RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                .fill(DS.Palette.highlight)
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .symbolVariant(isSelected ? .fill : .none)
                        .foregroundStyle(isSelected ? DS.Palette.accent : DS.Palette.textSubdued)
                }
        ) {
            macSideBinding.wrappedValue = side
        }
    }

    @ViewBuilder
    private func macPlaylistRow<Icon: View>(id: String, title: String, subtitle: String, artworkUrl: String? = nil, @ViewBuilder icon: () -> Icon) -> some View {
        let side = MacSide.playlist(id: id, title: title)
        MacSidebarRow(
            isSelected: macSide == side,
            title: Text(title),
            subtitle: Text(subtitle),
            icon: icon(),
            pinBrowseId: id
        ) {
            macSideBinding.wrappedValue = side
        }
        .contextMenu {
            HomePinMenuButton(browseId: id, title: title, subtitle: subtitle, artworkUrl: artworkUrl)
            PlaylistCoverMenuItems(playlistId: id, title: title)
        }
    }

    @ViewBuilder
    private var macDetail: some View {
        switch macSide {
        case .home:
            HomeView(feed: homeFeed, scrollPosition: $homeScroll)
        case .explore:
            ExploreView()
        case .radio:
            RadioView()
        case .recent:
            LibraryView(lockedSection: .youtube)
        case .songs:
            LibraryView(lockedSection: .songs, hostsWindowControls: navigator.path.isEmpty)
        case .albums:
            LibraryView(lockedSection: .albums, hostsWindowControls: navigator.path.isEmpty)
        case .artists:
            LibraryView(lockedSection: .artists, hostsWindowControls: navigator.path.isEmpty)
        case .playlists:
            LibraryView(lockedSection: .playlists, hostsWindowControls: navigator.path.isEmpty)
        case .subscriptions:
            LibraryView(lockedSection: .subscriptions)
        case .madeForYou:
            LibraryView(lockedSection: .madeForYou)
        case .downloads:
            LibraryView(lockedSection: .downloads)
        case .onDevice:
            LibraryView(lockedSection: .ondevice)
        case .webdav:
            LibraryView(lockedSection: .webdav)
        case .search:
            SearchView(
                showsMacToolbar: navigator.path.isEmpty && !appModel.nowPlayingPresented,
                hostsWindowControls: navigator.path.isEmpty && !appModel.nowPlayingPresented
            )
        case .playlist(let id, let title):
            DetailView(browseId: id, initialTitle: title)
                .id(id)
        }
    }

    private var macSideBinding: Binding<MacSide> {
        Binding(
            get: { macSide },
            set: { side in
                // Same rule as the iPhone tabs: arriving at Search puts the
                // cursor in its field.
                if side == .search { appModel.focusSearch = true }
                macSide = side
                selection = side.tab.rawValue
            }
        )
    }

    private func loadMacPlaylists() async {
        guard auth.signedIn else {
            macPlaylists = []
            return
        }
        // One row per playlist id: the list can repeat one (ForEach then draws
        // it more than once), while two playlists may share a title. Liked
        // Music ("LM", also returned as "VLLM") is added manually at the top
        // of the sidebar section, as the iPad does, so it is filtered out here.
        var seen = Set<String>(["LM", "VLLM"])
        macPlaylists = await LibraryActions.userPlaylists().filter { seen.insert($0.playlistId).inserted }
    }
    #endif

    #if os(iOS)
    /// What the iPad's tabs and sidebar rows select: one of the tabs, or one of
    /// the listener's playlists, which each have a sidebar row of their own.
    enum RootPage: Hashable {
        case tab(AppModel.Tab)
        case playlist(String)
    }

    @Environment(\.colorScheme) private var sidebarScheme

    private func sidebarLabel(_ title: LocalizedStringKey, symbol: String, tab: AppModel.Tab) -> some View {
        let icons = SidebarSymbols.pair(symbol, dark: sidebarScheme == .dark)
        let active = resolvedTab(AppModel.Tab(rawValue: selection) ?? .home) == tab
        return Label { Text(title) } icon: {
            Image(uiImage: active ? icons.active : icons.idle).renderingMode(.original)
        }
    }

    private var tabShell: some View {
        PhoneTabBarAppearance.install()
        return TabView(selection: tabBinding) {
            if sizeClass == .regular {
                // The system's adaptable sidebar, as Music has it: the toggle at
                // the head of the top tab bar opens it, and the one in it closes
                // it. The bar shows Home, Explore, Radio, the Library section and
                // Search; the playlists are the sidebar's alone.
                Tab(value: RootPage.tab(.home)) {
                    HomeView(feed: homeFeed)
                        .historyStack(pageHistories.navigator(RootPage.tab(.home)))
                        .modifier(iPadPlaybackChrome())
                } label: {
                    sidebarLabel("Home", symbol: "house.fill", tab: .home)
                }
                Tab(value: RootPage.tab(.explore)) {
                    ExploreView()
                        .historyStack(pageHistories.navigator(RootPage.tab(.explore)))
                        .modifier(iPadPlaybackChrome())
                } label: {
                    sidebarLabel("Explore", symbol: "square.grid.2x2.fill", tab: .explore)
                }
                Tab(value: RootPage.tab(.radio)) {
                    RadioView()
                        .historyStack(pageHistories.navigator(RootPage.tab(.radio)))
                        .modifier(iPadPlaybackChrome())
                } label: {
                    sidebarLabel("Radio", symbol: "dot.radiowaves.left.and.right", tab: .radio)
                }
                TabSection("Library") {
                    // Programmatic destination for the group button. No visible
                    // category owns the landing page or shares its history.
                    Tab(value: RootPage.tab(.library)) {
                        LibraryView()
                            .environment(\.openLibraryShelf, { tab in
                                pageHistories.navigator(RootPage.tab(tab)).path = []
                                selection = tab.rawValue
                            })
                            .historyStack(pageHistories.navigator(RootPage.tab(.library)))
                            .modifier(iPadPlaybackChrome())
                    } label: { Text("Library") }
                    .customizationID("bitchord.library.overview")
                    .defaultVisibility(.hidden, for: .sidebar)
                    .customizationBehavior(.disabled, for: .sidebar)
                    .tabPlacement(.sidebarOnly)

                    ForEach(Self.librarySections, id: \.tab) { section in
                        Tab(value: RootPage.tab(section.tab)) {
                            librarySection(section.tab)
                        } label: {
                            sidebarLabel(section.title, symbol: section.symbol, tab: section.tab)
                        }
                    }
                    if WebDavStore.shared.isConfigured {
                        Tab(value: RootPage.tab(.libraryWebDav)) {
                            librarySection(.libraryWebDav)
                        } label: {
                            sidebarLabel("WebDAV", symbol: "cloud", tab: .libraryWebDav)
                        }
                    }
                }
                Tab(value: RootPage.tab(.search), role: .search) {
                    SearchView()
                        .historyStack(pageHistories.navigator(RootPage.tab(.search)))
                        .modifier(iPadPlaybackChrome())
                } label: {
                    sidebarLabel("Search", symbol: "magnifyingglass", tab: .search)
                }
                // The listener's own playlists, each by its own artwork, as the
                // Mac's sidebar has them. Sidebar rows only: each opens inside
                // Library > Playlists.
                TabSection("Playlists") {
                    ForEach(sidebarPlaylists) { playlist in
                        Tab(value: RootPage.playlist(playlist.playlistId)) {
                            // Passed through: choosing the row opens the
                            // playlist in Library > Playlists (`tabBinding`).
                            Color.clear
                        } label: {
                            Label {
                                Text(playlist.title)
                            } icon: {
                                if let art = PlaylistCovers.shared.sidebarTile(for: "VL" + playlist.playlistId, side: SidebarArtwork.side) ?? sidebarArtwork[playlist.playlistId] {
                                    Image(uiImage: art).renderingMode(.original)
                                } else {
                                    Image(systemName: "music.note.list")
                                }
                            }
                        }
                        .customizationID("bitchord.sidebar.playlist.\(playlist.playlistId)")
                        .tabPlacement(.sidebarOnly)
                    }
                }
                .customizationID("bitchord.sidebar.playlists")
                .defaultVisibility(.hidden, for: .tabBar)
            } else {
                Tab("Home", systemImage: "house.fill", value: RootPage.tab(.home)) {
                    HomeView(feed: homeFeed)
                        .modifier(PhoneTabChrome())
                }
                Tab("Explore", systemImage: "square.grid.2x2.fill", value: RootPage.tab(.explore)) {
                    ExploreView()
                        .modifier(PhoneTabChrome())
                }
                Tab("Radio", systemImage: "dot.radiowaves.left.and.right", value: RootPage.tab(.radio)) {
                    RadioView()
                        .modifier(PhoneTabChrome())
                }
                Tab("Library", systemImage: "square.stack.fill", value: RootPage.tab(.library)) {
                    LibraryView()
                        .modifier(PhoneTabChrome())
                }
                Tab("Search", systemImage: "magnifyingglass", value: RootPage.tab(.search), role: .search) {
                    SearchView()
                        .modifier(PhoneTabChrome())
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // The phone's bar draws its selected tab in white, the rest in grey
        // (PhoneTabBarAppearance); each phone tab's page puts the accent back
        // for its own controls (PhoneTabChrome). The iPad keeps the accent,
        // which its sidebar selection is drawn with.
        .tint(sizeClass == .regular ? DS.Palette.accent : DS.Palette.textPrimary)
        .tabViewCustomization($tabCustomization)
        .environment(\.sidebarGuard, sidebarGuard)
        .onAppear {
            sidebarGuard.onLibrary = { [pageHistories, destination = $selection] in
                pageHistories.navigator(RootPage.tab(.library)).path = []
                destination.wrappedValue = AppModel.Tab.library.rawValue
            }
            sidebarGuard.onPlaylist = { index in
                if sidebarPlaylists.indices.contains(index) { openSidebarPlaylist(sidebarPlaylists[index].playlistId) }
            }
        }
        .onDisappear {
            sidebarGuard.onPlaylist = { _ in }
        }
        .tabViewSidebarBottomBar { IPadSidebarFooter() }
        .modifier(PlaybackPillMount())
    }
    #endif

    #if os(iOS)
    private var tabBinding: Binding<RootPage> {
        Binding(
            get: {
                if let passing = passingPlaylist { return .playlist(passing) }
                let tab = resolvedTab(AppModel.Tab(rawValue: selection) ?? .home)
                return .tab(tab)
            },
            set: { page in
                guard case .tab(let newTab) = page else {
                    // Normally refused before it gets here (SidebarSelectionGuard).
                    // If it does arrive, the selection rests on the row for one
                    // turn: handing the `TabView` back the value it already had
                    // would leave it on the row's empty page.
                    if case .playlist(let id) = page {
                        passingPlaylist = id
                        Task { @MainActor in
                            passingPlaylist = nil
                            openSidebarPlaylist(id)
                        }
                    }
                    return
                }
                // SwiftUI can write the group's child after a top-bar retap.
                // Only an explicit sidebar selection should open a category.
                if sizeClass == .regular, Self.isLibrarySection(newTab),
                   sidebarGuard.controller?.sidebar.isHidden == true {
                    sidebarGuard.onLibrary()
                    return
                }
                Self.noteSearchRetap(newTab, current: resolvedTab(AppModel.Tab(rawValue: selection) ?? .home), appModel: appModel)
                selection = newTab.rawValue
            }
        )
    }

    /// Opens a sidebar playlist inside Library > Playlists, pushed on that tab's
    /// history so back returns to the list.
    private func openSidebarPlaylist(_ id: String) {
        guard let playlist = sidebarPlaylists.first(where: { $0.playlistId == id }) else { return }
        pageHistories.navigator(RootPage.tab(.libraryPlaylists)).path = [PushRoute(id: UUID()) {
            AnyView(DetailView(browseId: playlist.browseId, initialTitle: playlist.title))
        }]
        selection = AppModel.Tab.libraryPlaylists.rawValue
    }
    #else
    private var tabBinding: Binding<AppModel.Tab> {
        Binding(
            get: { resolvedTab(AppModel.Tab(rawValue: selection) ?? .home) },
            set: { newTab in
                Self.noteSearchRetap(newTab, current: resolvedTab(AppModel.Tab(rawValue: selection) ?? .home), appModel: appModel)
                selection = newTab.rawValue
            }
        )
    }
    #endif

    /// Upstream's `searchFocusTrigger`: re-tapping the tab that is already
    /// selected focuses its search field rather than doing nothing. A `TabView`
    /// cannot tell a re-tap from a no-op tap on its own — the binding's setter
    /// only sees the value it is being set to — so the "same tab again" case is
    /// recognised here.
    ///
    /// Only Search, because a field is the only thing on any of the other tabs
    /// that a re-tap could reasonably mean. A re-tap that scrolled Home to the
    /// top or popped the Library back would be inventing behaviour nobody asked
    /// for.
    private static func noteSearchRetap(_ tab: AppModel.Tab, current: AppModel.Tab, appModel: AppModel) {
        if tab == .search, tab == current { appModel.searchFocusTrigger &+= 1 }
    }

    private func resolvedTab(_ tab: AppModel.Tab) -> AppModel.Tab {
        #if os(macOS)
        if tab == .library { return .libraryYouTube }
        return tab
        #else
        if sizeClass == .regular {
            // A playlist chosen in an earlier launch is not remembered; its list is.
            if tab == .sidebarPlaylist { return .libraryPlaylists }
            return tab
        }
        // Radio has its own phone tab. The previous Radio tab borrowed the Made
        // for You raw value, so that saved selection migrates to Radio as well;
        // other library sections chosen on iPad land on the unified Library tab.
        if tab == .radio || tab == .libraryMadeForYou { return .radio }
        return Self.isLibrarySection(tab) ? .library : tab
        #endif
    }
}

#if os(macOS)
/// What the Mac sidebar can select: a destination, or one of the listener's own
/// playlists.
enum MacSide: Hashable {
    case home, explore, radio, recent, songs, albums, artists, playlists
    case subscriptions, madeForYou, downloads, onDevice, webdav, search
    case playlist(id: String, title: String)

    /// A deep link or a menu item names one of the canonical tabs; the sidebar
    /// has one row for each of them.
    init(tab: AppModel.Tab) {
        switch tab {
        case .home: self = .home
        case .explore: self = .explore
        case .radio: self = .radio
        case .library, .libraryYouTube: self = .recent
        case .librarySongs: self = .songs
        case .libraryAlbums: self = .albums
        case .libraryArtists: self = .artists
        case .libraryPlaylists, .sidebarPlaylist: self = .playlists
        case .librarySubscriptions: self = .subscriptions
        case .libraryMadeForYou: self = .madeForYou
        case .libraryDownloads: self = .downloads
        case .libraryOnDevice: self = .onDevice
        case .libraryWebDav: self = .webdav
        case .search: self = .search
        }
    }

    /// The canonical tab to remember this row as, in the same scene storage the
    /// iOS tabs use, so the Mac reopens where it was left.
    var tab: AppModel.Tab {
        switch self {
        case .home: .home
        case .explore: .explore
        case .radio: .radio
        case .recent: .libraryYouTube
        case .songs: .librarySongs
        case .albums: .libraryAlbums
        case .artists: .libraryArtists
        case .playlists, .playlist: .libraryPlaylists
        case .subscriptions: .librarySubscriptions
        case .madeForYou: .libraryMadeForYou
        case .downloads: .libraryDownloads
        case .onDevice: .libraryOnDevice
        case .webdav: .libraryWebDav
        case .search: .search
        }
    }

    var hostsOwnToolbarControls: Bool {
        switch self {
        case .search, .songs, .albums, .artists, .playlists:
            true
        default:
            false
        }
    }
}

/// A row in the library panel, in the streaming apps' style: 48 pt art, a
/// title and a subdued subtitle, a flat row that lights up on hover and stays
/// lit when selected, with a thin accent bar at its leading edge so the
/// selection does not rest on the fill alone.
private struct MacSidebarRow<Icon: View>: View {
    let isSelected: Bool
    let title: Text
    let subtitle: Text?
    let icon: Icon
    /// A playlist row's browse id, for the "pinned to Home" badge.
    var pinBrowseId: String? = nil
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon
                    .frame(width: DS.Metrics.rowArt, height: DS.Metrics.rowArt)
                VStack(alignment: .leading, spacing: 2) {
                    title
                        .scaledFont(size: 15, weight: isSelected ? .semibold : .regular)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                    if let subtitle {
                        HStack(spacing: 4) {
                            HomePinBadge(browseId: pinBrowseId, size: 10)
                            subtitle
                                .scaledFont(size: 13)
                                .foregroundStyle(DS.Palette.textSubdued)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: DS.Metrics.rowHeight, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: DS.Metrics.cardRadius, style: .continuous)
                    .fill(backgroundColor)
            }
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(DS.Palette.accent)
                        .frame(width: 3, height: 24)
                        .offset(x: -1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Metrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.once(reduceMotion, curve: .easeOut(duration: 0.15)), value: isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var backgroundColor: Color {
        if isSelected { return DS.Palette.highlight }
        if isHovered { return DS.Palette.highlight.opacity(0.55) }
        return .clear
    }
}

/// The library title: subdued at rest, white on hover, as the streaming
/// apps draw it.
private struct MacLibraryTitleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TitleBody(configuration: configuration)
    }

    private struct TitleBody: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovered ? DS.Palette.textPrimary : DS.Palette.textSubdued)
                .opacity(configuration.isPressed ? 0.8 : 1)
                .onHover { isHovered = $0 }
        }
    }
}

/// A 32 pt round icon button in the library panel's header.
private struct MacPanelIconButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isHovered ? DS.Palette.textPrimary : DS.Palette.textSubdued)
                .frame(width: 32, height: 32)
                .background(Circle().fill(isHovered ? DS.Palette.highlight : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale())
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(title))
    }
}

/// Configure the system-generated toolbar items without creating another
/// sidebar button. TabView puts its toggle in the sidebar's toolbar section;
/// that section can have no room for it when the sidebar is collapsed.
private struct MacWindowToolbar: NSViewRepresentable {
    let isPlayerPresented: Bool

    func makeNSView(context: Context) -> MacWindowToolbarView { MacWindowToolbarView() }
    func updateNSView(_ nsView: MacWindowToolbarView, context: Context) {
        nsView.setPlayerPresented(isPlayerPresented)
    }
}

private final class MacWindowToolbarView: NSView {
    private var isPlayerPresented = false
    private var wasPlayerPresented = false
    private var normalItems: [NSToolbarItem.Identifier: Bool] = [:]
    private var observers: [NSObjectProtocol] = []
    private var updateScheduled = false
    private var isConfiguring = false

    func setPlayerPresented(_ presented: Bool) {
        guard isPlayerPresented != presented else { return }
        isPlayerPresented = presented
        scheduleUpdate()
        for delay in [0.05, 0.15, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.configureToolbar()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        guard let window else { return }
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, !self.isConfiguring, (note.object as? NSToolbar) === self.window?.toolbar else { return }
                self.scheduleUpdate()
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            self?.scheduleUpdate()
        })
        scheduleUpdate()
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func scheduleUpdate() {
        guard window != nil, !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateScheduled = false
            self.configureToolbar()
        }
    }

    private func configureToolbar() {
        guard let toolbar = window?.toolbar, !isConfiguring else { return }
        isConfiguring = true
        defer { isConfiguring = false }
        if isPlayerPresented {
            // Spacing and window-level controls stay visible; browse controls
            // and the sidebar toggle are hidden while the player owns the window.
            for item in toolbar.items where (normalItems[item.itemIdentifier] != nil || Self.isSidebarToggle(item))
                && !Self.isSpacing(item)
                && !Self.isWindowControl(item) {
                item.isHidden = true
            }
        } else {
            if wasPlayerPresented {
                for item in toolbar.items {
                    if let hidden = normalItems[item.itemIdentifier] { item.isHidden = hidden }
                }
            }
            // The sidebar toggle belongs in the sidebar's own titlebar, beside
            // the traffic lights, as in Music and Finder — not floating at the
            // head of the content column. Keep SwiftUI's own control and
            // action: reinserting its identifier asks the window's existing
            // toolbar delegate for the same item.
            if let toggleIndex = toolbar.items.firstIndex(where: Self.isSidebarToggle),
               let dividerIndex = toolbar.items.firstIndex(where: {
                   $0 is NSTrackingSeparatorToolbarItem
               }), toggleIndex > dividerIndex {
                let identifier = toolbar.items[toggleIndex].itemIdentifier
                toolbar.removeItem(at: toggleIndex)
                toolbar.insertItem(withItemIdentifier: identifier, at: dividerIndex)
            }
            if let toggle = toolbar.items.first(where: Self.isSidebarToggle) {
                toggle.visibilityPriority = .user
            }
            normalItems = Dictionary(toolbar.items.map { ($0.itemIdentifier, $0.isHidden) }, uniquingKeysWith: { first, _ in first })
        }
        wasPlayerPresented = isPlayerPresented
    }

    private static func isSpacing(_ item: NSToolbarItem) -> Bool {
        item.itemIdentifier == .flexibleSpace || item.itemIdentifier == .space
            || item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("spacer")
            || item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("space")
    }

    private static func isWindowControl(_ item: NSToolbarItem) -> Bool {
        item.itemIdentifier.rawValue == MacToolbarItemID.account
            || item.itemIdentifier.rawValue == MacToolbarItemID.downloads
    }

    private static func isSidebarToggle(_ item: NSToolbarItem) -> Bool {
        item.itemIdentifier == .toggleSidebar
            || item.itemIdentifier.rawValue.hasSuffix(".toggleSidebar")
    }
}
#endif

/// The shared playback pill (UI spec §3.1/§3.2): `.tabViewBottomAccessory` on
/// iOS 26 — Music's own bottom accessory — with a material `safeAreaInset`
/// fallback below that floor. Same view, mounted per platform.
///
/// The accessory is tab-level, so it is unaffected by iPad sidebar
/// collapse/expand; inset mounting broke that and overlapped the tab bar.
struct PlaybackPillMount: ViewModifier {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The keyboard covers the tab bar, and the accessory with it, so while it
    /// is up the iPhone's pill rides on top of it instead (the iPad's per-tab
    /// inset does that on its own).
    @State private var keyboardUp = false
    /// The area the keyboard-up pill floats in, as reported by the probe.
    @State private var searchProbeAreaSize: CGSize = .zero
    /// The focused native search field's frame in that area's coordinate space.
    @State private var focusedSearchFieldFrame: CGRect?
    /// The pill's measured height, seeded with its resting height so the first
    /// frame after the keyboard appears is already placed correctly.
    @State private var keyboardPillHeight: CGFloat = 56
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if sizeClass == .regular {
            // An iPad mounts per tab (iPadPlaybackChrome), on every version.
            // Since the sidebar became IPadSidebar's push column, the TabView
            // is `.tabBarOnly`, and the system bottom accessory draws its own
            // glass bar across the whole content width — framing the pill
            // inside it only centred the controls in a full-width bar. The
            // per-tab inset sits in the content column, so it reflows with
            // the sidebar and keeps Music's 620 pt width.
            content
        } else if #available(iOS 26.0, *) {
            // iPhone from 26: Music's own bottom accessory, full width. A scroll
            // down minimizes the tab bar and the pill drops into it, between
            // the selected tab and Search.
            accessory(content.tabBarMinimizeBehavior(.onScrollDown))
                .overlay(alignment: .bottom) { keyboardPill }
                .overlay {
                    // Fills the same area as the pill overlay, so the field
                    // frame it reports shares the pill's coordinate space.
                    NativeSearchFieldProbe { areaSize, fieldFrame in
                        if searchProbeAreaSize != areaSize {
                            searchProbeAreaSize = areaSize
                        }
                        if focusedSearchFieldFrame != fieldFrame {
                            withAnimation(.smooth(duration: 0.25)) {
                                focusedSearchFieldFrame = fieldFrame
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                    withAnimation(.smooth(duration: 0.25)) { keyboardUp = true }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                    withAnimation(.smooth(duration: 0.25)) {
                        keyboardUp = false
                        focusedSearchFieldFrame = nil
                    }
                }
        } else {
            fallbackMount(content)
        }
        #else
        // macOS mounts the pill on the detail column (`macSplit`), so it
        // floats over the content rather than across the sidebar.
        content
        #endif
    }

    #if os(iOS)
    /// Where the keyboard-up pill goes relative to the focused native search
    /// field. Both frames are measured in the probe's coordinate space — the
    /// same space the pill overlay lays out in — so a field anchored at the
    /// top never moves the pill, a field anchored at the bottom gets the pill
    /// stacked above it when there is room, and only a collision with no room
    /// above stands the pill down.
    private var keyboardPillPlacement: KeyboardPillPlacement {
        KeyboardPillPlacement.resolve(
            pillFrame: CGRect(
                x: PhoneShellMetrics.pillMargin,
                y: searchProbeAreaSize.height - PhoneShellMetrics.pillMargin - keyboardPillHeight,
                width: max(searchProbeAreaSize.width - PhoneShellMetrics.pillMargin * 2, 0),
                height: keyboardPillHeight
            ),
            searchFieldFrame: keyboardUp ? focusedSearchFieldFrame : nil,
            areaFrame: CGRect(origin: .zero, size: searchProbeAreaSize)
        )
    }

    private var keyboardPillLift: CGFloat {
        guard case .stacked(let lift) = keyboardPillPlacement else { return 0 }
        return lift
    }

    private var keyboardPillSuppressed: Bool {
        guard case .suppressed = keyboardPillPlacement else { return false }
        return true
    }

    /// The pill floating above the keyboard, stacked above a bottom-anchored
    /// search field when one collides with its resting spot.
    @ViewBuilder
    private var keyboardPill: some View {
        if keyboardUp, !keyboardPillSuppressed {
            PlaybackPill()
                // The accessory's glass is the tab bar's; out here the pill
                // would otherwise have none. The mini player's 8 pt card shape.
                .chromeGlass(in: RoundedRectangle(cornerRadius: DS.Metrics.panelRadius, style: .continuous))
                .tint(DS.Palette.accent)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    guard height > 0, height != keyboardPillHeight else { return }
                    keyboardPillHeight = height
                }
                .padding(.horizontal, PhoneShellMetrics.pillMargin)
                .padding(.bottom, PhoneShellMetrics.pillMargin + keyboardPillLift)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.smooth(duration: 0.25), value: keyboardPillLift)

        }
    }

    /// The bottom accessory, stood down from 26.1 while the pill rides the
    /// keyboard, so there is only ever one pill (and one zoom source for Now
    /// Playing). On 26.0 the covered one stays mounted.
    @available(iOS 26.0, *)
    @ViewBuilder
    private func accessory(_ content: some View) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: !keyboardUp) {
                PlaybackAccessory()
            }
        } else {
            content.tabViewBottomAccessory {
                PlaybackAccessory()
            }
        }
    }

    private func fallbackMount(_ content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            PlaybackPill()
                .tint(DS.Palette.accent)
                // Clamped to 720pt so it centers elegantly on iPad while taking
                // natural width on iPhone: a card floating 8 pt in from each
                // edge and 8 pt above the tab bar.
                .frame(maxWidth: 720)
                .padding(.horizontal, PhoneShellMetrics.pillMargin)
                .padding(.bottom, PhoneShellMetrics.pillMargin)
                .frame(maxWidth: .infinity)
        }
    }
    #endif
}

#if os(iOS)
/// Reports the frame of the native `.searchable` field that holds the
/// keyboard, measured in the probe's own coordinate space.
///
/// The keyboard-up pill floats at the bottom of its area; whether that
/// collides with the search field depends on where the system actually
/// anchored the field — top on some devices and configurations, bottom on
/// others — so the mount measures it instead of assuming. The probe fills the
/// same area as the pill overlay, which puts both in one coordinate space. It
/// draws nothing and takes no touches, and it reports nil whenever the
/// keyboard belongs to some other field, so nothing changes for anyone not
/// typing in a search field.
private struct NativeSearchFieldProbe: UIViewRepresentable {
    /// `areaSize` is the probe's bounds size; `fieldFrame` is the focused
    /// search field's frame in the probe's coordinate space, nil when no
    /// search field holds the keyboard.
    var onUpdate: (CGSize, CGRect?) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.onUpdate = onUpdate
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onUpdate = onUpdate
        // SwiftUI re-invokes this on every state change (playback ticks
        // included); re-measuring each time would walk the window hierarchy
        // and re-report identical values for nothing. Only recompute when
        // the keyboard is up or the probe's size actually moved.
        guard uiView.needsRecompute else { return }
        DispatchQueue.main.async { [weak uiView] in uiView?.recompute() }
    }

    final class ProbeView: UIView {
        var onUpdate: ((CGSize, CGRect?) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var keyboardShown = false
        private var lastReportedSize: CGSize?
        private var lastReportedField: CGRect?
        private var hasReported = false
        private var lastWalk = Date.distantPast

        /// Whether a SwiftUI view update should re-measure: only while the
        /// keyboard is up (the field rides with it, independently of the
        /// probe) or when the probe's size moved since the last report.
        var needsRecompute: Bool {
            keyboardShown || bounds.size != lastReportedSize
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isOpaque = false
            backgroundColor = .clear
            for name in [
                UIResponder.keyboardWillShowNotification,
                UIResponder.keyboardDidShowNotification,
                UIResponder.keyboardWillHideNotification,
                UIResponder.keyboardDidHideNotification,
            ] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    guard let self else { return }
                    self.keyboardShown = name == UIResponder.keyboardWillShowNotification
                        || name == UIResponder.keyboardDidShowNotification
                    self.recompute()
                    // The field rides up with the keyboard; re-measure as it
                    // settles so the pill tracks the real placement.
                    for delay in [0.05, 0.15, 0.3, 0.5] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            self?.recompute()
                        }
                    }
                })
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recompute()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Walking the window's hierarchy on every layout pass while the
            // keyboard is down would tax every scroll frame for nothing.
            guard keyboardShown else {
                reportSizeIfChanged()
                return
            }
            // Throttle the walk during the keyboard's own layout churn.
            guard Date().timeIntervalSince(lastWalk) > 0.05 else { return }
            recompute()
        }

        func recompute() {
            lastWalk = Date()
            guard let onUpdate else { return }
            let size = bounds.size
            let field = keyboardShown ? Self.focusedSearchFieldFrame(relativeTo: self) : nil
            // Keyboard-settle timers and view updates re-enter here constantly;
            // skip the report when the measurement is unchanged so listeners
            // are not re-invalidated with identical values.
            if hasReported, size == lastReportedSize, field == lastReportedField { return }
            hasReported = true
            lastReportedSize = size
            lastReportedField = field
            DispatchQueue.main.async { onUpdate(size, field) }
        }

        private func reportSizeIfChanged() {
            guard let onUpdate, bounds.size != lastReportedSize else { return }
            let size = bounds.size
            hasReported = true
            lastReportedSize = size
            lastReportedField = nil
            DispatchQueue.main.async { onUpdate(size, nil) }
        }

        /// The `.searchable` field currently holding the keyboard, as a frame
        /// in `probe`'s coordinate space — nil when the keyboard belongs to
        /// some other field or window, or to nothing.
        private static func focusedSearchFieldFrame(relativeTo probe: UIView) -> CGRect? {
            guard let window = probe.window,
                  let field = findFocusedSearchField(in: window),
                  field.window === window,
                  !field.isHidden,
                  field.alpha > 0.01
            else {
                return nil
            }
            return field.convert(field.bounds, to: probe)
        }

        private static func findFocusedSearchField(in view: UIView) -> UISearchTextField? {
            if let field = view as? UISearchTextField, field.isFirstResponder {
                return field
            }
            for subview in view.subviews {
                if let found = findFocusedSearchField(in: subview) {
                    return found
                }
            }
            return nil
        }
    }
}
#endif

#if os(iOS)
/// The pill in the iPhone's bottom accessory, told whether the minimized tab
/// bar has it inline.
@available(iOS 26.0, *)
private struct PlaybackAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        PlaybackPill(inline: placement == .inline)
            // The tab bar's white selection tint stops at the bar.
            .tint(DS.Palette.accent)
    }
}

/// The iPhone shell's spacing: the mini player floats this far in from each
/// edge and above the tab bar.
enum PhoneShellMetrics {
    static let pillMargin: CGFloat = 8
    /// How far above the tab bar (and the mini player) the page fades to black.
    /// Kept short and light (35 % at the bars' top edge) so the last row
    /// above the bars stays readable without extra scroll clearance.
    static let fadeHeight: CGFloat = 20
}

/// Each iPhone tab page in the dark shell: the page colour behind it, the
/// accent back for its own controls (the bar above is tinted white), and the
/// fade to black that runs up from behind the tab bar and the mini player, so
/// content scrolls away under the bar rather than into a hard edge.
private struct PhoneTabChrome: ViewModifier {
    @State private var keyboardUp = false

    func body(content: Content) -> some View {
        content
            .tint(DS.Palette.accent)
            .background(DS.Palette.base.ignoresSafeArea())
            .overlay { TabBarFade().opacity(keyboardUp ? 0 : 1) }
            // The bar is under the keyboard then; a fade above the keys
            // would only darken the results being typed for.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(.easeOut(duration: 0.2)) { keyboardUp = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(.easeOut(duration: 0.2)) { keyboardUp = false }
            }
    }
}

/// The fade behind the bottom bars. The bars' area (tab bar, bottom accessory,
/// home indicator) is measured first, by a probe that alone reaches into the
/// bottom safe area; the gradient is then drawn as that area plus a short lead
/// above it, hung below the page's safe-area edge. So it tracks the accessory
/// and a minimized tab bar as they change, and the readable page above the
/// bars is touched only by the faint `fadeHeight` lead.
private struct TabBarFade: View {
    @State private var ownHeight: CGFloat = 0
    @State private var reachHeight: CGFloat = 0

    /// How far the bottom safe area reaches below this view's own frame.
    private var barsInset: CGFloat { max(reachHeight - ownHeight, 0) }

    var body: some View {
        let fade = PhoneShellMetrics.fadeHeight
        let total = fade + barsInset
        Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if ownHeight != height { ownHeight = height }
            }
            .background(alignment: .top) {
                // Measurement only: the same frame extended through the
                // bottom safe area; the difference is the bars' height.
                Color.clear
                    .ignoresSafeArea(.container, edges: .bottom)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if reachHeight != height { reachHeight = height }
                    }
            }
            .overlay(alignment: .bottom) {
                LinearGradient(
                    stops: [
                        .init(color: DS.Palette.canvas.opacity(0), location: 0),
                        .init(color: DS.Palette.canvas.opacity(0.35), location: total > 0 ? fade / total : 0.5),
                        .init(color: DS.Palette.canvas.opacity(0.85), location: total > 0 ? (fade + barsInset * 0.5) / total : 0.8),
                        .init(color: DS.Palette.canvas, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: total)
                // Hung below the safe-area edge: only `fade` points sit over
                // the page, the rest is behind the bars.
                .padding(.bottom, -barsInset)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The phone's tab bar: white selected icon and label, grey for the rest,
/// small labels. Below iOS 26 the bar's own background is cleared so the page's
/// fade to black (TabBarFade) is the bar; from 26 the bar keeps its Liquid
/// Glass and only the unselected colour is set.
@MainActor
enum PhoneTabBarAppearance {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let compact = UITraitCollection(horizontalSizeClass: .compact)
        let bar = UITabBar.appearance(for: compact)
        let selected = dynamic(dark: 0xFFFFFF, light: 0x000000)
        let idle = dynamic(dark: 0xA7A7A7, light: 0x6A6A6A)
        bar.unselectedItemTintColor = idle
        bar.tintColor = selected
        if #available(iOS 26.0, *) { return }

        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        let font = UIFont.systemFont(ofSize: 10, weight: .medium)
        for item in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            item.normal.iconColor = idle
            item.normal.titleTextAttributes = [.foregroundColor: idle, .font: font]
            item.selected.iconColor = selected
            item.selected.titleTextAttributes = [.foregroundColor: selected, .font: font]
        }
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
    }

    private static func dynamic(dark: UInt32, light: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .light ? UIColor(hex: light) : UIColor(hex: dark) }
    }
}

/// iPad per-tab pill mount. Lives inside the detail column so sidebar
/// collapse/expand reflows it and it stays centered on the main view. Content-sized at 620pt like Music's
/// compact pill instead of the full-width stretch of the tab-level
/// accessory container. No-op on iPhone, which mounts once at the TabView.
struct iPadPlaybackChrome: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppModel.self) private var appModel

    func body(content: Content) -> some View {
        pill(content)
            .background { if sizeClass == .regular { SidebarSelectionGuardInstaller() } }
            // The search pill takes the tab bar's place while it is open.
            .toolbar(appModel.iPadSearchExpanded ? .hidden : .automatic, for: .tabBar)
    }

    @ViewBuilder
    private func pill(_ content: Content) -> some View {
        // Every iOS version: the system bottom accessory spans the whole
        // content width on iPad (see PlaybackPillMount).
        if sizeClass == .regular {
            content
                .background(DS.Palette.base.ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    PlaybackPill()
                        .frame(maxWidth: 620)
                        .padding(.horizontal, PhoneShellMetrics.pillMargin)
                        .padding(.bottom, PhoneShellMetrics.pillMargin)
                        .frame(maxWidth: .infinity)
                }
        } else {
            content
        }
    }
}
#endif

#if os(iOS)
struct NowPlayingTakeover: ViewModifier {
    @Binding var isPresented: Bool
    var zoomNamespace: Namespace.ID

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented) {
            PlayerNavigationStack()
                .overlay { ToastHost() }
                .navigationTransition(.zoom(sourceID: NowPlayingZoom.sourceID, in: zoomNamespace))
        }
    }
}

/// The player as the root of its own stack, so an artist or album opened from
/// it is pushed over it and the system back button returns to it.
private struct PlayerNavigationStack: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        NavigationStack(path: $appModel.playerPath) {
            NowPlayingView()
                .songInfoSheetHost()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: BrowseDestination.self) { destination in
                    switch destination {
                    case .detail(let browseId, let title):
                        DetailView(browseId: browseId, initialTitle: title)
                    }
                }
        }
    }
}

enum NowPlayingZoom {
    static let sourceID = "now-playing"
}

private struct NowPlayingZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var nowPlayingZoomNamespace: Namespace.ID? {
        get { self[NowPlayingZoomNamespaceKey.self] }
        set { self[NowPlayingZoomNamespaceKey.self] = newValue }
    }
}
#endif
