/// Standalone test; compile with QueueEntry.swift and DJSet.swift.
@main
enum DJSetTests {
    static func main() {
        let replay = [track("replay", "A"), track("same-artist", "A"), track("alternate", "B")]
        let favourite = track("liked")
        let set = DJSet(
            history: [favourite] + replay,
            favourites: [favourite, favourite],
            discovery: [favourite, replay[0], track("heard-elsewhere"), track("new"), track("new")],
            onDevice: [track("local")], heardIDs: ["heard-elsewhere"]
        )
        precondition(set.entries.map(\.id) == ["replay", "alternate", "same-artist", "liked", "new"])
        precondition(set.chapters.map(\.vibe) == [.replay, .favourites, .discovery])
        precondition(DJSet.chapters(in: set.contextID) == set.chapters)
        precondition(DJSet.chapters(in: "personal-dj/1/replay:6").isEmpty)

        var queue = set.entries.enumerated().map { index, entry in
            var entry = entry
            entry.contextOrder = index
            return entry
        }
        queue.insert(track("manual"), at: 1)
        precondition(DJSet.nextVibeIndex(in: queue, after: 0, chapters: set.chapters) == 4)
        precondition(DJSet.nextVibeIndex(in: queue, after: 1, chapters: set.chapters) == 4)
        queue.remove(at: 4)
        precondition(DJSet.nextVibeIndex(in: queue, after: 0, chapters: set.chapters) == 4)
        precondition(DJSet.nextVibeIndex(in: queue, after: 4, chapters: set.chapters) == nil)

        let guest = DJSet(history: [], favourites: [], discovery: [track("new")], onDevice: [])
        precondition(guest.chapters.map(\.vibe) == [.discovery])
        let offline = DJSet(history: [], favourites: [], discovery: [], onDevice: [track("local")])
        precondition(offline.chapters.map(\.vibe) == [.onDevice])
        precondition(DJSet(history: [], favourites: [], discovery: [], onDevice: []).entries.isEmpty)

        // Varied sets: not the same opening every time, never a lost or doubled
        // track, and what was heard in the last day drawn far less.
        let forty = (0..<40).map { track("t\($0)", "a\($0)") } + [track("tail")]
        var rng = SplitMix(state: 1)
        var openers = Set<String>()
        for _ in 0..<20 {
            let order = DJSet.varied(forty, lastPlayed: [:], now: 0, using: &rng)
            precondition(order.map(\.id).sorted() == forty.map(\.id).sorted())
            precondition(order.last?.id == "tail")
            openers.insert(order[0].id)
        }
        precondition(openers.count > 4, "varied DJ sets keep opening with the same tracks")
        let heard = Dictionary(uniqueKeysWithValues: (0..<10).map { ("t\($0)", 1000.0) })
        var heardEarly = 0, unheardEarly = 0
        for _ in 0..<200 {
            let top = DJSet.varied(forty, lastPlayed: heard, now: 1000 + 3600, using: &rng).prefix(5)
            heardEarly += top.filter { heard[$0.id] != nil }.count
            unheardEarly += top.filter { ["t10", "t11", "t12", "t13", "t14", "t15", "t16", "t17", "t18", "t19"].contains($0.id) }.count
        }
        precondition(heardEarly * 2 < unheardEarly, "recently heard tracks are not held back (\(heardEarly) vs \(unheardEarly))")
        print("DJ set tests passed")
    }

    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static func track(_ id: String, _ artist: String = "") -> QueueEntry {
        .youtube(videoId: id, title: id, artist: artist)
    }
}
