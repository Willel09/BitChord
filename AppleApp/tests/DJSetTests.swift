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
        print("DJ set tests passed")
    }

    private static func track(_ id: String, _ artist: String = "") -> QueueEntry {
        .youtube(videoId: id, title: id, artist: artist)
    }
}
