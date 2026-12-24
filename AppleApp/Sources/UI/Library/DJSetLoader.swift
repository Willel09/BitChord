import Foundation

@MainActor
enum DJSetLoader {
    static func load(signedIn: Bool) async -> DJSet {
        let local = LocalLibrary.shared.tracks.map { QueueEntry.from($0) } + DownloadStore.shared.items.map { item in
            QueueEntry(id: item.path, title: item.title, artist: item.artist, source: item.path,
                       thumbnailUrl: item.artworkURL, albumName: item.album,
                       artworkData: item.artwork, isLocal: true)
        }
        let localByID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let historySnapshot = ListeningStore.shared.rankingHistory()
        let offline = OfflinePlaybackPolicy.isEnabled || !NetworkQuality.shared.connected
        let generation = PageSession.generation()

        async let deviceHistory = Task.detached(priority: .userInitiated) {
            let history = historySnapshot()
            let played = history.lastPlayedByTrack()
            return (history.summary().songs, Set(played.keys), played.mapValues { $0 / 1000 })
        }.value
        async let accountHistory = signedIn && !offline ? loadHistory() : []
        async let likedMusic = signedIn && !offline ? loadFavourites() : []
        async let home = offline ? [] : loadHome()

        let (deviceSongs, heardIDs, lastPlayed) = await deviceHistory
        let recent = await accountHistory
        let replay = deviceSongs.compactMap { song -> QueueEntry? in
            if let local = localByID[song.id] { return local }
            guard !offline, isVideoID(song.id) else { return nil }
            return .youtube(videoId: song.id, title: song.title, artist: song.artist, thumbnailUrl: song.art,
                            albumName: song.album, artistId: song.artistId, albumId: song.albumId)
        } + recent
        let liked = await likedMusic
        guard !Task.isCancelled, generation == PageSession.generation() else {
            return DJSet(history: [], favourites: [], discovery: [], onDevice: [])
        }

        // Use the listener's own tracks to seed an existing radio lookup; Home
        // also provides a starting pool when there is no history or rating.
        // A different seed among the listener's top tracks each time, so the
        // discovery chapter is not the same radio station every set.
        let seed = (liked + replay).compactMap(\.videoId).filter(isVideoID).prefix(12).randomElement()
        let related = if let seed, !offline {
            await PlaylistSuggestions.radio(videoId: seed).filter { !$0.isVideo }.map { $0.asEntry() }
        } else {
            [QueueEntry]()
        }
        let familiar = heardIDs.union(replay.map(\.id)).union(liked.map(\.id))
        let cards = await home
        var discovery = acceptable(related + tracks(from: cards), signedIn: signedIn)
        if !offline, !Task.isCancelled, generation == PageSession.generation(),
           Set(discovery.map(\.id)).subtracting(familiar).isEmpty {
            let explore = await loadExplore()
            discovery += acceptable(tracks(from: explore), signedIn: signedIn)
            if Set(discovery.map(\.id)).subtracting(familiar).isEmpty,
               generation == PageSession.generation() {
                let collections = (explore + cards).compactMap(\.browseId)
                discovery += acceptable(await sampleCollections(collections), signedIn: signedIn)
            }
        }

        return DJSet(history: acceptable(replay, signedIn: signedIn),
                     favourites: acceptable(liked, signedIn: signedIn), discovery: discovery,
                     onDevice: local.shuffled(), heardIDs: familiar,
                     lastPlayed: lastPlayed, vary: true)
    }

    private static func loadHistory() async -> [QueueEntry] {
        let songs = (try? await InnertubeFeed.shared.history()) ?? []
        return songs.prefix(80).compactMap { song in
            guard song.isVideo != true, isVideoID(song.videoId) else { return nil }
            return .youtube(videoId: song.videoId, title: song.title, artist: song.artist,
                            thumbnailUrl: song.thumbnailUrl, durationText: song.durationText,
                            albumName: song.albumName, artistId: song.artistId, albumId: song.albumId,
                            isExplicit: song.isExplicit)
        }
    }

    private static func loadFavourites() async -> [QueueEntry] {
        guard let page = try? await InnertubeDetail.shared.browse(browseId: "VLLM") else { return [] }
        return page.songs.prefix(80).filter { !$0.isVideo }.map { $0.asEntry(fallbackArt: page.thumbnailUrl) }
    }

    private static func loadHome() async -> [ShelfCard] {
        (try? await InnertubeFeed.shared.home())?.shelves.flatMap(\.items) ?? []
    }

    private static func loadExplore() async -> [ShelfCard] {
        (try? await InnertubeFeed.shared.explore())?.shelves.flatMap(\.items) ?? []
    }

    private static func tracks(from cards: [ShelfCard]) -> [QueueEntry] {
        cards.compactMap { card in
            guard let id = card.videoId, isVideoID(id), card.isVideo != true else { return nil }
            return .youtube(videoId: id, title: card.title, artist: card.subtitle ?? "",
                            thumbnailUrl: card.thumbnailUrl, isExplicit: card.isExplicit)
        }
    }

    private static func sampleCollections(_ ids: [String]) async -> [QueueEntry] {
        var seen = Set<String>()
        let choices = ids.filter {
            ($0.hasPrefix("MPRE") || $0.hasPrefix("VL")) && $0 != "VLLM" && seen.insert($0).inserted
        }.prefix(3)
        for id in choices {
            guard !Task.isCancelled else { return [] }
            if let page = try? await InnertubeDetail.shared.browse(browseId: id) {
                let tracks = page.songs.filter { !$0.isVideo }.map { $0.asEntry(fallbackArt: page.thumbnailUrl) }
                if !tracks.isEmpty { return tracks }
            }
        }
        return []
    }

    private static func acceptable(_ entries: [QueueEntry], signedIn: Bool) -> [QueueEntry] {
        entries.filter { entry in
            if entry.isLocal { return true }
            guard let id = entry.videoId, isVideoID(id) else { return false }
            return !signedIn || LikeStore.shared.status(id) != "DISLIKE"
        }
    }

    private static func isVideoID(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
