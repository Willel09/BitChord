import SwiftUI

extension PlaybackController {
    var shuffleSymbol: String { "shuffle" }
    // Localized here: these Strings go to String-taking APIs (Label, help,
    // accessibility labels) that show them verbatim.
    var shuffleLabel: String { shuffleEnabled ? String(localized: "Shuffle on") : String(localized: "Shuffle off") }
    var smartShuffleLabel: String {
        smartShuffleEnabled ? String(localized: "Smart Shuffle on") : String(localized: "Smart Shuffle off")
    }
}

struct SmartShuffleToggle: View {
    let controller: PlaybackController

    var body: some View {
        Toggle(isOn: Binding(
            get: { controller.smartShuffleEnabled },
            set: { controller.setShuffle(enabled: controller.shuffleEnabled, smart: $0) }
        )) {
            Label("Smart Shuffle", systemImage: "sparkles")
        }
    }
}

/// Marks a song Smart Shuffle added.
struct SmartShuffleMark: View {
    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(DS.Palette.accent)
            .help("Added by Smart Shuffle")
            .accessibilityLabel("Smart Shuffle recommendation")
    }
}
