import Foundation

enum PlaybackController { enum RepeatMode: Int { case off, all, one } }
enum ArtistFacts { static let genresEnabled = false }
final class PlaybackDebugLog {
    static let shared = PlaybackDebugLog()
    var lines: [String] = []
    func record(_ line: String) { lines.append(line); print(line) }
}

@main struct Check {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        ListeningStore.folderOverride = folder
        ListeningStore.persistenceDisabled = true
        let domain = "app.bitchord.tests.hangs.\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let entries = (0..<5000).map { i in
            QueueEntry(id: "song-\(i)", title: "Test song \(i)", artist: "Artist \(i % 200)",
                       source: "yt:song-\(i)", thumbnailUrl: "https://example.org/art/\(i)",
                       durationText: "3:27", albumName: "Record \(i / 10)", isLocal: false, contextOrder: i)
        }
        for month in 1...4 {
            var bucket = ListeningStore.StoredBucket(month: "2020-0\(month)")
            for entry in entries[(month-1)*500..<month*500] {
                bucket.tracks.append(.init(id: entry.id, title: entry.title, artist: entry.artist,
                                           ms: 42000, plays: 1, last: 1000))
            }
            try JSONEncoder().encode(bucket).write(to: folder.appendingPathComponent(bucket.month + ".json"))
        }
        let store = ListeningStore()
        let history = store.rankingHistory()
        let clock = ContinuousClock()
        print("2k summary + separate recency read", clock.measure {
            precondition(store.summary().distinctSongs == 2000)
            precondition(history().lastPlayedByTrack().count == 2000)
        })
        SmartShuffleBridge.install()
        for n in [900, 5000] {
            let rows = Array(entries.prefix(n))
            print("shuffle \(n)", clock.measure {
                let result = PlaybackQueuePolicy.orderList(rows, after: 0, automix: false, shuffle: true, scores: [])
                precondition(result.first == rows.first && Set(result) == Set(rows))
            })
        }
        @Sendable func save(_ index: Int) {
            LastPlayed.save(tracks: entries, index: index, position: 13, repeatMode: .off,
                            shuffleEnabled: false, volume: 1, contextEntries: entries,
                            orderedContextEntries: entries, duration: 180, defaults: UserDefaults(suiteName: domain)!)
        }
        print("5k synchronous save", clock.measure { save(0) })
        let writer = LastPlayed.Writer()
        print("5k schedule 20 saves", clock.measure {
            for index in 1...20 {
                writer.schedule {
                    precondition(!Thread.isMainThread && (index == 1 || index == 20))
                    save(index)
                }
            }
        })
        writer.flush(wait: true)
        let saved = LastPlayed.load(defaults: UserDefaults(suiteName: domain)!)!
        precondition(saved.tracks[saved.index].id == "song-20" && saved.tracks[saved.index].durationText == "3:00")
        let monitor = LoadingMonitor.shared
        for _ in 0..<2 {
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            monitor.noteAction("testTap")
            Thread.sleep(forTimeInterval: 0.6)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let lines = PlaybackDebugLog.shared.lines
        precondition(lines.count == 1 && lines[0].hasPrefix("hang:") && lines[0].contains("action=testTap"))
        print("PASS latest session, history, shuffle and rate-limited watchdog")
    }
}
