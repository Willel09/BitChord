import SwiftUI

/// "Playing on iPhone": what the connected device is playing, with its cover,
/// transport controls and a way to take the music over; the text opens the full
/// remote. No progress bar, so it only redraws when the peer's track or play state changes.
struct ConnectNowPlayingHost: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        // Bottom trailing, clear of the window toolbar and above the pill.
        content.overlay(alignment: .bottomTrailing) {
            ConnectNowPlayingBanner()
                .padding(.trailing, 16)
                .padding(.bottom, 96)
        }
        #else
        content.overlay(alignment: .top) {
            ConnectNowPlayingBanner()
                .padding(.horizontal, 12)
                .padding(.top, 4)
        }
        #endif
    }
}

private struct ConnectNowPlayingBanner: View {
    @Environment(PlaybackController.self) private var controller
    /// The device and track the listener closed the banner for.
    @State private var dismissed = ""
    @State private var remotePresented = false

    var body: some View {
        let manager = ConnectManager.shared
        if let device = manager.connectedDevice,
           let state = manager.remoteState, state.active,
           let track = state.track,
           manager.isControllingRemote
               || (!controller.isPlaying && (state.playing || manager.remoteHasPlayed)),
           dismissed != device.id + track.id {
            banner(manager: manager, device: device, state: state, track: track)
        }
    }

    private func banner(manager: ConnectManager, device: ConnectManager.Device,
                        state: ConnectState, track: ConnectTrack) -> some View {
        HStack(spacing: 10) {
            ArtworkView(url: track.thumbnail, data: nil, side: 44)
                .clipShape(RoundedRectangle(cornerRadius: DS.Metrics.artRadius))
                .accessibilityHidden(true)
            Button { remotePresented = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Label(headline(manager, device: device, state: state),
                          systemImage: ConnectDevicesSheet.icon(for: device))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(track.title)
                        .font(.callout.weight(.semibold))
                    if let artist = track.artist, !artist.isEmpty {
                        Text(artist.shownArtist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the remote control")
            button(state.playing ? "pause.fill" : "play.fill", state.playing ? "Pause" : "Play") {
                manager.sendControl(state.playing ? .pause : .play)
            }
            button("forward.fill", "Next") { manager.sendControl(.next) }
            Button("Play Here") { manager.takeBackPlayback(controller: controller) }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .fixedSize()
            button("xmark", "Hide") { dismissed = device.id + track.id }
        }
        .padding(8)
        .frame(maxWidth: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Metrics.panelRadius, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .sheet(isPresented: $remotePresented) { ConnectRemoteSheet() }
    }

    private func headline(_ manager: ConnectManager, device: ConnectManager.Device,
                          state: ConnectState) -> String {
        if manager.remoteUnresponsive {
            return String(localized: "\(device.name) is asleep. Open BitChord there.")
        }
        return state.playing
            ? String(localized: "Playing on \(device.name)")
            : String(localized: "Paused on \(device.name)")
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 30, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
