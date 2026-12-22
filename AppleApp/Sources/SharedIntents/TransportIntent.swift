import AppIntents
import Foundation

/// Hook the app installs (AppServices) so the intent can drive the real
/// playback controller. Unused in the widget extension process, where the
/// system runs `AudioPlaybackIntent`s inside the app instead.
@MainActor
enum TransportIntentRouter {
    static var handler: ((String) -> Void)?
}

/// Transport command from the widget, Lock Screen and Control Center.
/// `AudioPlaybackIntent` makes the system run `perform()` in the app process
/// (launching it in the background if needed), so playback changes even while
/// the app is suspended. The legacy `widget.command` key stays as a fallback
/// for when the app side has not installed its handler yet.
struct WidgetTransportIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "BitChord Transport"
    static var isDiscoverable = false

    @Parameter(title: "Command")
    var command: String

    init() { command = "toggle" }
    init(command: String) { self.command = command }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let handler = TransportIntentRouter.handler {
            handler(command)
        } else {
            UserDefaults(suiteName: "group.app.bitchord.BitChord")?.set(command, forKey: "widget.command")
        }
        return .result()
    }
}
