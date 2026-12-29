import SwiftUI

/// The one Shuffle button's three positions.
enum ShuffleState: CaseIterable {
    case off, shuffle, smart

    var next: ShuffleState {
        switch self {
        case .off: .shuffle
        case .shuffle: .smart
        case .smart: .off
        }
    }
}

extension PlaybackController {
    var shuffleState: ShuffleState {
        smartShuffleEnabled ? .smart : shuffleEnabled ? .shuffle : .off
    }

    func setShuffleState(_ state: ShuffleState) {
        setShuffle(enabled: state != .off, smart: state == .smart)
    }

    /// Off → Shuffle → Smart Shuffle → Off.
    func cycleShuffle() {
        LoadingMonitor.shared.noteAction(#function)
        setShuffleState(shuffleState.next)
    }

    var shuffleSymbol: String { "shuffle" }
    // Localized here: these Strings go to String-taking APIs (Label, help,
    // accessibility labels) that show them verbatim.
    var shuffleLabel: String {
        switch shuffleState {
        case .off: String(localized: "Shuffle off")
        case .shuffle: String(localized: "Shuffle on")
        case .smart: String(localized: "Smart Shuffle on")
        }
    }
}

/// The Shuffle button as a menu row: names the state, picking it moves on.
struct ShuffleMenuButton: View {
    let controller: PlaybackController

    var body: some View {
        Button(controller.shuffleLabel, systemImage: controller.shuffleState == .smart ? "sparkles" : "shuffle") {
            controller.cycleShuffle()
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

/// Add (to the playing playlist when it is the listener's own, else keep it
/// in the queue) and Remove for a Smart Shuffle row, like the + and − beside
/// suggestions in streaming apps. The menu says why the song is there.
struct SmartSuggestionActions: View {
    let entry: QueueEntry
    var compact = false
    @Environment(PlaybackController.self) private var controller
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        let side: CGFloat = compact ? 36 : 44
        HStack(spacing: 0) {
            Button {
                add()
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: compact ? 17 : 19, weight: .regular))
                    .frame(width: side, height: side)
                    .contentShape(.rect)
            }
            .help(addTitle)
            .accessibilityLabel(addTitle)
            Button {
                controller.dismissSmartSuggestion(id: entry.id)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: compact ? 17 : 19, weight: .regular))
                    .frame(width: side, height: side)
                    .contentShape(.rect)
            }
            .help("Remove suggestion")
            .accessibilityLabel("Remove suggestion")
        }
        .buttonStyle(.plain)
        .foregroundStyle(DS.Palette.textSubdued)
        .accessibilityHint(controller.smartSuggestionReason(entry) ?? "")
    }

    private var addTitle: String {
        controller.ownedContextPlaylistID != nil
            ? String(localized: "Add to this playlist")
            : String(localized: "Keep in queue")
    }

    private func add() {
        guard let playlist = controller.ownedContextPlaylistID else {
            controller.keepSmartSuggestion(id: entry.id)
            toast.queueNotice(String(localized: "Kept in your queue"))
            return
        }
        let title = entry.title
        Task {
            if let error = await controller.addSmartSuggestion(id: entry.id, toPlaylist: playlist) {
                toast.show(error, kind: .failure)
            } else {
                toast.show(String(localized: "Added “\(title)” to this playlist"))
            }
        }
    }
}

/// Menu rows for a Smart Shuffle row: the reason, Keep, Add, Remove.
struct SmartSuggestionMenuItems: View {
    let entry: QueueEntry
    @Environment(PlaybackController.self) private var controller
    @Environment(ToastCenter.self) private var toast

    var body: some View {
        if entry.smartSuggestion == true {
            Section(controller.smartSuggestionReason(entry) ?? "") {
                if let playlist = controller.ownedContextPlaylistID {
                    Button("Add to this playlist", systemImage: "plus.circle") {
                        let title = entry.title
                        Task {
                            if let error = await controller.addSmartSuggestion(id: entry.id, toPlaylist: playlist) {
                                toast.show(error, kind: .failure)
                            } else {
                                toast.show(String(localized: "Added “\(title)” to this playlist"))
                            }
                        }
                    }
                }
                Button("Keep in queue", systemImage: "pin") {
                    controller.keepSmartSuggestion(id: entry.id)
                }
                Button("Remove suggestion", systemImage: "minus.circle") {
                    controller.dismissSmartSuggestion(id: entry.id)
                }
            }
        }
    }
}
