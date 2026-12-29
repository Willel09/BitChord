import Foundation
import BitChordShared

/// Saved playlists: order, shared songs, updates and old indexes.
enum PlaylistChecks {
    @MainActor static func run(root: URL) async throws {
        func assert(_ condition: @autoclosure () -> Bool, _ text: String) { if !condition() { fatalError(text) }; print("PASS \(text)"); fflush(stdout) }
        func song(_ name: String) -> QueueEntry { .youtube(videoId: "playlist-\(name)", title: name, artist: "Artist") }
        let a = song("a"), b = song("b"), c = song("c"), d = song("d")
        let directory = root.appendingPathComponent("playlists")
        let backend = FixtureBackend()
        let store = DownloadStore(directory: directory, legacyDirectory: root.appendingPathComponent("no-legacy"), backend: backend)
        await store.waitUntilReady()
        func settle() async throws {
            for _ in 0..<200 { if store.jobs.allSatisfy({ $0.status == .done }) { return }; try await Task.sleep(for: .milliseconds(50)) }
            fatalError("downloads did not finish")
        }
        func fetch(_ browseId: String, _ songs: [QueueEntry]) async throws {
            InnertubeDetail.shared.pages = [TestPage(songs: songs.map(TestSong.init), continuation: nil, title: browseId)]
            _ = await store.downloadCollection(browseId: browseId)
            try await settle()
        }
        func owner(_ browseId: String) -> DownloadStore.Owner { store.collections.first { $0.browseId == browseId }! }
        func ids(_ browseId: String) -> [String] { store.songs(in: owner(browseId)).map(\.entry.id) }
        func path(_ entry: QueueEntry) -> String? { store.asset(for: entry)?.path }

        try await fetch("one", [c, a, b, a])
        try await fetch("two", [b, d])
        assert(ids("one") == [c, a, b, a].map(\.id) && ids("two") == [b, d].map(\.id), "saved playlists keep their own order, repeats included")
        assert(store.savedEntries(for: "one").map(\.title) == ["c", "a", "b", "a"], "offline page reads rows in playlist order")
        assert(backend.counts().1 == 4, "a song in two playlists is downloaded once")
        _ = store.download(d)
        store.refresh(); await store.waitForRefresh()
        assert(store.singleItems.count == 1 && store.singleItems.first?.path == path(d), "only single downloads are listed as single songs")

        let kept = path(a)!, removed = path(c)!
        let previousQuality = PlatformSettings.shared.getString(key: "download_quality", default: "LOSSLESS")
        PlatformSettings.shared.putString(key: "download_quality", value: "HIGH")
        let e = song("e")
        try await fetch("one", [b, e, a])
        PlatformSettings.shared.putString(key: "download_quality", value: previousQuality)
        assert(ids("one") == [b, e, a].map(\.id), "an update applies reordering, additions and removals")
        assert(path(a) == kept && backend.counts().1 == 5, "an update downloads only the added song, even after a quality change")
        assert(!FileManager.default.fileExists(atPath: removed), "a song removed from its only playlist is deleted")

        try await fetch("one", [])
        assert(ids("one") == [b, e, a].map(\.id) && FileManager.default.fileExists(atPath: kept), "an empty answer does not wipe a saved playlist")

        let shared = path(b)!
        store.removeOwner(owner("one").id)
        assert(FileManager.default.fileExists(atPath: shared) && !FileManager.default.fileExists(atPath: kept), "removing a playlist keeps songs another one uses")
        assert(ids("two") == [b, d].map(\.id), "the other playlist is unchanged")

        store.downloadPlaylist(id: "import", title: "Imported", entries: [d, b])
        try await settle()
        store.downloadPlaylist(id: "import", title: "Imported", entries: [b, d], onlyIfOwned: true)
        assert(ids("local:import") == [b, d].map(\.id) && backend.counts().1 == 5, "an imported playlist is saved and reordered without downloading again")
        store.downloadPlaylist(id: "never-saved", title: "No", entries: [a], onlyIfOwned: true)
        assert(!store.hasCollection("local:never-saved"), "editing an import that was not downloaded saves nothing")
        store.flushIndex(wait: true)

        // Lyrics for a saved song: from the file, else once on an unmetered network.
        assert(DownloadStore.shouldFetchLyrics(saved: false, enabled: true, connected: true, metered: false)
            && !DownloadStore.shouldFetchLyrics(saved: true, enabled: true, connected: true, metered: false)
            && !DownloadStore.shouldFetchLyrics(saved: false, enabled: true, connected: true, metered: true)
            && !DownloadStore.shouldFetchLyrics(saved: false, enabled: true, connected: false, metered: false)
            && !DownloadStore.shouldFetchLyrics(saved: false, enabled: false, connected: true, metered: false),
            "missing lyrics are fetched only when enabled, connected and unmetered")
        let asset = store.asset(for: b)!
        backend.lyricLookups = 0
        NetworkQuality.shared.metered = true
        let onMobile = await store.saveMissingLyrics(for: b, asset: asset, enabled: true)
        assert(!onMobile && backend.lyricLookups == 0, "mobile data makes no lyrics request")
        NetworkQuality.shared.metered = false
        backend.lyrics = "[00:01.00]saved line"
        let fetched = await store.saveMissingLyrics(for: b, asset: asset, enabled: true)
        let again = await store.saveMissingLyrics(for: b, asset: asset, enabled: true)
        let sidecar = URL(fileURLWithPath: asset.path).deletingPathExtension().appendingPathExtension("lrc")
        assert(fetched && !again && backend.lyricLookups == 1 && (try! String(contentsOf: sidecar, encoding: .utf8)) == backend.lyrics,
               "fetched lyrics are saved beside the download and never requested again")

        // An index from before playlists kept their own rows.
        let index = directory.appendingPathComponent("index.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
        var owners = json["owners"] as! [String: [String: Any]]
        for key in owners.keys { owners[key]!["entries"] = nil; owners[key]!["thumbnailUrl"] = nil }
        json["owners"] = owners; json["jobs"] = [Any]()
        try JSONSerialization.data(withJSONObject: json).write(to: index)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.folder.path).sorted()
        let untouched = FixtureBackend()
        let migrated = DownloadStore(directory: directory, legacyDirectory: root.appendingPathComponent("no-legacy"), backend: untouched)
        await migrated.waitUntilReady()
        let old = migrated.collections.first { $0.browseId == "two" }!
        assert(migrated.songs(in: old).map(\.entry.id) == [b, d].map(\.id) && migrated.songs(in: old).allSatisfy(\.saved), "an older index migrates with order intact")
        try await Task.sleep(for: .milliseconds(200))
        assert(untouched.counts().1 == 0 && (try! FileManager.default.contentsOfDirectory(atPath: migrated.folder.path).sorted()) == files, "migration downloads and deletes nothing")
    }
}
