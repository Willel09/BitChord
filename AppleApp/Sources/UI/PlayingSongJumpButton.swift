import SwiftUI

/// A small floating button that scrolls a track list to the song now playing.
///
/// It shows only when that song is among the loaded rows. It reads the current
/// track itself, not the playback position, so it redraws when the track
/// changes and never on a playback tick; the list it scrolls is not rebuilt.
struct PlayingSongJumpButton: View {
    let songs: [DetailPageModel.SongPayload]
    let fallbackArt: String?
    let scroller: ScrollViewProxy

    @Environment(PlaybackController.self) private var controller

    /// The loaded row for the playing song, if the list holds it.
    private var playing: DetailPageModel.SongPayload? {
        guard let currentID = controller.current?.id else { return nil }
        return songs.first { $0.asEntry(fallbackArt: fallbackArt).id == currentID }
    }

    var body: some View {
        if let row = playing {
            Button {
                withAnimation(.easeInOut(duration: 0.3)) {
                    scroller.scrollTo(row.rowID, anchor: .center)
                }
            } label: {
                Image(systemName: "location.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DS.Palette.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(DS.Palette.elevated, in: Circle())
                    .overlay(Circle().strokeBorder(DS.Palette.textSubdued.opacity(0.25)))
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Jump to the playing song")
            .help("Jump to the playing song")
        }
    }
}
