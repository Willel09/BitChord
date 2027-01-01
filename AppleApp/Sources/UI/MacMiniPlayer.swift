#if os(macOS)
import SwiftUI
import AppKit
import BitChordShared

/// The Mac's small players: a floating Mini Player window (⌥⌘M, as in Music)
/// and the same controls in a menu bar extra. Both are the ordinary transport
/// on the shared controller, so they stay in step with the main window, the
/// Now Playing widget and the media keys without any state of their own.
struct MiniPlayerView: View {
    @Environment(\.windowOnScreen) private var onScreen
    @State private var scrubbing = false
    @State private var scrubPosition: Double?
    /// The menu bar version is narrower and has no window chrome to sit in.
    var compact = false
    @AppStorage(MacAppDelegate.closeToTrayKey) private var closeToTray = true
    @Environment(PlaybackController.self) private var controller
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                artwork
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(controller.current?.title ?? String(localized: "Not Playing"))
                            .scaledFont(size: 14, weight: .semibold)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .lineLimit(1)
                        if controller.current?.isExplicit == true {
                            ExplicitMark(color: DS.Palette.textSubdued, size: 12)
                        }
                    }
                    if let track = controller.current {
                        ArtistCreditText(
                            credit: track.artist, artistId: track.artistId,
                            color: DS.Palette.textSubdued
                        )
                        .scaledFont(size: 12)
                    } else {
                        Text("Pick something to play")
                            .scaledFont(size: 12)
                            .foregroundStyle(DS.Palette.textSubdued)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if controller.current != nil {
                    Button { controller.toggleLike() } label: {
                        Image(systemName: controller.isLiked ? "star.fill" : "star")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(controller.isLiked ? DS.Palette.accent : DS.Palette.textSubdued)
                            .frame(width: 32, height: 32)
                            .contentShape(.rect)
                    }
                    .buttonStyle(DSPressScale())
                    .help(controller.isLiked ? "Remove from Liked" : "Like")
                    .accessibilityLabel(controller.isLiked ? "Remove from Liked" : "Like")
                }
            }
            if compact {
                // N2: the line being sung, under the title. The menu bar is where
                // somebody glances at the app rather than opening it, and a title
                // without the words is the one thing they came to the menu bar for
                // and did not get. On the lyrics pane's clock, so the offset moves
                // this line with everything else.
                if onScreen {
                    if let line = CurrentLyricLine.line(
                        in: controller.displayedLyrics,
                        at: controller.position,
                        offsetMs: LyricsOffsetBridge.offsetMs()
                    ) {
                        Text(line)
                            .scaledFont(size: 12)
                            .italic()
                            .foregroundStyle(DS.Palette.textSubdued)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("Now singing: \(line)")
                    }
                }
            }
            progress
            HStack(spacing: compact ? 6 : 12) {
                miniMode(.shuffle)
                transportButton("backward.fill", help: String(localized: "Previous"), enabled: controller.canPlayPrevious) { controller.previous() }
                playPauseButton
                transportButton("forward.fill", help: String(localized: "Next"), enabled: controller.canPlayNext) { controller.next() }
                miniMode(.repeatMode)
            }
            .frame(maxWidth: .infinity)
            if compact {
                Rectangle()
                    .fill(DS.Palette.divider)
                    .frame(height: 1)
                HStack {
                    Button {
                        NSApp.activate()
                        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
                    } label: {
                        Text("Open BitChord").frame(minHeight: 32).contentShape(.rect)
                    }
                    Spacer()
                    Button { openWindow(id: MiniPlayerWindow.id) } label: {
                        Text("Mini Player").frame(minHeight: 32).contentShape(.rect)
                    }
                }
                .buttonStyle(.borderless)
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(DS.Palette.textSubdued)
                Menu {
                    Toggle("Keep BitChord open when windows close", isOn: $closeToTray)
                } label: {
                    Label("Window Behavior", systemImage: "macwindow")
                }
                .menuStyle(.borderlessButton)
                .frame(minHeight: 32)
                .contentShape(.rect)
                .foregroundStyle(DS.Palette.textSubdued)
            }
        }
        .padding(16)
        .frame(width: compact ? 300 : 340)
        // The streaming app's dark surface, whichever window hosts it.
        .background(DS.Palette.surface.ignoresSafeArea())
        .tint(DS.Palette.accent)
    }

    /// Play / pause as the now-playing bar draws it: a white disc with a black
    /// glyph.
    private var playPauseButton: some View {
        let showsPause = controller.isPlaying || controller.isBuffering
        return Button {
            controller.togglePlayPause()
        } label: {
            Image(systemName: showsPause ? "pause.fill" : "play.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DS.Palette.canvas)
                .offset(x: showsPause ? 0 : 1)
                .frame(width: 40, height: 40)
                .background(Circle().fill(DS.Palette.textPrimary))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressScale())
        .disabled(controller.current == nil && controller.queue.isEmpty)
        .help(showsPause ? "Pause" : "Play")
        .accessibilityLabel(showsPause ? "Pause" : "Play")
    }

    /// The artwork opens the full player in the main window.
    private var artwork: some View {
        Button {
            NSApp.activate()
            appModel.nowPlayingPresented = true
        } label: {
            artworkImage
        }
        .buttonStyle(DSPressScale())
        .disabled(controller.current == nil)
        .help("Open Now Playing")
        .accessibilityLabel("Open Now Playing")
    }

    private var artworkImage: some View {
        Group {
            if controller.current != nil {
                VideoSurface(cornerRadius: DS.Metrics.artRadius) {
                    ArtworkView(entry: controller.current, side: 56)
                }
                .id(controller.current?.id)
            } else {
                RoundedRectangle(cornerRadius: DS.Metrics.artRadius, style: .continuous)
                    .fill(DS.Palette.highlight)
                    .overlay { Image(systemName: "music.note").foregroundStyle(DS.Palette.textSubdued) }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(.rect(cornerRadius: DS.Metrics.artRadius, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
        .contentShape(.rect)
    }

    private var progress: some View {
        let duration = max(controller.duration, 0)
        let position = onScreen ? controller.position : 0
        return VStack(spacing: 2) {
            // Seeks once on release: a seek per drag tick flushed and
            // refilled the decoder dozens of times a second. Keyboard and
            // VoiceOver steps (no drag) still seek straight away.
            Slider(
                value: Binding(
                    get: { scrubPosition ?? min(position, duration) },
                    set: { value in
                        if scrubbing { scrubPosition = value } else { controller.seek(to: value) }
                    }
                ),
                in: 0...max(duration, 1),
                onEditingChanged: { editing in
                    scrubbing = editing
                    if !editing, let target = scrubPosition { controller.seek(to: target) }
                    if !editing { scrubPosition = nil }
                }
            )
            .controlSize(.regular)
            .frame(minHeight: 32)
            .contentShape(.rect)
            .tint(DS.Palette.accent)
            .disabled(duration <= 0)
            .accessibilityLabel("Playback position")
            HStack {
                Text(Self.clock(position))
                Spacer()
                Text("-" + Self.clock(max(0, duration - position)))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(DS.Palette.textSubdued)
        }
    }

    private func transportButton(_ symbol: String, help: String, size: CGFloat = 17, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .scaledFont(size: size, weight: .semibold)
                .foregroundStyle(DS.Palette.textSubdued)
                .frame(width: 36, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(DSPressScale())
        .disabled(!enabled || (controller.current == nil && controller.queue.isEmpty))
        .help(help)
        .accessibilityLabel(help)
    }

    /// Shuffle or Repeat in the mini player's glyph style.
    private func miniMode(_ kind: PlaybackModeKind) -> some View {
        PlaybackModeButton(kind: kind) { active, symbol in
            Image(systemName: symbol)
                .scaledFont(size: 13, weight: .semibold)
                .foregroundStyle(active ? DS.Palette.accent : DS.Palette.textSubdued)
                .frame(width: 28, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(DSPressScale())
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum MiniPlayerWindow {
    static let id = "mini-player"
}

/// Window ▸ Mini Player, ⌥⌘M — Music's binding for the same thing.
struct MiniPlayerCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Mini Player") { openWindow(id: MiniPlayerWindow.id) }
                .keyboardShortcut("m", modifiers: [.command, .option])
        }
    }
}

/// The Dock icon's menu: transport, as every Mac player has it.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var controller: PlaybackController?

    /// No dot in the key: `@AppStorage` would report a change on every pass.
    static let closeToTrayKey = "mac_close_to_tray"

    /// Closing the last document-style window leaves the app resident when
    /// close-to-tray is enabled, and honors the separate stop-music preference.
    @MainActor
    /// Quitting skips any listening-history write still waiting on its
    /// interval; land the newest state before the process goes.
    func applicationWillTerminate(_ notification: Notification) {
        Self.controller?.sessionWriter.flush(wait: true)
        ListeningStore.shared.flushNow(waitUntilWritten: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return !(UserDefaults.standard.object(forKey: Self.closeToTrayKey) as? Bool ?? true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Carry over the choice saved under the old, dotted key.
        if let old = UserDefaults.standard.object(forKey: "mac.closeToTray") {
            UserDefaults.standard.set(old, forKey: Self.closeToTrayKey)
            UserDefaults.standard.removeObject(forKey: "mac.closeToTray")
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(mainWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    @MainActor @objc private func mainWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window.canBecomeMain,
              !(window.identifier?.rawValue.contains(MiniPlayerWindow.id) ?? false),
              !window.title.localizedCaseInsensitiveContains(String(localized: "Settings")),
              PlatformSettings.shared.getBoolean(key: "stop_music_on_close", default: false),
              let controller = Self.controller,
              controller.isPlaying || controller.isBuffering else { return }
        controller.pausePlayback(releaseAudioSession: true)
    }

    /// A Dock click restores a main window, including when only the mini-player
    /// or a status-item window is visible.
    @MainActor
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let window = sender.windows.first(where: {
            $0.canBecomeMain
                && !($0.identifier?.rawValue.contains(MiniPlayerWindow.id) ?? false)
                && !$0.title.localizedCaseInsensitiveContains(String(localized: "Settings"))
        }) else { return true }
        sender.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        return false
    }

    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let controller = Self.controller else { return nil }
        let menu = NSMenu()
        if let current = controller.current {
            let title = NSMenuItem(title: "\(current.title) — \(current.artist.shownArtist)", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            menu.addItem(.separator())
        }
        menu.addItem(DockAction(controller.isPlaying ? String(localized: "Pause") : String(localized: "Play")) { controller.togglePlayPause() })
        menu.addItem(DockAction(String(localized: "Next")) { controller.next() })
        menu.addItem(DockAction(String(localized: "Previous")) { controller.previous() })
        return menu
    }
}

/// A menu item that runs a closure, so the Dock menu needs no selector plumbing.
private final class DockAction: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() {
        MainActor.assumeIsolated { run() }
    }
}
#endif
