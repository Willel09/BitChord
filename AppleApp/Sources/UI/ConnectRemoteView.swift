import SwiftUI

/// The remote control for the connected device: cover, playhead, transport,
/// volume and its queue. A TV's queue can also be edited.
///
/// The playhead counts on by itself from the last update, and only while music
/// plays and this view is on screen.
struct ConnectRemoteView: View {
    @Environment(PlaybackController.self) private var controller
    /// Where the finger holds a slider, until it lets go.
    @State private var seeking: Double?
    @State private var volume: Double?

    private var manager: ConnectManager { .shared }

    var body: some View {
        List {
            if let device = manager.connectedDevice, let state = manager.remoteState, let track = state.track {
                Section {
                    VStack(spacing: 16) {
                        header(track)
                        playhead(state)
                        transport(state)
                        volumeSlider(state)
                        Button("Play Here") { manager.takeBackPlayback(controller: controller) }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } footer: {
                    if let error = manager.lastError, !error.isEmpty { Text(error) }
                }
                .listRowSeparator(.hidden)
                queueSection(editable: device.isTV)
            } else {
                ContentUnavailableView("Nothing Playing", systemImage: "tv",
                                       description: Text("Pick a song to play it on the connected device."))
            }
        }
        #if os(iOS)
        .scrollContentBackground(.hidden)
        .background(DS.Palette.elevated)
        #endif
        .tint(DS.Palette.accent)
        .navigationTitle(manager.connectedDevice?.name ?? String(localized: "Connect"))
    }

    private func header(_ track: ConnectTrack) -> some View {
        VStack(spacing: 8) {
            ArtworkView(url: track.thumbnail, data: nil, side: 180)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius))
                .accessibilityHidden(true)
            Text(track.title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let artist = track.artist, !artist.isEmpty {
                Text(artist.shownArtist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(2)
    }

    // MARK: Playhead

    @ViewBuilder
    private func playhead(_ state: ConnectState) -> some View {
        if state.playing, state.buffering != true, seeking == nil {
            TimelineView(.periodic(from: manager.remoteStateAt, by: 1)) { context in
                slider(at: Double(manager.remotePositionMs(at: context.date)), of: state)
            }
        } else {
            slider(at: seeking ?? Double(manager.remotePositionMs()), of: state)
        }
    }

    private func slider(at position: Double, of state: ConnectState) -> some View {
        let length = Double(max(state.durationMs, 1))
        return VStack(spacing: 2) {
            Slider(value: Binding(get: { min(position, length) }, set: { seeking = $0 }), in: 0...length) { editing in
                guard !editing, let target = seeking else { return }
                manager.sendControl(.seek, positionMs: Int(target))
                Task {
                    // Until the peer answers, its last update is the old place.
                    try? await Task.sleep(for: .milliseconds(600))
                    seeking = nil
                }
            }
            .disabled(state.durationMs <= 0)
            .accessibilityLabel("Position")
            .accessibilityValue(Self.time(position))
            HStack {
                Text(Self.time(position))
                Spacer()
                Text(Self.time(Double(state.durationMs)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    static func time(_ ms: Double) -> String {
        let seconds = Int(max(ms, 0) / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Transport

    private func transport(_ state: ConnectState) -> some View {
        HStack(spacing: 20) {
            button("shuffle", "Shuffle", size: 18, on: state.shuffle) {
                manager.sendControl(.shuffle, shuffle: !state.shuffle)
            }
            button("backward.fill", "Previous", size: 24) { manager.sendControl(.previous) }
            button(state.playing ? "pause.circle.fill" : "play.circle.fill", state.playing ? "Pause" : "Play", size: 48) {
                manager.sendControl(state.playing ? .pause : .play)
            }
            button("forward.fill", "Next", size: 24) { manager.sendControl(.next) }
            button(state.repeatMode == .one ? "repeat.1" : "repeat", "Repeat", size: 18, on: state.repeatMode != .off) {
                let next: ConnectRepeat = switch state.repeatMode {
                case .off: .all
                case .all: .one
                case .one: .off
                }
                manager.sendControl(.repeatMode, repeatMode: next)
            }
        }
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, size: CGFloat, on: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(on ? DS.Palette.accent : .primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(label)
    }

    private func volumeSlider(_ state: ConnectState) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").accessibilityHidden(true)
            Slider(value: Binding(
                get: { volume ?? state.volume },
                set: { volume = $0; manager.setRemoteVolume($0) }
            ), in: 0...1) { editing in
                guard !editing else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(800))
                    volume = nil
                }
            }
            .accessibilityLabel("Volume")
            Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Queue

    private struct Row: Identifiable {
        let id: String
        /// Its place in the list the peer sent.
        let index: Int
        let track: ConnectTrack
    }

    /// What comes after the current song. A song can be queued twice, so the
    /// row's id also counts which one it is.
    private var upcoming: [Row] {
        guard let queue = manager.remoteQueue, queue.index + 1 < queue.tracks.count else { return [] }
        var seen: [String: Int] = [:]
        return queue.tracks.indices.dropFirst(queue.index + 1).map { index in
            let track = queue.tracks[index]
            seen[track.id, default: 0] += 1
            return Row(id: "\(track.id)#\(seen[track.id] ?? 0)", index: index, track: track)
        }
    }

    @ViewBuilder
    private func queueSection(editable: Bool) -> some View {
        let rows = upcoming
        if !rows.isEmpty {
            Section("Up Next") {
                ForEach(rows) { row in
                    Button {
                        // Only a TV counts the place the way it was sent.
                        manager.sendControl(.jump, id: row.track.id, index: editable ? row.index : nil)
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkView(url: row.track.thumbnail, data: nil, side: 40)
                                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.track.title)
                                if let artist = row.track.artist, !artist.isEmpty {
                                    Text(artist.shownArtist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if editable {
                            Button("Remove from Queue", systemImage: "minus.circle", role: .destructive) { remove(row) }
                        }
                    }
                }
                .onDelete(perform: editable ? { offsets in offsets.forEach { remove(rows[$0]) } } : nil)
                .onMove(perform: editable ? { from, to in
                    guard let source = from.first, let first = rows.first else { return }
                    let target = to > source ? to - 1 : to
                    guard target != source else { return }
                    manager.sendControl(.queueMove, id: rows[source].track.id, index: rows[source].index,
                                        to: first.index + target)
                } : nil)
            }
        }
    }

    private func remove(_ row: Row) {
        manager.sendControl(.queueRemove, id: row.track.id, index: row.index)
    }
}

/// The remote on its own, from the "Playing on" banner.
struct ConnectRemoteSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ConnectRemoteView()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 560)
        #endif
    }
}
