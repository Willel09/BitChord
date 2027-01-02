#if os(macOS)
import SwiftUI
import AppKit
import BitChordShared

/// Stable identifiers for the window toolbar's own controls, so toolbar
/// customisation and SwiftUI's own diffing keep track of them.
enum MacToolbarItemID {
    /// The top bar while Search hosts it, with the live search field.
    static let searchField = "bitchord.searchField"
    static let searchSource = "bitchord.searchSource"
    /// The top bar on every other page: Home, Radio, the search capsule
    /// that takes you to Search, and Explore.
    static let topBar = "bitchord.topBar"
    static let account = "bitchord.account"
    static let downloads = "bitchord.downloads"
}

/// Which panel is open beside the library.
///
/// Lyrics and the queue used to be destinations *inside* the full player, which
/// on the Mac meant the whole window. Music keeps them in a trailing inspector
/// so the library stays where it is while you read the lyrics — this is that
/// panel, and the player keeps them too for when it is open.
enum MacInspectorKind: String, Identifiable {
    case lyrics
    case queue

    var id: String { rawValue }

    var label: String {
        self == .lyrics ? String(localized: "Lyrics") : String(localized: "Queue")
    }
}

extension EnvironmentValues {
    /// The inspector the pill's lyrics and queue buttons open and close.
    @Entry var macInspectorSelection: Binding<MacInspectorKind?> = .constant(nil)
    /// The main window's account sheet, owned by `MacWindowAccountToolbar`.
    @Entry var macAccountSheet: Binding<Bool> = .constant(false)
    /// True in the main window, whose top bar carries Home, Radio and
    /// Explore. A browse window's Search keeps the search capsule alone: its
    /// buttons would steer the main window from another one.
    @Entry var macMainWindow = false
}

/// The main window's trailing controls: account, then Downloads.
struct MacWindowControls: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(id: MacToolbarItemID.account, placement: .primaryAction) {
            MacAccountToolbarButton()
        }
        ToolbarItem(id: MacToolbarItemID.downloads, placement: .primaryAction) {
            MacDownloadsButton()
        }
    }
}

/// The full-width now-playing bar along the bottom of the main window, on the
/// black canvas under the panels — the desktop streaming layout. It is laid
/// out below the whole split view rather than inset into each page, so the
/// root page and every pushed one share the one bar, and it spans the
/// library panel as well as the content.
///
/// The bar itself is `PlaybackPill`; this only decides where it goes.
struct MacPillInset: ViewModifier {
    /// The full player owns the window while it is up: the bar steps out of
    /// the way (kept mounted, as the pages under the player are).
    var isPlayerPresented = false

    /// The bar's band: 72 pt of controls with an 8 pt canvas gutter above and
    /// below, 88 pt in all. `ToastHost` keeps its banners 96 pt clear of the
    /// window's bottom, so the band must not grow past that.
    static let barHeight: CGFloat = DS.Metrics.nowPlayingBarHeight
    static let gutter: CGFloat = DS.Metrics.panelGap

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            PlaybackPill()
                .frame(maxWidth: .infinity, minHeight: Self.barHeight, maxHeight: Self.barHeight)
                .padding(.horizontal, Self.gutter)
                .padding(.vertical, Self.gutter)
                .frame(maxWidth: .infinity)
                .background(DS.Palette.canvas)
                .opacity(isPlayerPresented ? 0 : 1)
                .allowsHitTesting(!isPlayerPresented)
                .accessibilityHidden(isPlayerPresented)
                .frame(height: isPlayerPresented ? 0 : nil, alignment: .top)
                .clipped()
                .focusSection()
        }
    }
}

/// The sidebar's sizes, and where its folded state is kept.
enum MacSidebar {
    // No dots in these: `@AppStorage` observes its key as a KVO key path, so a
    // dotted one reports a change on every pass and the window never settles.
    static let collapsedKey = "mac_sidebar_collapsed"
    static let widthKey = "mac_sidebar_width"
    static let railWidth: CGFloat = 72
    static let minWidth = 220.0
    static let maxWidth = 420.0
}

/// View > Collapse Sidebar, with the system's usual shortcut. It folds the
/// sidebar to its rail, never away.
struct MacSidebarCommands: Commands {
    @AppStorage(MacSidebar.collapsedKey) private var collapsed = false

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button(collapsed ? "Expand Sidebar" : "Collapse Sidebar") { collapsed.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
    }
}

/// The library's sections: chips in the open panel, icon rows in the rail.
enum MacLibraryChips {
    struct Item: Identifiable {
        let side: MacSide
        let title: LocalizedStringResource
        let symbol: String
        var id: String { "\(side.tab.rawValue)" }
    }

    /// The panel's chips: the sections a listener filters by most. The
    /// panel's list holds the rest of the sections, so each is shown once.
    static let primary: [Item] = [
        Item(side: .playlists, title: "Playlists", symbol: "music.note.list"),
        Item(side: .artists, title: "Artists", symbol: "music.mic"),
        Item(side: .albums, title: "Albums", symbol: "square.stack"),
        Item(side: .songs, title: "Songs", symbol: "music.note"),
        Item(side: .downloads, title: "Downloads", symbol: "arrow.down.circle"),
        Item(side: .onDevice, title: "On Device", symbol: "internaldrive"),
    ]

    /// A playlist's page belongs to the Playlists chip.
    static func isSelected(_ chip: MacSide, current: MacSide) -> Bool {
        if chip == .playlists, case .playlist = current { return true }
        return chip == current
    }
}

// MARK: - Top bar

/// What the top bar marks as the current page.
enum MacTopBarDestination {
    case home, radio, explore, search, other

    init(_ side: MacSide) {
        switch side {
        case .home: self = .home
        case .radio: self = .radio
        case .explore: self = .explore
        case .search: self = .search
        default: self = .other
        }
    }
}

/// The streaming app's global top bar, centred in the titlebar: a round Home
/// button, a round Radio button, and the wide search capsule with Explore's
/// browse button at its end. Back and forward, account
/// and Downloads keep their own toolbar slots either side of it.
///
/// The main window passes its own live field (`MacWindowSearchField`), the
/// same on every page; a browse window's Search passes its page's field.
struct MacTopBar<Field: View>: View {
    var current: MacTopBarDestination
    /// Home, Radio and Explore: the main window only.
    var showsDestinations = true
    var isSearchFocused = false
    /// A click on the capsule outside its controls.
    var onActivate: () -> Void
    @ViewBuilder var field: Field

    @Environment(AppModel.self) private var appModel
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            if showsDestinations {
                MacTopBarRoundButton(
                    title: "Home",
                    symbol: "house",
                    isSelected: current == .home
                ) { appModel.requestedTab = .home }
                MacTopBarRoundButton(
                    title: "Radio",
                    symbol: "dot.radiowaves.left.and.right",
                    isSelected: current == .radio
                ) { appModel.requestedTab = .radio }
            }
            MacTopBarCapsule(
                isFocused: isSearchFocused,
                isSearchPage: current == .search,
                showsBrowse: showsDestinations,
                isBrowseSelected: current == .explore,
                onActivate: onActivate,
                onBrowse: { appModel.requestedTab = .explore }
            ) { field }
            .frame(width: capsuleWidth)
        }
        .background(WindowWidthReader { width in
            if width != windowWidth { windowWidth = width }
        }.frame(width: 0, height: 0))
    }

    /// About a third of the window, as the streaming app's field is, held
    /// between a readable minimum (the 860 pt window) and its 400 pt cap.
    private var capsuleWidth: CGFloat {
        guard windowWidth > 0 else { return 340 }
        return min(400, max(220, (windowWidth * 0.3).rounded()))
    }
}

/// Home and Radio: a 36 pt round button on the dark top bar, its glyph
/// filled and white on the page it leads to.
private struct MacTopBarRoundButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .symbolVariant(isSelected ? .fill : .none)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isSelected || isHovered ? DS.Palette.textPrimary : DS.Palette.textSubdued)
                .frame(width: 36, height: 36)
                .background(Circle().fill(isHovered ? DS.Palette.highlight : DS.Palette.elevated))
                .scaleEffect(isHovered && !reduceMotion ? 1.04 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale())
        .onHover { isHovered = $0 }
        .animation(Motion.once(reduceMotion, curve: .easeOut(duration: 0.15)), value: isHovered)
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The search capsule: magnifier, the field (or the prompt that leads to
/// it), and after a hairline the browse button that opens Explore.
private struct MacTopBarCapsule<Field: View>: View {
    let isFocused: Bool
    let isSearchPage: Bool
    let showsBrowse: Bool
    let isBrowseSelected: Bool
    let onActivate: () -> Void
    let onBrowse: () -> Void
    @ViewBuilder var field: Field

    @State private var isHovered = false
    @State private var browseHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isFocused || isSearchPage || isHovered ? DS.Palette.textPrimary : DS.Palette.textSubdued)
                .accessibilityHidden(true)
                .contentShape(.rect)
                .onTapGesture(perform: onActivate)
            field
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsBrowse {
                Rectangle()
                    .fill(DS.Palette.textMuted.opacity(0.6))
                    .frame(width: 1, height: 20)
                    .accessibilityHidden(true)
                Button(action: onBrowse) {
                    Image(systemName: "tray")
                        .symbolVariant(isBrowseSelected ? .fill : .none)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isBrowseSelected || browseHovered ? DS.Palette.textPrimary : DS.Palette.textSubdued)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(DSPressScale())
                .onHover { browseHovered = $0 }
                .help("Explore")
                .accessibilityLabel("Explore")
                .accessibilityAddTraits(isBrowseSelected ? .isSelected : [])
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, showsBrowse ? 4 : 12)
        .frame(height: 36)
        .background(
            Capsule().fill(isHovered || isFocused ? DS.Palette.highlight : DS.Palette.elevated)
        )
        .overlay(
            // The streaming app's focus ring: a white outline while typing.
            Capsule().strokeBorder(DS.Palette.textPrimary.opacity(isFocused ? 0.9 : 0), lineWidth: 1.5)
        )
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .animation(Motion.once(reduceMotion, curve: .easeOut(duration: 0.15)), value: isHovered)
        .animation(Motion.once(reduceMotion, curve: .easeOut(duration: 0.15)), value: isFocused)
    }
}

/// The main window's one search field, owned by the window rather than by
/// the Search page, so it is live on every page: focusing it goes to Search,
/// and whatever is typed is already in the field when Search arrives. The
/// Search page mirrors `query` and `source` into its own state and answers
/// `submitGeneration` (SearchView's `windowSearchSync`).
@MainActor
@Observable
final class MacWindowSearch {
    var query = ""
    var source: SearchView.SearchSource = .youtube
    /// Bumped by Return in the field.
    private(set) var submitGeneration = 0
    /// A request for the cursor (⌘F, a menu item, an intent), held until the
    /// field is on screen to take it: while the full player is up it is not.
    var wantsFocus = false
    /// Whether the field holds the cursor.
    var isFocused = false

    func submit() { submitGeneration &+= 1 }
}

extension EnvironmentValues {
    @Entry var macWindowSearch: MacWindowSearch? = nil
}

/// The main window's live field inside the capsule.
struct MacWindowSearchField: View {
    @Bindable var search: MacWindowSearch
    /// The cursor arrived in the field.
    var onFocus: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        MacTopBarSearchField(text: $search.query, focused: $focused) {
            search.submit()
            focused = false
        }
        .onChange(of: focused) { _, isFocused in
            search.isFocused = isFocused
            if isFocused { onFocus() }
        }
        .onAppear { takeFocusRequest() }
        .onChange(of: search.wantsFocus) { _, _ in takeFocusRequest() }
    }

    /// Consumed here, by the field itself, so a request made while the field
    /// is not mounted waits for it instead of being dropped.
    private func takeFocusRequest() {
        guard search.wantsFocus else { return }
        search.wantsFocus = false
        // One hop: the toolbar hosts the field in its own view, which joins
        // the window on the update after this one.
        Task { @MainActor in focused = true }
    }
}

/// The capsule's field: the text, and its clear button once there is any.
struct MacTopBarSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            TextField("Search", text: $text, prompt: Text("What do you want to play?")
                .foregroundStyle(DS.Palette.textSubdued))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(DS.Palette.textPrimary)
                .focused(focused)
                .onSubmit(onSubmit)
                .accessibilityLabel("Search")
            if !text.isEmpty {
                Button {
                    text = ""
                    focused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DS.Palette.textSubdued)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
    }
}

/// The YouTube / Library / Addons source, as a small menu pill beside the
/// capsule while Search is showing. Its own toolbar item
/// (`MacToolbarItemID.searchSource`), as the segmented switcher was.
struct MacSearchSourceMenu: View {
    @Binding var source: SearchView.SearchSource

    var body: some View {
        Menu {
            Picker("Search source", selection: $source) {
                ForEach(SearchView.SearchSource.allCases) { source in
                    Text(source.label).tag(source)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(source.label)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DS.Palette.textPrimary)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Capsule().fill(DS.Palette.elevated))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Search YouTube Music, your library or your addons")
        .accessibilityLabel("Search source")
        .accessibilityValue(Text(source.label))
    }
}

private struct WindowWidthReader: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ReaderView)?.onChange = onChange
        (nsView as? ReaderView)?.reportWidth()
    }

    private final class ReaderView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var resizeObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
            resizeObserver = window.map { observedWindow in
                NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: observedWindow, queue: .main) { [weak self] _ in
                    self?.reportWidth()
                }
            }
            reportWidth()
        }

        func reportWidth() { onChange?(window?.frame.width ?? 0) }
    }
}

/// Account and profile switching is a first-class toolbar destination on Mac,
/// matching the account control used by the other Apple shells.
private struct MacAccountToolbarButton: View {
    @Environment(AuthController.self) private var auth
    @Environment(\.macAccountSheet) private var isPresented

    @MainActor
    private static func toolbarIcon(_ image: Image) -> NSImage? {
        let renderer = ImageRenderer(content: image.resizable().scaledToFill()
            .frame(width: 24, height: 24).clipShape(Circle()))
        renderer.scale = 2
        guard let pixels = renderer.cgImage else { return nil }
        return NSImage(cgImage: pixels, size: NSSize(width: 24, height: 24))
    }

    var body: some View {
        Menu {
            Button(auth.signedIn ? "Account and Profiles" : "Sign In", systemImage: "person.crop.circle") {
                isPresented.wrappedValue = true
            }
        } label: {
            Group {
                if auth.signedIn, let photo = auth.accountPhotoUrl {
                    // AppKit can extract the original image from a Menu label,
                    // bypassing SwiftUI's frame and clip. Give it only the crop.
                    AccountPhoto(url: photo) { image in
                        if let image, let icon = Self.toolbarIcon(image) {
                            Image(nsImage: icon).renderingMode(.original)
                        } else {
                            Avatar(url: nil, name: auth.accountName ?? String(localized: "Account"), side: 24, host: .macToolbar)
                        }
                    }
                    .frame(width: 24, height: 24)
                } else if auth.signedIn, let name = auth.accountName, !name.isEmpty {
                    Avatar(url: nil, name: name, side: 24, host: .macToolbar)
                        .clipShape(Circle())
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title3)
                        .foregroundStyle(DS.Palette.textSubdued)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Circle())
        } primaryAction: {
            // One click opens the sheet, as the menu's only item does; the
            // menu itself stays for a long press.
            isPresented.wrappedValue = true
        }
        .menuIndicator(.hidden)
        .onChange(of: NetworkQuality.shared.connected) { _, connected in
            if connected { Task { await auth.refreshAccountAfterReconnect() } }
        }
        .help(auth.signedIn ? "Account and profiles" : "Sign in")
        .accessibilityLabel(auth.signedIn ? "Account and profiles" : "Sign in")
    }
}

struct MacWindowAccountToolbar: ViewModifier {
    @State private var presentsAccount = false

    func body(content: Content) -> some View {
        // The button itself is in `MacWindowControls`; this owns its sheet.
        content
            .environment(\.macAccountSheet, $presentsAccount)
            .sheet(isPresented: $presentsAccount) {
                AccountProfileSheet().frame(minWidth: 420, minHeight: 520)
            }
    }
}

// MARK: - Window geometry

/// Reports window placement when a view joins its window and when that window
/// enters or leaves full screen. Toolbar items are hosted separately, so
/// SwiftUI's own coordinate spaces cannot compare their leading edges.
struct WindowPlacementReader: NSViewRepresentable {
    var onFullScreenChange: ((Bool) -> Void)? = nil
    var onLeadingChange: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onFullScreenChange = onFullScreenChange
        view.onLeadingChange = onLeadingChange
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onFullScreenChange = onFullScreenChange
        nsView.onLeadingChange = onLeadingChange
    }

    final class ReaderView: NSView {
        var onFullScreenChange: ((Bool) -> Void)?
        var onLeadingChange: ((CGFloat) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            guard let window else { return }
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.report()
                })
            }
            report()
        }

        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        /// Read after the titlebar has laid out the new arrangement.
        private func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                self.onFullScreenChange?(window.styleMask.contains(.fullScreen))
                self.onLeadingChange?(self.convert(self.bounds, to: nil).minX)
            }
        }
    }
}

// MARK: - Settings window

/// Puts its window's toolbar in the unified style: one titlebar row holding
/// the traffic lights, the toolbar items and the title. A Settings scene opens
/// with the preferences style (a title strip over a separate toolbar row) and
/// does not take the scene-level toolbar style.
struct UnifiedTitlebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.toolbarStyle = .unified
            window.titleVisibility = .visible
        }
    }
}

// MARK: - Full screen

/// Enters or leaves full screen, and draws which: arrows pointing out to go
/// full screen, pointing in to come back.
struct MacFullScreenButton: View {
    @State private var isFullScreen = false

    var body: some View {
        Button(
            isFullScreen ? "Exit Full Screen" : "Enter Full Screen",
            systemImage: isFullScreen
                ? "arrow.down.right.and.arrow.up.left"
                : "arrow.up.left.and.arrow.down.right"
        ) {
            Self.playerWindow?.toggleFullScreen(nil)
        }
        .keyboardShortcut("f", modifiers: [.command, .control])
        .labelStyle(.iconOnly)
        .help(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
        .accessibilityLabel(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
        .onAppear {
            isFullScreen = Self.playerWindow?.styleMask.contains(.fullScreen) ?? false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
    }
}

extension MacFullScreenButton {
    /// The window the player is in: the key one, or the main one when another
    /// app is in front.
    static var playerWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }
}

// MARK: - Downloads

/// The titlebar's Downloads button. The list opens as a popover anchored to
/// the button, so a click anywhere else in the window puts it away, rather
/// than a sheet that holds the window until it is dismissed.
struct MacDownloadsButton: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        Button {
            appModel.downloadManagerPresented.toggle()
        } label: {
            Image(systemName: "arrow.down.circle")
        }
        .help("Downloads")
        .accessibilityLabel("Downloads")
        .popover(isPresented: $appModel.downloadManagerPresented, arrowEdge: .bottom) {
            DownloadManagerView()
                .frame(width: 420, height: 520)
        }
    }
}

// MARK: - Bare-key transport

/// Space plays and pauses, ← and → step the queue — for the whole window, from
/// wherever the listener is.
///
/// Keep these out of menu key equivalents, which take precedence over text
/// editing. Also check the native field editor: toolbar text input can still
/// reach this handler while SwiftUI's content focus is catching up.
struct MacTransportKeys: ViewModifier {
    let controller: PlaybackController

    func body(content: Content) -> some View {
        content
            .background { MacSpaceKey(controller: controller) }
            .onKeyPress(.leftArrow, phases: .down) { press in
                guard MacKeyboardInput.isBare(press.modifiers), !MacKeyboardInput.arrowsBelongElsewhere else { return .ignored }
                controller.previous()
                return .handled
            }
            .onKeyPress(.rightArrow, phases: .down) { press in
                guard MacKeyboardInput.isBare(press.modifiers), !MacKeyboardInput.arrowsBelongElsewhere else { return .ignored }
                controller.next()
                return .handled
            }
    }
}

/// Intercept Space before the focused row, scroll view or button consumes it.
/// Also ← and → while nothing in the window has focus, as right after launch:
/// SwiftUI gives `onKeyPress` no key then.
private struct MacSpaceKey: NSViewRepresentable {
    let controller: PlaybackController

    final class Host: NSView {
        var monitor: Any?
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak host, weak controller] event in
            if event.keyCode == 123 || event.keyCode == 124 {
                guard let window = host?.window, window.isKeyWindow, event.window === window,
                      window.firstResponder === window, !event.isARepeat,
                      event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                      !MacKeyboardInput.arrowsBelongElsewhere, let controller else { return event }
                if event.keyCode == 123 { controller.previous() } else { controller.next() }
                return nil
            }
            guard event.keyCode == 49, let window = host?.window, window.isKeyWindow,
                  event.window === window, window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .option, .control, .shift, .function]).isEmpty,
                  !MacKeyboardInput.isEditingText, let controller else { return event }
            if !event.isARepeat { controller.togglePlayPause() }
            return nil
        }
        return host
    }

    func updateNSView(_ host: Host, context: Context) {}

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        if let monitor = host.monitor { NSEvent.removeMonitor(monitor) }
        host.monitor = nil
    }
}

// MARK: - Inspector

/// What the inspector shows: the same panes the player uses, so a permanent
/// queue panel and the player's queue column can never disagree.
/// The page with the lyrics / queue panel beside it, which slides in from the
/// trailing edge. The selection is a binding read here, in this view's own
/// body, so every change of it re-lays this out.
struct MacInspectorColumns<Page: View>: View {
    var leadingGap: Bool
    @ViewBuilder var page: Page

    var body: some View {
        // The panel itself lives outside the split view (`MacInspectorSide`),
        // where RootView's own state drives it. Inside the detail column the
        // selection was not re-read reliably, so on playlist pages the button
        // went green and no panel came.
        page
            .frame(minWidth: 0, maxWidth: .infinity)
            .clipped()
            .dsPanel()
            .focusSection()
            .padding(.trailing, DS.Metrics.panelGap)
            .padding(.leading, leadingGap ? DS.Metrics.panelGap : 0)
            .padding(.top, DS.Metrics.panelGap)
    }
}

/// Lyrics or the queue, in a fixed column to the right of the whole split
/// view, sliding in from the trailing edge.
struct MacInspectorSide<Content: View>: View {
    let selection: MacInspectorKind?
    var reduceMotion: Bool
    @ViewBuilder var content: Content

    static var panelWidth: CGFloat { 340 }

    var body: some View {
        HStack(spacing: 0) {
            content
            if let kind = selection {
                MacInspectorPane(kind: kind)
                    .frame(width: Self.panelWidth)
                    .dsPanel()
                    .focusSection()
                    .padding(.trailing, DS.Metrics.panelGap)
                    .padding(.top, DS.Metrics.panelGap)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(DS.Palette.canvas.ignoresSafeArea())
        .animation(Motion.once(reduceMotion, curve: .easeInOut(duration: 0.2)), value: selection)
    }
}

struct MacInspectorPane: View {
    let kind: MacInspectorKind
    @Environment(PlaybackController.self) private var controller
    @State private var isFullScreen = false
    @State private var queueArtworkSide: CGFloat = 144

    var body: some View {
        Group {
            switch kind {
            case .lyrics:
                MacLyricsInspector()
            case .queue:
                UpNextPane(expandedArtworkSide: isFullScreen ? nil : queueArtworkSide)
                    .background {
                        WindowPlacementReader(onFullScreenChange: { isFullScreen = $0 })
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        // Leave more room for upcoming rows on shorter windows.
                        // Discrete sizes also avoid fetching new covers continuously during resize.
                        switch geometry.size.height {
                        case ..<560: 144
                        case ..<700: 192
                        default: 232
                        }
                    } action: { queueArtworkSide = $0 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // The panes are drawn for the player's dark backdrop and its white
            // text. Fill the whole panel and keep an opaque underlay: the
            // mesh's transparent pixels must never reveal the library below it.
            // The queue sits on the plain dark panel, as the streaming apps'
            // side panel does; lyrics keep the artwork-coloured wash.
            ZStack {
                Color(hex: 0x121212)
                if kind == .lyrics {
                    MeshBackdrop(
                        seed: controller.current?.id.hashValue ?? 0,
                        artwork: controller.current?.artworkData
                    )
                }
            }
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Lyrics in the inspector, on the same clock the player uses.
///
/// The pane is handed the controller's clock and never owns one of its own,
/// exactly as the player's lyrics are.
private struct MacLyricsInspector: View {
    @Environment(PlaybackController.self) private var controller
    @State private var offsetMs = LyricsOffsetBridge.offsetMs()
    @State private var showProviderPicker = false

    var body: some View {
        LyricsPane(
                lines: controller.displayedLyrics,
                originalLines: controller.lyrics,
                loading: controller.lyricsLoading,
                clock: LyricsClock(playing: controller.isPlaying) { [controller] in
                    controller.livePosition(at: $0)
                },
                fontSize: 24,
                hasTrack: controller.current != nil,
                sourceLabel: controller.lyricsSourceLabel,
                onChooseSource: { showProviderPicker = true },
                onSeek: { controller.seek(to: $0) },
                translator: controller.lyricsTranslator,
                trackId: controller.current?.id ?? "",
                offsetMs: offsetMs,
                trackTitle: controller.current?.title ?? "",
                trackArtist: controller.current?.artist ?? "",
                artworkData: controller.current?.artworkData,
                artworkUrl: controller.current?.thumbnailUrl
            )
        .onReceive(NotificationCenter.default.publisher(for: .lyricsOffsetChanged)) { _ in
            offsetMs = LyricsOffsetBridge.offsetMs()
        }
        .sheet(isPresented: $showProviderPicker) {
            LyricsProviderSheet()
        }
    }
}

#endif
