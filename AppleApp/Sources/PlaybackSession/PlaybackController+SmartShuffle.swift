import Foundation

/// The playlist song a Smart Shuffle suggestion came from.
struct SmartSuggestionSeed: Equatable {
    var title: String
    var artist: String
}

// Smart Shuffle suggestions the listener acts on: why a row is there, keeping
// it, dropping it, or adding it to the playlist that is playing.
extension PlaybackController {
    /// "Because you're listening to …" for a suggestion row, else nil.
    func smartSuggestionReason(_ entry: QueueEntry) -> String? {
        guard entry.smartSuggestion == true else { return nil }
        guard let seed = smartSuggestionSeeds[entry.id] else {
            return String(localized: "Suggested by Smart Shuffle")
        }
        return String(localized: "Because you're listening to \(seed.title)")
    }

    private func suggestionIndex(_ id: String) -> Int? {
        queue.indices.first { $0 > playingIndex && queue[$0].smartSuggestion == true && queue[$0].id == id }
    }

    /// The suggestion stays in the queue even after Smart Shuffle turns off:
    /// it becomes an ordinary queued song (Next in queue), in place.
    func keepSmartSuggestion(id: String) {
        guard let index = suggestionIndex(id) else { return }
        queue[index].smartSuggestion = nil
        queue[index].contextOrder = nil
        smartSuggestionSeeds[id] = nil
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        persistSession()
    }

    /// Drops one suggestion. It is not suggested again this session (its id
    /// stays in `suggestedIDs`), and the next fill may add another.
    func dismissSmartSuggestion(id: String) {
        guard let index = suggestionIndex(id) else { return }
        smartSuggestionSeeds[id] = nil
        removeFromQueue(at: index)
        queueUndoManager.invalidate()
        fillSmartShuffle()
    }

    /// Adds the suggestion to `playlistId` (an owned playlist, without "VL")
    /// and keeps it in the queue. nil on success, else the error.
    func addSmartSuggestion(id: String, toPlaylist playlistId: String) async -> String? {
        guard let index = suggestionIndex(id), let videoId = queue[index].videoId else {
            return String(localized: "This song can't be added to a playlist.")
        }
        if let error = await LibraryActions.addToPlaylist(playlistId: playlistId, videoId: videoId) {
            return error
        }
        keepSmartSuggestion(id: id)
        NotificationCenter.default.post(name: .libraryPlaylistsChanged, object: nil)
        return nil
    }

    /// The playlist id behind the playing context when it is one of the
    /// listener's own YouTube playlists ("VL…" browse id), else nil.
    var ownedContextPlaylistID: String? {
        guard let id = playbackContextID, id.hasPrefix("VL"), id.count > 2,
              OwnedPlaylistContexts.contains(id) else { return nil }
        return String(id.dropFirst(2))
    }
}

/// Playlist pages the listener owns, as their pages reported (remembered, so a
/// restored queue still knows): the queue cannot otherwise tell an own playlist from someone else's.
@MainActor
enum OwnedPlaylistContexts {
    private static let key = "owned_playlist_contexts"
    private static var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    static func mark(_ browseId: String, owned: Bool) {
        if owned { ids.insert(browseId) } else { ids.remove(browseId) }
        UserDefaults.standard.set(Array(ids), forKey: key)
    }
    static func contains(_ browseId: String) -> Bool { ids.contains(browseId) }
}
