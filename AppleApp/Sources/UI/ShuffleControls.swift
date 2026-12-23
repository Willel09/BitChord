import SwiftUI

extension PlaybackController {
    var shuffleSymbol: String { "shuffle" }
    var shuffleLabel: String { shuffleEnabled ? "Shuffle on" : "Shuffle off" }
    var smartShuffleLabel: String { smartShuffleEnabled ? "Smart Shuffle on" : "Smart Shuffle off" }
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
