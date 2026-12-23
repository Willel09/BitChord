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
        let entry = snapshot(family: context.family)
        // The widget gallery shows sample content rather than the empty state.
        completion(context.isPreview && !entry.hasSession ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MediaWidgetEntry>) -> Void) {
        // Single entry: freshness is push-driven by WidgetStatePublisher's
        // reloadTimelines, never polled (spec §9). Progress animates by itself
        // via ProgressView(timerInterval:).
        completion(Timeline(entries: [snapshot(family: context.family)], policy: .never))
    }

    private func snapshot(family: WidgetFamily) -> MediaWidgetEntry {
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
            artwork: !wantsArt ? nil : defaults.string(forKey: WidgetKeys.artworkPath)
                .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) },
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
