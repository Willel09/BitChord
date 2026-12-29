import Foundation
import SwiftUI
import WidgetKit
import AppIntents

// The §9 widget, snapshot-driven per the parity contract: prev/next
// availability dimmed not removed, dark gradient placeholder when there is no
// art, single-entry timeline pushed by WidgetStatePublisher. The extension
// never links native-core and never touches the network. Tapping opens the
// player (deep link §9). Views live in WidgetViews.swift.

struct MediaWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> MediaWidgetEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (MediaWidgetEntry) -> Void) {
        let entry = snapshot(family: context.family, displaySize: context.displaySize)
        // The widget gallery shows sample content rather than the empty state.
        completion(context.isPreview && !entry.hasSession ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MediaWidgetEntry>) -> Void) {
        // Single entry: freshness is push-driven by WidgetStatePublisher's
        // reloadTimelines, never polled (spec §9). Progress animates by itself
        // via ProgressView(timerInterval:).
        completion(Timeline(entries: [snapshot(family: context.family, displaySize: context.displaySize)], policy: .never))
    }

    private func snapshot(family: WidgetFamily, displaySize: CGSize) -> MediaWidgetEntry {
        #if os(iOS)
        let wantsArt = ![.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(family)
        #else
        let wantsArt = true
        #endif
        guard let defaults = BitChordAppGroup.defaults,
              let title = defaults.string(forKey: WidgetKeys.title) else {
            return .empty
        }
        let positionAt = defaults.double(forKey: WidgetKeys.positionAt)
        return MediaWidgetEntry(
            date: .now,
            title: title,
            artist: defaults.string(forKey: WidgetKeys.artist) ?? "",
            playing: defaults.bool(forKey: WidgetKeys.playing),
            canNext: defaults.bool(forKey: WidgetKeys.canNext),
            canPrevious: defaults.bool(forKey: WidgetKeys.canPrevious),
            artwork: wantsArt ? WidgetArtworkReader.cover(defaults: defaults, displaySize: displaySize) : nil,
            hasSession: true,
            isExplicit: defaults.bool(forKey: WidgetKeys.explicit),
            tintRGB: defaults.object(forKey: WidgetKeys.tintRGB) as? Int,
            position: defaults.double(forKey: WidgetKeys.position),
            positionAt: positionAt > 0 ? Date(timeIntervalSince1970: positionAt) : .now,
            duration: defaults.double(forKey: WidgetKeys.duration),
            upNextTitle: defaults.string(forKey: WidgetKeys.upNextTitle),
            upNextArtist: defaults.string(forKey: WidgetKeys.upNextArtist)
        )
    }
}

/// Reads the published cover for a widget of `displaySize`: from the
/// container by file name (absolute path as fallback), downscaled to stay
/// inside WidgetKit's per-widget image budget. Problems are left in the
/// group defaults for the app's diagnostics log.
enum WidgetArtworkReader {
    static func cover(defaults: WidgetDefaults, displaySize: CGSize) -> Data? {
        let candidates = [
            defaults.string(forKey: WidgetKeys.artworkFile).flatMap(WidgetArtworkFiles.url),
            defaults.string(forKey: WidgetKeys.artworkPath).map { URL(fileURLWithPath: $0) },
        ].compactMap { $0 }
        guard !candidates.isEmpty else { return nil }
        return load(candidates, maxEdge: maxEdge(for: displaySize), defaults: defaults)
    }

    static func load(_ urls: [URL], maxEdge: Int, defaults: WidgetDefaults?) -> Data? {
        var problem: String?
        for url in urls {
            do {
                let raw = try Data(contentsOf: url)
                if let small = WidgetArtworkFiles.jpeg(raw, maxEdge: maxEdge) { return small }
                problem = "undecodable \(url.lastPathComponent) (\(raw.count) bytes)"
            } catch {
                problem = "\(url.lastPathComponent): \((error as NSError).domain) \((error as NSError).code)"
            }
        }
        if let problem { defaults?.set(problem, forKey: WidgetKeys.artworkReadError) }
        return nil
    }

    /// Longest edge in pixels: about the widget's shorter side, capped so the
    /// image area stays well under the widget's own pixel area.
    static func maxEdge(for size: CGSize) -> Int {
        #if os(iOS)
        let scale = 3.0
        #else
        let scale = 2.0
        #endif
        let side = min(size.width, size.height)
        guard side > 0 else { return 400 }
        return min(480, Int(side * scale * 0.9))
    }
}

struct BitChordMediaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BitChordMediaWidget", provider: MediaWidgetProvider()) { entry in
            MediaWidgetView(entry: entry)
        }
        .configurationDisplayName("BitChord")
        .description("Now playing, with playback controls. Tap to open the player.")
        // systemSmall ~= upstream square, systemMedium ~= upstream wide (spec §9).
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

@main
struct BitChordWidgetBundle: WidgetBundle {
    var body: some Widget {
        BitChordMediaWidget()
        BitChordShortcutsWidget()
        #if os(iOS)
        BitChordPlayPauseControl()
        BitChordNextTrackControl()
        #endif
    }
}

#if os(iOS)
/// Reads the published playing state for the Control Center toggle.
struct PlayingStateProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        BitChordAppGroup.defaults?.bool(forKey: WidgetKeys.playing) ?? false
    }
}

/// iOS 18 Control Center / Lock Screen play-pause toggle; the app reloads it
/// on every published state change.
struct BitChordPlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BitChordPlayPauseControl", provider: PlayingStateProvider()) { isPlaying in
            ControlWidgetToggle("BitChord", isOn: isPlaying, action: PlayPauseToggleIntent()) { on in
                Label(on ? "Playing" : "Paused", systemImage: on ? "pause.fill" : "play.fill")
            }
            .tint(Color(rgb: 0x1ED760))
        }
        .displayName("BitChord Play/Pause")
        .description("Play or pause BitChord.")
    }
}

struct BitChordNextTrackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BitChordNextTrackControl") {
            ControlWidgetButton(action: WidgetTransportIntent(command: "next")) {
                Label("Next Track", systemImage: "forward.fill")
            }
        }
        .displayName("BitChord Next Track")
        .description("Skip to the next track in BitChord.")
    }
}
#endif
