import Foundation
import BitChordShared

extension PlaybackController {
    func fetchLyrics(for entry: QueueEntry) {
        lyricsRequestGeneration &+= 1
        let requestGeneration = lyricsRequestGeneration
        lyricsNeedsDurationRefresh = false
        lyrics = []
        lyricsSourceLabel = nil
        lyricsProviderStates = [:]
        lyricsProviderResults = [:]
        lyricsProviderChoice = Self.lyricsChoiceStore.choice(for: entry.id)
        attemptedLyrics = false
        lyricsTranslator.reset()

        // A downloaded song answers from the lyrics saved with its file. Only
        // one with none saved asks the network, and never on a metered one.
        let store = DownloadStore.shared
        if store.restoring {
            lyricsLoading = true
            Task { [weak self] in
                await store.waitUntilReady()
                guard let self, self.current?.id == entry.id,
                      self.lyricsRequestGeneration == requestGeneration else { return }
                self.fetchLyrics(for: entry)
            }
            return
        }
        if let asset = store.asset(for: entry, verifyContents: false) {
            lyricsLoading = true
            Task { [weak self] in
                var lines = await Self.savedLyrics(path: asset.path)
                if lines.isEmpty, await store.saveMissingLyrics(for: entry, asset: asset,
                    enabled: PlatformSettings.shared.getBoolean(key: "synced_lyrics", default: true)) {
                    lines = await Self.savedLyrics(path: asset.path)
                }
                guard let self, self.current?.id == entry.id,
                      self.lyricsRequestGeneration == requestGeneration else { return }
                self.applyLyrics(lines, label: "")
            }
            return
        }

        // Local files may already contain lyrics and timings in their tags.
        let localPath = entry.isLocal && !entry.source.isEmpty && !entry.source.hasPrefix("http")
            ? entry.source : nil
        let allowNetwork = PlatformSettings.shared.getBoolean(key: "synced_lyrics", default: true)
        if !allowNetwork, localPath == nil {
            lyricsLoading = false
            attemptedLyrics = true
            return
        }
        // Replays, Previous and the first Play after a restored session asked
        // every lyrics provider again (up to ~19 requests a track).
        if localPath == nil, let memo = LyricsMemo.get(entry.id) {
            lyricsProviderStates = memo.states
            lyricsProviderResults = memo.results
            if let chosen = lyricsProviderChoice, chosen != memo.label,
               let chosenLines = memo.results[chosen], !chosenLines.isEmpty {
                applyLyrics(chosenLines, label: chosen)
            } else {
                applyLyrics(memo.lines, label: memo.label)
            }
            return
        }
        lyricsLoading = true
        let knownDuration = duration > 0 ? duration : entry.durationSeconds
        let durationMs = Swift.Int64(knownDuration * 1000)
        lyricsNeedsDurationRefresh = durationMs <= 0
        LyricsBridge.shared.fetchWithSourceStates(
            title: entry.title,
            artist: entry.artist,
            durationMs: durationMs,
            album: entry.albumName,
            videoId: entry.videoId,
            localPath: localPath,
            callback: AttributedLyricsAdapter { [weak self] _, label, lines in
                Task { @MainActor in
                    guard let self,
                          self.current?.id == entry.id,
                          self.lyricsRequestGeneration == requestGeneration
                    else { return }
                    if localPath == nil, !lines.isEmpty {
                        LyricsMemo.put(entry.id, .init(lines: lines, label: label,
                                                       results: self.lyricsProviderResults,
                                                       states: self.lyricsProviderStates))
                    }
                    if let chosen = self.lyricsProviderChoice, chosen != label,
                       let chosenLines = self.lyricsProviderResults[chosen], !chosenLines.isEmpty {
                        self.applyLyrics(chosenLines, label: chosen)
                        return
                    }
                    self.applyLyrics(lines, label: label)
                }
            },
            onSourceState: SourceStateAdapter { [weak self] source, _, state, lines in
                Task { @MainActor in
                    guard let self,
                          self.current?.id == entry.id,
                          self.lyricsRequestGeneration == requestGeneration
                    else { return }
                    self.lyricsProviderStates[source] = LyricsSourceState(state)
                    if let lines, !lines.isEmpty {
                        self.lyricsProviderResults[source] = lines
                    }
                    LyricsMemo.update(entry.id, results: self.lyricsProviderResults, states: self.lyricsProviderStates)
                }
            }
        )
    }

    private static func savedLyrics(path: String) async -> [LyricLineDto] {
        await withCheckedContinuation { continuation in
            LyricsBridge.shared.fetchEmbedded(path: path, callback: SavedLyricsAdapter {
                continuation.resume(returning: $0)
            })
        }
    }

    private func applyLyrics(_ lines: [LyricLineDto], label: String) {
        lyrics = lines
        lyricsSourceLabel = label.isEmpty ? nil : label
        lyricsLoading = false
        attemptedLyrics = true
    }

    func selectLyricsProvider(named source: String) {
        guard let lines = lyricsProviderResults[source], !lines.isEmpty,
              let entry = current else { return }
        lyricsProviderChoice = source
        Self.lyricsChoiceStore.remember(source, for: entry.id)
        lyricsRequestGeneration &+= 1
        applyLyrics(lines, label: source)
    }

    private static let lyricsChoiceStore: any LyricsChoiceStore = UbiquitousLyricsChoiceStore()
}

/// The last few tracks' lyrics for this session, so hearing a song again does
/// not query every provider again. Memory only; non-empty answers only (an
/// empty one may be a transient network failure).
@MainActor
enum LyricsMemo {
    struct Entry {
        var lines: [LyricLineDto]
        var label: String
        var results: [String: [LyricLineDto]]
        var states: [String: LyricsSourceState]
    }

    private static var entries: [String: Entry] = [:]
    private static var order: [String] = []
    private static let capacity = 48

    static func get(_ id: String) -> Entry? { entries[id] }

    static func put(_ id: String, _ entry: Entry) {
        if entries[id] == nil {
            order.append(id)
            if order.count > capacity { entries[order.removeFirst()] = nil }
        }
        entries[id] = entry
    }

    /// Late provider answers (the picker's alternatives) join a stored entry.
    static func update(_ id: String, results: [String: [LyricLineDto]], states: [String: LyricsSourceState]) {
        guard var entry = entries[id] else { return }
        entry.results = results
        entry.states = states
        entries[id] = entry
    }

    static func forget(_ id: String) {
        entries[id] = nil
        order.removeAll { $0 == id }
    }

    static func clear() {
        entries.removeAll()
        order.removeAll()
    }
}

private final class SavedLyricsAdapter: LyricsBridgeLyricsCallback, @unchecked Sendable {
    let handler: ([LyricLineDto]) -> Void
    init(_ handler: @escaping ([LyricLineDto]) -> Void) { self.handler = handler }
    func onResult(lines: [LyricLineDto]) { handler(lines) }
}
