import AppIntents
import Foundation

/// Transport command from the widget, Lock Screen and Control Center.
/// Commands: "play" / "pause" (idempotent, sent by views that show state),
/// "toggle", "next", "previous".
///
/// `AudioPlaybackIntent` makes the system run `perform()` in the app process
/// (launching it in the background if needed). In the app target `perform()`
/// resolves `AppServices.shared` directly (no view launch needed) and awaits
/// the command. Limitation: a cold background launch still depends on the
/// session being restorable by the controller; with an empty queue the command
/// is rejected. The widget-extension build only writes the legacy
/// `widget.command` key, which the app's poller consumes.
struct WidgetTransportIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "BitChord Transport"
    static var isDiscoverable = false

    @Parameter(title: "Command")
    var command: String

    init() { command = "toggle" }
    init(command: String) { self.command = command }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        BitChordAppGroup.defaults?.set(command, forKey: "widget.command")
        #else
        await AppServices.shared.runTransport(command)
        #endif
        return .result()
    }
}

/// Control Center / Lock Screen play-pause toggle. `value` is the requested
/// playing state; it maps onto the idempotent "play" / "pause" commands so a
/// stale control can never invert the real state.
struct PlayPauseToggleIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or Pause BitChord"
    static var isDiscoverable = false

    @Parameter(title: "Playing")
    var value: Bool

    init() { value = false }

    @MainActor
    func perform() async throws -> some IntentResult {
        let command = value ? "play" : "pause"
        #if WIDGET_EXTENSION
        BitChordAppGroup.defaults?.set(command, forKey: "widget.command")
        #else
        await AppServices.shared.runTransport(command)
        #endif
        return .result()
    }
}
