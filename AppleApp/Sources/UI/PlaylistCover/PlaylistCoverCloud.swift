import Foundation
import BitChordShared

/// Puts a cover chosen on this device onto the YouTube Music playlist itself,
/// so every signed-in device sees it. YouTube only accepts it for the account's
/// own playlists; anything else (or being offline or signed out) is left to the
/// local cover and BitChord Connect.
@MainActor
enum PlaylistCoverCloud {
    /// The last upload per playlist, so a quick second change lands last.
    private static var queued: [String: Task<Void, Never>] = [:]

    static func push(_ playlistId: String, jpeg: Data?) {
        let previous = queued[playlistId]
        let context = PageSession.capture()
        queued[playlistId] = Task {
            await previous?.value
            guard context.generation == PageSession.generation() else { return }
            let ok = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                LibraryActionsBridge.shared.setPlaylistCover(
                    playlistId: playlistId,
                    jpegBase64: jpeg?.base64EncodedString(),
                    callback: CoverDone { continuation.resume(returning: $0) }
                )
            }
            if ok { await PageRequestCoordinator.shared.invalidate(partition: context.partition) }
        }
    }
}

private final class CoverDone: LibraryActionsBridgeDoneCallback {
    let handler: (Bool) -> Void
    init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
    func onResult(ok: Bool, message: String?) {
        if let message, !ok { NSLog("[BitChord] Playlist cover not saved to the account: %@", message) }
        handler(ok)
    }
}
