import Foundation
import BitChordShared
import os
#if os(iOS)
import UIKit
#if DEBUG
import AVFoundation
#endif
#else
import AppKit
#endif

// Autoplay: recommendations, taste scores, Smart Sequencing and presence.
extension PlaybackController {
    /// Fill ahead in small batches without delaying playback or changing the saved playlist.
    func fillSmartShuffle() {
        guard !DJSet.ownsContext(playbackContextID), !OfflinePlaybackPolicy.isEnabled,
              smartShuffleEnabled, smartShuffleTask == nil, NetworkQuality.shared.connected,
              queue.indices.contains(playingIndex) else { return }
        let ahead = queue.dropFirst(playingIndex)
        guard ahead.filter({ $0.smartSuggestion == true }).count < 3 else { return }
        let last = ahead.lastIndex { $0.smartSuggestion == true }
        let originals = ahead[(last.map { $0 + 1 } ?? playingIndex)...].filter { $0.contextOrder != nil }
        guard originals.count >= 3,
              let seedEntry = originals.first(where: { self.youtubeVideoID(for: $0) != nil }),
              let seed = self.youtubeVideoID(for: seedEntry) else { return }
        let because = SmartSuggestionSeed(title: seedEntry.title, artist: seedEntry.artist)
        let session = PageSession.generation()
        let generation = contextWindowGeneration
        smartShuffleTask = Task { [weak self] in
            let songs = await PlaylistSuggestions.radio(videoId: seed)
            guard let self, !Task.isCancelled else { return }
            self.smartShuffleTask = nil
            guard self.smartShuffleEnabled, generation == self.contextWindowGeneration,
                  session == PageSession.generation() else { return }
            let candidates = songs.filter { !$0.isVideo && !$0.videoId.isEmpty && !self.suggestedIDs.contains($0.videoId) }
                .map { $0.asEntry() }
            let mixed = PlaybackQueuePolicy.interleaved(self.queue, from: self.playingIndex,
                                                       candidates: candidates, excluding: self.playbackContextEntries)
            guard mixed.count > self.queue.count else { return }
            let added = mixed.filter { $0.smartSuggestion == true && !self.suggestedIDs.contains($0.id) }.map(\.id)
            for id in added where self.smartSuggestionSeeds[id] == nil { self.smartSuggestionSeeds[id] = because }
            self.suggestedIDs.formUnion(added)
            self.queue = mixed
            self.queueEditRevision &+= 1
            self.queueUndoManager.invalidate()
            self.syncEngineQueueNext()
            self.scheduleSequencing()
        }
    }

    /// The queue is a promise: once a recommendation is in it, it stays where
    /// it is until the listener plays, skips, moves or removes it. What the
    /// listener does — a skip, a like, a new pick — steers the *next* fill,
    /// because the next fill is seeded from whatever is playing then. It never
    /// rewrites the fill already shown.
    func maybeAutoplay(force: Bool = false, lowWaterRefill: Bool = false) {
        // A party plays the party's queue, never a mix of this device's own.
        guard NetworkQuality.shared.connected, partyPress == nil else { return }
        if force {
            // A forced fill tops the tail up to its target; it does not replace it.
            guard PlaybackQueuePolicy.fillRoom(queue, after: playingIndex) > 0 else { return }
        }
        let due = force || (lowWaterRefill && PlaybackQueuePolicy.shouldRefillAutoplay(
            upcomingCount: queue.count - playingIndex - 1
        ))
        guard due else { return }
        guard let context = recommendationContext else {
            if autoplayEnabled {
                PlaybackDebugLog.shared.record(
                    "autoplay: no context (repeatAll=\(repeatMode == .all) state=\(state) youtube=\(current.flatMap { youtubeVideoID(for: $0) } != nil))",
                    about: current?.id
                )
            }
            return
        }
        guard let request = autoplayRefresh.begin(context, force: force) else { return }
        let videoId = String(context.source.dropFirst(3))
        PlaybackDebugLog.shared.record("autoplay: fill requested (force=\(force) count=\(queue.count) index=\(playingIndex))", about: current?.id)
        fetchRecommendations(videoId: videoId) { [weak self] json, _ in
            Task { @MainActor in
                guard let self else { return }
                guard let json else {
                    PlaybackDebugLog.shared.record("autoplay: recommendations fetch returned nothing", about: videoId)
                    return
                }
                let explicit = await Task.detached(priority: .utility) {
                    (try? JSONDecoder().decode([SongDTO].self, from: Data(json.utf8)))?
                        .first { $0.videoId == videoId }?.isExplicit
                }.value
                if let explicit { self.enrichExplicitMetadata(videoId: videoId, isExplicit: explicit) }
                guard let currentContext = self.recommendationContext,
                      self.autoplayRefresh.accepts(request, current: currentContext) else {
                    let now = self.recommendationContext
                    let retry = self.autoplayRefresh.shouldRetry(request)
                    PlaybackDebugLog.shared.record(
                        "autoplay: fill discarded (state=\(self.state) context=\(now != nil) source=\(now?.source == context.source) index=\(now?.index == context.index) playGen=\(now?.playbackGeneration == context.playbackGeneration) queueRev=\(now?.queueEditRevision == context.queueEditRevision) session=\(now?.sessionGeneration == context.sessionGeneration)) retry=\(retry)",
                        about: videoId
                    )
                    if retry {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(2))
                            self?.maybeAutoplay(force: true)
                        }
                    }
                    return
                }
                // Fills only ever append. Anything already queued — list rows,
                // the listener's own additions, earlier recommendations — keeps
                // its place.
                let kept = self.queue
                guard kept.indices.contains(self.playingIndex) else { return }
                let room = PlaybackQueuePolicy.fillRoom(kept, after: self.playingIndex)
                guard room > 0 || !force else { return }
                // QueueBuilder reads the final existing entry as the station seed.
                // Its filtering snapshot ends with the current song; actual queue
                // positions and manual/list priority are unchanged.
                let filteringEntries = kept.enumerated().filter { $0.offset != self.playingIndex }.map(\.element) + [kept[self.playingIndex]]
                let existingSongs = filteringEntries.map { $0.asSongJSON(videoIDOverride: self.youtubeVideoID(for: $0)) }
                let history = ListeningStore.shared.rankingHistory()
                let ordered = await Task.detached(priority: .utility) { () -> [QueueEntry] in
                    let existing = (try? JSONEncoder().encode(existingSongs))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                    let extraJson = QueueBuilderBridge.shared.extendJson(
                        existingJson: existing, candidatesJson: json,
                        limit: Int32(max(room, PlaybackQueuePolicy.autoplayRefillThreshold))
                    )
                    guard let data = extraJson.data(using: .utf8),
                          let songs = try? JSONDecoder().decode([SongDTO].self, from: data) else {
                        PlaybackDebugLog.shared.record("autoplay: queue builder returned unreadable JSON", about: videoId)
                        return []
                    }
                    var known = Set(kept.map(\.id))
                    let extras = songs.filter { known.insert($0.videoId).inserted }.map {
                        var entry = QueueEntry.youtube(
                            videoId: $0.videoId, title: $0.title, artist: $0.artist,
                            thumbnailUrl: $0.thumbnailUrl, durationText: $0.durationText,
                            albumName: $0.albumName, artistId: $0.artistId, albumId: $0.albumId,
                            fromAutoplay: true, isExplicit: $0.isExplicit
                        )
                        // Keeps another recording from standing in for a video.
                        entry.isVideo = $0.isVideo ?? false
                        return entry
                    }
                    // Ordered by taste once, as a batch, before anyone has seen it.
                    guard !extras.isEmpty else { return [] }
                    let scores = Self.tasteScores(extras, history: history())
                    return PlaybackQueuePolicy.ranked(Array(extras.indices), scores: scores).map { extras[$0] }
                }.value
                guard let latest = self.recommendationContext,
                      self.autoplayRefresh.accepts(request, current: latest),
                      self.queue.elementsEqual(kept, by: { $0.id == $1.id }) else { return }
                PlaybackDebugLog.shared.record("autoplay: \(ordered.count) appended (room=\(room))", about: videoId)
                guard !ordered.isEmpty else { return }
                self.autoplayRefresh.noteFilled()
                self.queue = PlaybackQueuePolicy.appendingFill(self.queue, extras: ordered)
                self.persistSession()
                self.syncEngineQueueNext()
                self.scheduleSequencing()
            }
        }
    }

    private func fetchRecommendations(videoId: String, response: @escaping (String?, String?) -> Void) {
        #if DEBUG
        if let recommendationFetchOverride { recommendationFetchOverride(videoId, response); return }
        #endif
        AutoPlayBridge.shared.related(videoId: videoId, callback: AutoPlayAdapter(response))
    }

    nonisolated static func tasteScores(_ entries: [QueueEntry], history: ListeningStore.RankingHistory, transitionFits: [Int: Double] = [:]) -> [Double] {
        let taste = history.summary()
        let lastPlayed = history.lastPlayedByTrack()
        let now = Date().timeIntervalSince1970 * 1000
        return entries.enumerated().map { index, entry in
            let primaryArtist = ListeningStore.primaryArtist(entry.artist) ?? entry.artist
            let artistRank = taste.artists.firstIndex {
                $0.name.caseInsensitiveCompare(primaryArtist) == .orderedSame
            }
            let artistAffinity = artistRank.map { max(0, 1.0 - Double($0) / 10.0) } ?? 0
            let artistGenres = history.genres[primaryArtist] ?? []
            let genreRank = taste.genres.firstIndex { genre in
                artistGenres.contains { $0.caseInsensitiveCompare(genre.name) == .orderedSame }
            }
            let genreAffinity = genreRank.map { max(0, 1.0 - Double($0) / 10.0) } ?? 0
            return PlaybackQueuePolicy.score(
                transitionFit: transitionFits[index], affinity: max(artistAffinity, genreAffinity),
                playedAt: lastPlayed[entry.id], now: now
            )
        }
    }

    /// Re-sequence one bounded list window and settle each recommendation batch.
    func scheduleSequencing() {
        sequencingTask?.cancel()
        sequencingGeneration &+= 1
        guard automixSequencingEnabled, let current else { return }
        let generation = sequencingGeneration
        let snapshot = queue
        let index = playingIndex
        let playbackGeneration = playGeneration
        let sessionGeneration = PageSession.generation()
        let currentPath = loadedSourcePath
        let fade = Double(PlatformSettings.shared.getInt(key: "crossfade_seconds", default: 0))
        let skipVocals = automixPerformanceMode == "EFFICIENT"
        // A shuffled list keeps its shuffle; only AutoPlay's tail is sequenced then.
        let listPositions = shuffleEnabled ? [] : PlaybackQueuePolicy.rollingListWindow(snapshot, after: index)
        let autoplayPositions = PlaybackQueuePolicy.autoplayIndices(snapshot, after: index).filter {
            $0 > index + PlaybackQueuePolicy.committedRows && !settledAutoplayIds.contains(snapshot[$0].id)
        }
        guard listPositions.count > 1 || autoplayPositions.count > 1 else { return }
        // Taste/freshness is the fallback and stable tie-break. Sequencing never
        // resolves a stream: it analyzes only local or completed cached files.
        let history = ListeningStore.shared.rankingHistory()
        sequencingTask = Task(priority: .utility) { [weak self] in
            // Settle first: a burst of skips or queue edits reschedules this
            // every second, and each run used to start fresh beat analyses
            // that the next skip threw away (the native pass cannot be
            // cancelled mid-file).
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { PowerDiagnostics.shared.note(.sequencerDeferred); return }
            let fallback = await Task.detached(priority: .utility) {
                Self.tasteScores(snapshot, history: history())
            }.value
            guard !Task.isCancelled else { return }
            PowerDiagnostics.shared.note(.sequencerRun)
            // Ranking by transition fit is optional work beyond the two
            // committed rows (which the engine analyses on its own). It runs
            // in full only when the governor allows batch analysis (charging,
            // or on battery above half, cool, on screen); otherwise only the
            // first two candidates are analysed, and none under Low Power Mode
            // or serious heat, or in the background on battery. Taste order
            // covers the rest, as it always did for files that are not cached.
            let governor = AnalysisResourceGovernor.shared
            let backgroundOnBattery = MusicUnderstandingAnalyzer.isBackgrounded && !governor.snapshot.isCharging
            let candidateCap = governor.budget.allowSpeculativeLookahead == 0 || AutomixModelLoader.beatFallbackActive
                || backgroundOnBattery ? 0 : (governor.allowsBatchAnalysis ? 12 : 2)
            var transitionFits: [Int: Double] = [:]
            var analyzedChain: [Int] = []
            var analyzedTracks = 0
            var analyzedBytes: Int64 = 0
            var skippedForBudget = 0
            let analysisByteBudget: Int64 = 512 * 1024 * 1024

            if candidateCap > 0, let currentPath, FileManager.default.fileExists(atPath: currentPath), listPositions.count > 1 {
                var candidates: [(position: Int, path: String, text: String)] = []
                for position in PlaybackQueuePolicy.ranked(listPositions, scores: fallback) {
                    if Task.isCancelled { return }
                    let entry = snapshot[position]
                    let path: String?
                    if entry.isLocal, FileManager.default.fileExists(atPath: entry.source) {
                        path = entry.source
                    } else if entry.source.hasPrefix("yt:"), let id = entry.videoId {
                        path = await StreamFileCache.shared.path(for: id, allowGrowing: false)
                    } else {
                        path = nil
                    }
                    guard let path, FileManager.default.fileExists(atPath: path),
                          let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber else { continue }
                    let bytes = size.int64Value
                    guard bytes > 0, bytes <= analysisByteBudget - analyzedBytes else {
                        skippedForBudget += 1
                        continue
                    }
                    analyzedBytes += bytes
                    candidates.append((position, path, entry.itemText))
                    if candidates.count >= candidateCap { break }
                }

                analyzedTracks = candidates.count
                PowerDiagnostics.shared.note(.rankedCandidates, count: candidates.count)
                var remaining = candidates
                var previousPath = currentPath
                var previousText = current.itemText
                while !remaining.isEmpty {
                    if Task.isCancelled { return }
                    let ranked = await AutomixQueueRanker.shared.rank(
                        currentPath: previousPath,
                        candidatePaths: remaining.map(\.path),
                        currentText: previousText,
                        candidateTexts: remaining.map(\.text),
                        crossfadeSeconds: fade, skipVocals: skipVocals
                    )
                    var rankOrder: [Int] = []
                    for raw in ranked {
                        let candidateIndex = Int(raw)
                        guard remaining.indices.contains(candidateIndex) else { continue }
                        rankOrder.append(candidateIndex)
                    }
                    guard let selectedIndex = rankOrder.first else { break }
                    let selected = remaining.remove(at: selectedIndex)
                    analyzedChain.append(selected.position)
                    previousPath = selected.path
                    previousText = selected.text
                }
            }

            if let currentPath, FileManager.default.fileExists(atPath: currentPath) {
                for positions in [Array(autoplayPositions.prefix(candidateCap))] {
                    var paths: [String] = []
                    var texts: [String] = []
                    var available: [Int] = []
                    for position in positions {
                        if Task.isCancelled { return }
                        let entry = snapshot[position]
                        let path: String?
                        if entry.isLocal, FileManager.default.fileExists(atPath: entry.source) {
                            path = entry.source
                        } else if entry.source.hasPrefix("yt:"), let id = entry.videoId {
                            path = await StreamFileCache.shared.path(for: id)
                        } else { path = nil }
                        if let path, FileManager.default.fileExists(atPath: path) {
                            paths.append(path)
                            texts.append(entry.itemText)
                            available.append(position)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    if paths.count > 1 {
                        PowerDiagnostics.shared.note(.rankedCandidates, count: paths.count)
                        let ranked = await AutomixQueueRanker.shared.rank(
                            currentPath: currentPath, candidatePaths: paths,
                            currentText: current.itemText, candidateTexts: texts,
                            crossfadeSeconds: fade, skipVocals: skipVocals
                        )
                        for (rank, value) in ranked.enumerated() {
                            let candidate = Int(value)
                            if available.indices.contains(candidate) {
                                transitionFits[available[candidate]] = 1 - Double(rank) / Double(max(1, available.count - 1))
                            }
                        }
                    }
                }
            }
            if !listPositions.isEmpty {
                PlaybackDebugLog.shared.record(
                    "AutoMix list window rows=\(listPositions.count) analyzedTracks=\(analyzedTracks) candidateBytes=\(analyzedBytes) networkBytes=0 budgetSkipped=\(skippedForBudget) cap=\(candidateCap)"
                )
            }
            let scores = transitionFits.isEmpty || autoplayPositions.isEmpty ? fallback : await Task.detached(priority: .utility) { [transitionFits] in
                Self.tasteScores(snapshot, history: history(), transitionFits: transitionFits)
            }.value
            guard let self, !Task.isCancelled, self.sequencingGeneration == generation,
                  self.automixSequencingEnabled, self.queue == snapshot, self.playingIndex == index,
                  self.playGeneration == playbackGeneration, self.current?.id == current.id,
                  PageSession.generation() == sessionGeneration else { return }
            self.settledAutoplayIds.formUnion(autoplayPositions.map { snapshot[$0].id })
            var ordered = snapshot
            let analyzedPositions = analyzedChain.sorted()
            ordered = PlaybackQueuePolicy.replacing(
                ordered, at: analyzedPositions, with: analyzedChain.map { snapshot[$0] }
            )
            ordered = PlaybackQueuePolicy.replacing(
                ordered, at: autoplayPositions,
                with: PlaybackQueuePolicy.ranked(autoplayPositions, scores: scores).map { snapshot[$0] }
            )
            guard ordered != self.queue else { return }
            self.queue = ordered
            self.persistSession()
            self.syncEngineQueueNext()
        }
    }

    /// Clears AutoPlay's tail for the duration of repeat-all, keeping it to put back.
    func stashAutoplayTracks() {
        if !repeatAllStash.isEmpty { return }
        let seed = current?.id
        var kept: [QueueEntry] = []
        var dropped: [QueueEntry] = []
        for (i, entry) in queue.enumerated() {
            // Never pull the playing item or anything before it out of the loop.
            if i <= playingIndex || !entry.fromAutoplay {
                kept.append(entry)
            } else {
                dropped.append(entry)
            }
        }
        guard !dropped.isEmpty else { return }
        queue = kept
        repeatAllStash = dropped
        repeatAllStashSeed = seed
        persistSession()
    }

    /// Puts the stashed AutoPlay tracks back when repeat-all ends.
    func restoreAutoplayTracks() {
        let stashed = repeatAllStash
        let seed = repeatAllStashSeed
        repeatAllStash = []
        repeatAllStashSeed = nil
        guard !stashed.isEmpty, autoplayEnabled else { return }
        guard current?.id == seed else { return }
        let present = Set(queue.map(\.id))
        let restored = stashed.filter { !present.contains($0.id) }
        guard !restored.isEmpty else { return }
        queue.append(contentsOf: restored)
        persistSession()
    }

    private func enrichExplicitMetadata(videoId: String, isExplicit: Bool) {
        guard current?.videoId == videoId, current?.isExplicit == nil else { return }
        if queue.indices.contains(playingIndex), queue[playingIndex].videoId == videoId {
            queue[playingIndex].isExplicit = isExplicit
            current = queue[playingIndex]
        } else {
            current?.isExplicit = isExplicit
        }
        persistSession()
        nowPlaying.updateAuxiliaryMetadata(
            isExplicit: isExplicit,
            canvasURL: canvasURL,
            canvasFallbackURL: canvasFallbackURL,
            canvasSquareURL: canvasSquareURL,
            canvasBackdropURL: canvasBackdropURL
        )
        if let entry = current {
            widgetPublisher.publish(
                entry: entry, isPlaying: isPlaying,
                canNext: playingIndex + 1 < queue.count,
                canPrevious: playingIndex > 0
            )
        }
    }

    private struct SongDTO: Codable {
        let videoId: String
        let title: String
        let artist: String
        let thumbnailUrl: String?
        let durationText: String?
        let albumName: String?
        let artistId: String?
        let albumId: String?
        let isExplicit: Bool?
        let isVideo: Bool?
    }

    func publishPresence() {
        guard PlatformSettings.shared.getBoolean(key: "discord_rpc_enabled", default: true) else { return }
        guard let current else { return }
        let speed = PlatformSettings.shared.getFloat(key: "playback_speed", default: 1)
        let videoId = current.source.hasPrefix("yt:") ? String(current.source.dropFirst(3)) : nil
        DiscordGateway.shared.updatePresence(
            title: current.title, artist: current.artist, album: current.albumName,
            positionMs: Swift.Int64(position * 1000), durationMs: Swift.Int64(duration * 1000),
            speed: speed, videoId: videoId
        )
    }

    // ---- Quality upgrade / Automix UI state ---------------------------------
}
