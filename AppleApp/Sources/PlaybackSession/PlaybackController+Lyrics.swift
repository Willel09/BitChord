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

        // Local files may already contain lyrics and timings in their tags.
        let localPath = entry.isLocal && !entry.source.isEmpty && !entry.source.hasPrefix("http")
            ? entry.source : nil
        let allowNetwork = PlatformSettings.shared.getBoolean(key: "synced_lyrics", default: true)
        if !allowNetwork, localPath == nil {
            lyricsLoading = false
            attemptedLyrics = true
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
                }
            }
        )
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
