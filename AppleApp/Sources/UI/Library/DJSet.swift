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

    init(history: [QueueEntry], favourites: [QueueEntry], discovery: [QueueEntry],
         onDevice: [QueueEntry], heardIDs: Set<String> = []) {
        var used = Set<String>()
        let liked = Self.pick(favourites, excluding: &used)
        let replay = Self.pick(history, excluding: &used)
        var known = heardIDs.union(used)
        known.formUnion(history.map(\.id))
        known.formUnion(favourites.map(\.id))
        let fresh = Self.pick(discovery, excluding: &known)
        used.formUnion(fresh.map(\.id))
        let local = replay.count + liked.count + fresh.count < Self.tracksPerVibe
            ? Self.pick(onDevice, excluding: &used) : []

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
