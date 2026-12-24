import Foundation

/// One ordered player queue, with chapter boundaries in the existing persisted
/// playback context. Queue rows keep their chapter via `contextOrder`.
struct DJSet {
    enum Vibe: String, CaseIterable {
        case replay, favourites, discovery, onDevice
    }

    struct Chapter: Equatable, Identifiable {
        let vibe: Vibe
        let orders: Range<Int>
        var id: Vibe { vibe }
    }

    static let tracksPerVibe = 5
    private static let contextPrefix = "personal-dj/1/"
    let entries: [QueueEntry]
    let chapters: [Chapter]

    var contextID: String {
        Self.contextPrefix + chapters.map { "\($0.vibe.rawValue):\($0.orders.count)" }.joined(separator: ",")
    }

    static func ownsContext(_ id: String?) -> Bool {
        id?.hasPrefix(contextPrefix) == true
    }

    static func chapters(in id: String?) -> [Chapter] {
        guard let id, ownsContext(id) else { return [] }
        var chapters: [Chapter] = []
        var start = 0
        for token in id.dropFirst(contextPrefix.count).split(separator: ",", omittingEmptySubsequences: false) {
            let parts = token.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let vibe = Vibe(rawValue: String(parts[0])),
                  let count = Int(parts[1]), (1...tracksPerVibe).contains(count),
                  !chapters.contains(where: { $0.vibe == vibe }) else { return [] }
            chapters.append(Chapter(vibe: vibe, orders: start..<(start + count)))
            start += count
        }
        return chapters
    }

    /// Use the actual queue positions: tracks can be removed or inserted between
    /// chapters, and the set can be restored while a manually queued song plays.
    static func nextVibeIndex(in queue: [QueueEntry], after index: Int, chapters: [Chapter]) -> Int? {
        guard queue.indices.contains(index),
              let order = queue[...index].reversed().compactMap(\.contextOrder).first,
              let chapter = chapters.first(where: { $0.orders.contains(order) }) else { return nil }
        let end = chapters.last?.orders.upperBound ?? 0
        return queue.indices.dropFirst(index + 1).first { position in
            guard let order = queue[position].contextOrder else { return false }
            return order >= chapter.orders.upperBound && order < end
        }
    }

    /// - Parameters:
    ///   - lastPlayed: unix seconds of each track's latest play, for `vary`.
    ///   - vary: draw each chapter from its top `poolSize` tracks, weighted
    ///     towards the top and away from what was heard in the last days,
    ///     instead of always taking the first five (which made every set the
    ///     same: the same most-played, the same newest likes). Off keeps the
    ///     lists' own order (tests).
    init(history: [QueueEntry], favourites: [QueueEntry], discovery: [QueueEntry],
         onDevice: [QueueEntry], heardIDs: Set<String> = [],
         lastPlayed: [String: Double] = [:], vary: Bool = false, now: Double = Date().timeIntervalSince1970) {
        var used = Set<String>()
        let mix = { (tracks: [QueueEntry]) in
            vary ? Self.varied(tracks, lastPlayed: lastPlayed, now: now) : tracks
        }
        let liked = Self.pick(mix(favourites), excluding: &used)
        let replay = Self.pick(mix(history), excluding: &used)
        var known = heardIDs.union(used)
        known.formUnion(history.map(\.id))
        known.formUnion(favourites.map(\.id))
        let fresh = Self.pick(mix(discovery), excluding: &known)
        used.formUnion(fresh.map(\.id))
        let local = replay.count + liked.count + fresh.count < Self.tracksPerVibe
            ? Self.pick(mix(onDevice), excluding: &used) : []

        var entries: [QueueEntry] = []
        var chapters: [Chapter] = []
        for (vibe, tracks) in [(Vibe.replay, replay), (.favourites, liked), (.discovery, fresh), (.onDevice, local)]
            where !tracks.isEmpty {
            chapters.append(Chapter(vibe: vibe, orders: entries.count..<(entries.count + tracks.count)))
            entries.append(contentsOf: tracks)
        }
        self.entries = entries
        self.chapters = chapters
    }

    static let poolSize = 40

    /// The top `poolSize` tracks in a weighted random order (earlier rows
    /// likelier; a track heard in the last day much less likely, in the last
    /// three days less), then the rest in their order. Weighted sampling
    /// without replacement: sort by u^(1/w).
    static func varied(_ tracks: [QueueEntry], lastPlayed: [String: Double], now: Double,
                       using random: inout some RandomNumberGenerator) -> [QueueEntry] {
        let pool = tracks.prefix(poolSize)
        guard pool.count > 1 else { return tracks }
        let keyed = pool.enumerated().map { rank, track -> (Double, QueueEntry) in
            let relevance = 1.0 - Double(rank) / Double(pool.count) * 0.6
            let age = lastPlayed[track.id].map { max(0, now - $0) / 3600 } ?? .infinity
            let freshness = age < 24 ? 0.12 : (age < 72 ? 0.45 : 1.0)
            let u = Double.random(in: Double.ulpOfOne..<1, using: &random)
            return (pow(u, 1 / (relevance * freshness)), track)
        }
        return keyed.sorted { $0.0 > $1.0 }.map(\.1) + tracks.dropFirst(pool.count)
    }

    static func varied(_ tracks: [QueueEntry], lastPlayed: [String: Double], now: Double) -> [QueueEntry] {
        var generator = SystemRandomNumberGenerator()
        return varied(tracks, lastPlayed: lastPlayed, now: now, using: &generator)
    }

    private static func pick(_ tracks: [QueueEntry], excluding used: inout Set<String>) -> [QueueEntry] {
        var seen = used
        var candidates = tracks.filter {
            !$0.id.isEmpty && !$0.source.isEmpty && seen.insert($0.id).inserted
        }
        var selection: [QueueEntry] = []
        while !candidates.isEmpty, selection.count < tracksPerVibe {
            let previousArtist = selection.last?.artist
            let index = candidates.firstIndex { $0.artist.caseInsensitiveCompare(previousArtist ?? "") != .orderedSame }
            let track = candidates.remove(at: index ?? 0)
            selection.append(track)
            used.insert(track.id)
        }
        return selection
    }
}
