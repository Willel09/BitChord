import SwiftUI

extension PlaybackController {
    var shuffleSymbol: String { smartShuffleEnabled ? "sparkles" : "shuffle" }
    var shuffleLabel: String {
        smartShuffleEnabled ? "Smart Shuffle" : (shuffleEnabled ? "Shuffle on" : "Shuffle off")
    }
}

struct SmartShuffleToggle: View {
    let controller: PlaybackController

    var body: some View {
        Toggle(isOn: Binding(
            get: { controller.smartShuffleEnabled },
            set: { controller.setShuffle(enabled: $0, smart: $0) }
        )) {
            Label("Smart Shuffle", systemImage: "sparkles")
        }
    }
}

struct SmartShuffleMark: View {
    var body: some View {
        Image(systemName: "sparkles")
            .foregroundStyle(DS.Palette.accent)
            .accessibilityLabel("Smart Shuffle recommendation")
    }
}
