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

// Queue operations: playing a context, versions and upgrades, restoring the
// session, and editing what plays next.
extension PlaybackController {
    /// Plays `entries`, starting at `index`. Replaces the queue.
    func play(
        _ entries: [QueueEntry],
        at index: Int = 0,
        context: String? = nil,
        contextID: String? = nil,
        shuffleRequested: Bool? = nil,
        shuffleStart: Bool = false,
        boundedContext: Bool = false,
        continuationToken: String? = nil,
        installSynchronously: Bool = false
    ) {
        noteLocalIntent()
        guard entries.indices.contains(index) else { return }
        if partyTakes(.play(entries, at: index, shuffled: shuffleStart)) { return }
        let entry = entries[index]
        if boundedContext, current?.id == entry.id, playbackContextID == contextID,
           !shuffleStart, shuffleRequested == nil || shuffleRequested == shuffleEnabled,
           state == .buffering || state == .playing {
            return
        }
        // Same song already loading or playing: extra taps are from the
        // download delay, not a request to restart.
        if !boundedContext, current?.id == entry.id,
           playbackContextID == contextID,
           !shuffleStart, shuffleRequested == nil || shuffleRequested == shuffleEnabled,
           queue.filter({ $0.contextOrder != nil }).sorted(by: { ($0.contextOrder ?? 0) < ($1.contextOrder ?? 0) }).map(\.id) == entries.map(\.id),
           state == .buffering || state == .playing {
            return
        }
        let useShuffle = !DJSet.ownsContext(contextID) && (shuffleRequested ?? shuffleEnabled)
        let automix = automixSequencingEnabled(for: contextID)
        // A late fill from the previous context must not invalidate this Play request.
        smartShuffleTask?.cancel()
        smartShuffleTask = nil
        let canonicalEntries = entries.enumerated().map { offset, value in
            var value = value
            value.smartSuggestion = nil
            value.contextOrder = offset
            value.fromAutoplay = false
            return value
        }
        let (entries, index) = PlaybackQueuePolicy.start(canonicalEntries, at: index, hero: shuffleStart, shuffle: useShuffle) {
            Int.random(in: canonicalEntries.indices)
        }
        let install = { [weak self, index] (ordered: [QueueEntry]) in
            self?.installQueue(ordered, canonicalEntries: canonicalEntries, index: index, context: context,
                               contextID: contextID, useShuffle: useShuffle, boundedContext: boundedContext,
                               continuationToken: continuationToken)
        }
        // Canonical entries are already in source order. A singleton suffix
        // cannot change order either, even with smart sequencing enabled.
        guard (automix || useShuffle), entries.count - index > 2 else { install(entries); return }
        let history = ListeningStore.shared.rankingHistory()
        let order: @Sendable () -> [QueueEntry] = { [entries, index] in
            Self.orderedList(entries, after: index, automix: automix, shuffle: useShuffle, history: history)
        }
        // Connect reads playingIndex immediately to seek to the handed-off position.
        if installSynchronously { install(order()); return }
        let session = PageSession.generation()
        let revision = queueEditRevision
        pendingPlayOrder = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let ordered = await Task.detached(priority: .userInitiated, operation: order).value
            guard !Task.isCancelled, let self, self.queueEditRevision == revision,
                  session == PageSession.generation() else { return }
            self.pendingPlayOrder = nil
            install(ordered)
        }
    }

    nonisolated static func orderedList(_ entries: [QueueEntry], after index: Int, automix: Bool, shuffle: Bool,
                                        history: () -> ListeningStore.RankingHistory) -> [QueueEntry] {
        PlaybackQueuePolicy.orderList(
            entries, after: index, automix: automix, shuffle: shuffle,
            scores: automix && !shuffle ? tasteScores(entries, history: history()) : [],
            history: shuffle ? SmartShuffleBridge.recentPlays(history) : [:]
        )
    }

    private func installQueue(_ ordered: [QueueEntry], canonicalEntries: [QueueEntry], index: Int,
                              context: String?, contextID: String?, useShuffle: Bool,
                              boundedContext: Bool, continuationToken: String?) {
        contextContinuationTask?.cancel()
        contextContinuationTask = nil
        contextWindowGeneration &+= 1
        contextWindowInstalling = true
        let materialized: [QueueEntry]
        let materializedIndex: Int
        if boundedContext, contextID != nil {
            playbackContextEntries = canonicalEntries
            contextWindowEntries = ordered
            playbackContextContinuation = continuationToken
            let range = PlaybackQueueWindow.initialRange(count: ordered.count, selectedIndex: index)
            materialized = Array(ordered[range])
            materializedIndex = index - range.lowerBound
            contextWindowBaseIndex = range.lowerBound
            contextWindowCursor = range.upperBound
        } else {
            playbackContextEntries = []
            contextWindowEntries = []
            playbackContextContinuation = nil
            contextWindowCursor = 0
            contextWindowBaseIndex = 0
            materialized = ordered
            materializedIndex = index
        }
        let selected = materialized[materializedIndex]
        queue = materialized
        playbackContext = context
        playbackContextID = contextID
        // A DJ set plays in its own order; keep the user's Shuffle setting
        // for the next playlist instead of switching it off.
        if !DJSet.ownsContext(contextID) { shuffleEnabled = useShuffle }
        smartShuffleTask?.cancel()
        smartShuffleTask = nil
        suggestedIDs.removeAll()
        smartSuggestionSeeds.removeAll()
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        autoplayRefresh.invalidate()
        restoredStart = nil
        repeatAllStash = []
        repeatAllStashSeed = nil
        playingIndex = materializedIndex
        contextWindowInstalling = false
        playbackContextRevision &+= 1
        shuffleContinuationPages = 0
        fillSmartShuffle()
        startEngineIfNeeded()
        if engineLoadedId == selected.id, current?.source == selected.source, state == .playing {
            current = queue[materializedIndex]
            persistSession()
            maybeAutoplay(force: true)
            syncEngineQueueNext()
            scheduleSequencing()
            return
        }
        loadCurrent(materializedIndex)
        maintainContextWindow()
        fetchShuffleContinuationIfNeeded()
    }

    /// Shuffle over the whole playlist, not its first page.
    ///
    /// A long playlist arrives a page (~100 songs) at a time, and the rest was
    /// only fetched when the queue ran low — then appended in playlist order
    /// after the shuffled first page. So Shuffle always played the same ~100
    /// newest songs first. With Shuffle on, the remaining pages are fetched
    /// up front (small JSON pages) and each one is shuffled into the part of
    /// the list that has not played yet.
    func fetchShuffleContinuationIfNeeded() {
        // A runaway guard only (about 10,000 songs); the whole list is the point.
        let cap = 100
        guard shuffleEnabled, !DJSet.ownsContext(playbackContextID),
              shuffleContinuationPages < cap,
              playbackContextContinuation?.isEmpty == false,
              NetworkQuality.shared.connected, !OfflinePlaybackPolicy.isEnabled else { return }
        shuffleContinuationPages += 1
        fetchContextContinuation()
    }

    /// New rows from a continuation page, shuffled in with everything of the
    /// list that is not committed to play next.
    private func shuffledIntoRemainder(_ additions: [QueueEntry]) {
        let cursor = min(contextWindowCursor, contextWindowEntries.count)
        let anchor = queue.indices.contains(playingIndex) ? playingIndex : max(0, queue.count - 1)
        let mixed = PlaybackQueuePolicy.shufflingContinuation(
            queue, after: anchor, remainder: Array(contextWindowEntries[cursor...]), additions: additions,
            history: SmartShuffleBridge.recentPlays { ListeningStore.shared.rankingHistory()() }
        )
        contextWindowEntries = Array(contextWindowEntries[..<cursor]) + mixed.remainder
        if mixed.queue != queue {
            queue = mixed.queue
            queueEditRevision &+= 1
            queueUndoManager.invalidate()
            syncEngineQueueNext()
        }
    }

    var automixSequencingEnabled: Bool {
        automixSequencingEnabled(for: playbackContextID)
    }

    private func automixSequencingEnabled(for contextID: String?) -> Bool {
        // DJ sets are already sequenced into chapters. The engine can still mix every pair.
        !DJSet.ownsContext(contextID) && automixEnabled
            && PlatformSettings.shared.getBoolean(key: "automix_smart_sequence", default: true)
    }

    func isPlaybackContextActive(_ contextID: String) -> Bool {
        playbackContextState(contextID) != .inactive
    }

    func isPlaybackContextPlaying(_ contextID: String) -> Bool {
        playbackContextState(contextID) == .playing
    }

    func ownsPlaybackContextWindow(_ contextID: String) -> Bool {
        playbackContextID == contextID && !playbackContextEntries.isEmpty
            && playbackContextState(contextID) != .inactive
    }

    private func playbackContextState(_ contextID: String) -> PlaybackQueuePolicy.HeroState {
        PlaybackQueuePolicy.heroState(
            origin: playbackContextID, listID: contextID, hasQueue: !queue.isEmpty,
            stopped: state == .stopped, playingOrBuffering: state == .playing || state == .buffering
        )
    }

    func togglePlaybackContext(
        _ entries: [QueueEntry],
        at index: Int = 0,
        title: String,
        contextID: String,
        shuffleRequested: Bool? = nil,
        continuationToken: String? = nil
    ) {
        if isPlaybackContextActive(contextID) {
            togglePlayPause()
        } else {
            play(entries, at: index, context: title, contextID: contextID, shuffleRequested: shuffleRequested,
                 shuffleStart: true, boundedContext: true, continuationToken: continuationToken)
        }
    }

    /// Keeps a detail-page context rolling forward without putting the entire
    /// fetched catalogue page into the active playback queue.
    func maintainContextWindow() {
        guard !contextWindowInstalling, contextWindowGeneration > 0,
              playbackContextID != nil, !playbackContextEntries.isEmpty else { return }
        trimPlayedContextPrefix()
        let upcoming = max(0, queue.count - playingIndex - 1)
        let available = max(0, contextWindowEntries.count - contextWindowCursor)
        let append = PlaybackQueueWindow.appendCount(upcomingCount: upcoming, canonicalRemaining: available)
        if append > 0 {
            let end = contextWindowCursor + append
            queue.append(contentsOf: contextWindowEntries[contextWindowCursor..<end])
            contextWindowCursor = end
            fillSmartShuffle()
            queueEditRevision &+= 1
            syncEngineQueueNext()
            persistSession()
        }
        let remaining = max(0, contextWindowEntries.count - contextWindowCursor)
        if PlaybackQueueWindow.shouldFetchContinuation(
            upcomingCount: max(0, queue.count - playingIndex - 1),
            canonicalRemaining: remaining,
            hasContinuation: playbackContextContinuation?.isEmpty == false
        ) {
            fetchContextContinuation()
        }
    }

    private func trimPlayedContextPrefix() {
        guard repeatMode != .all, playingIndex > 1 else { return }
        let removeCount = playingIndex - 1
        let removedContextRows = queue.prefix(removeCount).filter { $0.contextOrder != nil }.count
        contextWindowInstalling = true
        queue.removeFirst(removeCount)
        playingIndex -= removeCount
        contextWindowBaseIndex += removedContextRows
        queueEditRevision &+= 1
        contextWindowInstalling = false
    }

    /// Rematerializes a prior page row when Previous crosses the retained
    /// one-row history boundary of the rolling queue.
    func prependPreviousContextEntry() -> Bool {
        guard playbackContextID != nil, contextWindowBaseIndex > 0,
              contextWindowEntries.indices.contains(contextWindowBaseIndex - 1) else { return false }
        contextWindowBaseIndex -= 1
        queue.insert(contextWindowEntries[contextWindowBaseIndex], at: 0)
        playingIndex = 0
        return true
    }

    private func fetchContextContinuation() {
        guard contextContinuationTask == nil,
              let token = playbackContextContinuation, !token.isEmpty,
              let contextID = playbackContextID else { return }
        let generation = contextWindowGeneration
        contextContinuationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for (attempt, delay) in [0, 2, 5, 15].enumerated() {
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay)) }
                    catch { return }
                }
                guard !Task.isCancelled, self.contextWindowGeneration == generation,
                      self.playbackContextID == contextID,
                      self.playbackContextContinuation == token else { return }
                do {
                    let page = try await InnertubeDetail.shared.more(token: token)
                    guard !Task.isCancelled, self.contextWindowGeneration == generation,
                          self.playbackContextID == contextID,
                          self.playbackContextContinuation == token else { return }
                    var known = Set(self.playbackContextEntries.map { $0.setVideoId ?? $0.id })
                    let fallbackArt = self.playbackContextEntries.first?.thumbnailUrl
                    var additions = page.songs.map { $0.asEntry(fallbackArt: fallbackArt) }
                        .filter { known.insert($0.setVideoId ?? $0.id).inserted }
                    let firstOrder = self.playbackContextEntries.count
                    for index in additions.indices {
                        additions[index].contextOrder = firstOrder + index
                        additions[index].fromAutoplay = false
                    }
                    self.playbackContextEntries.append(contentsOf: additions)
                    if self.shuffleEnabled, !DJSet.ownsContext(contextID), !additions.isEmpty {
                        self.shuffledIntoRemainder(additions)
                    } else {
                        self.contextWindowEntries.append(contentsOf: additions)
                    }
                    self.playbackContextContinuation = page.continuation == token || additions.isEmpty
                        ? nil : page.continuation
                    self.playbackContextRevision &+= 1
                    self.contextContinuationTask = nil
                    self.maintainContextWindow()
                    self.persistSession()
                    self.fetchShuffleContinuationIfNeeded()
                    return
                } catch {
                    self.debugLog.record("detail continuation attempt \(attempt + 1) failed; retaining playback context token")
                }
            }
            if self.contextWindowGeneration == generation { self.contextContinuationTask = nil }
        }
    }

    // ---- Revert to original / upgrade quality --------------------------------

    /// A revert is only offered for a streamed YouTube track, because a track
    /// playing off a file the listener saved is not playing a stream anything
    /// chose. There is no "original" to go back to for a local file, JioSaavn or
    /// a remote-library row: those have no YouTube upload behind them at all.
    var canRevertToOriginal: Bool {
        guard let entry = current, let id = entry.videoId, entry.source.hasPrefix("yt:") else { return false }
        return !OriginalVersion.shared.isPinned(videoId: id) && !playingYouTubesOwn
    }

    /// The way back. A pinned track is held off the automatic search on purpose,
    /// so nothing but this row will ever offer it a better copy again.
    var canUpgradeQuality: Bool {
        guard let entry = current, let id = entry.videoId, entry.source.hasPrefix("yt:") else { return false }
        return OriginalVersion.shared.isPinned(videoId: id) || playingYouTubesOwn
    }

    /// Whether the currently playing source *is* YouTube's own stream for this
    /// track, whether the listener asked for that or an upgrade failed and was
    /// put back automatically.
    ///
    /// Kept as its own question because the two rows are offered on opposite
    /// sides of it: answering both from the pin alone would offer a revert for a
    /// track already on YouTube's upload, where the row would do nothing.
    private var playingYouTubesOwn: Bool {
        guard let entry = current, let origin = resolvedOrigin[entry.id] else { return false }
        return origin == .youtube || origin == .cache
    }

    /// Sends the playing track back to YouTube's own upload and holds it there.
    ///
    /// The position is kept: a listener who dislikes a substitute wants the song
    /// from where it was, not from the top. Upstream replaces the item with a
    /// direct-YouTube one, and the hold is what makes that stick past this queue
    /// entry — otherwise the next pass round the queue starts the whole
    /// substitution search again and lands them right back on the copy they
    /// rejected.
    func revertToOriginal() {
        guard let entry = current, let id = entry.videoId, entry.source.hasPrefix("yt:") else { return }
        OriginalVersion.shared.pin(videoId: id)
        // The cached file is whichever copy was downloaded, which for a track
        // being reverted is the one they just rejected. It has to go, or the
        // resolve hands it straight back and nothing appears to happen.
        Task { await StreamFileCache.shared.forget(videoId: id) }
        QualityUpgrade.forget(id)
        debugLog.record("reverted to YouTube's own upload", about: id)
        // Aligned only when version alignment is on: with it off no alignment
        // is attempted, so the reverted cut starts from the top.
        restartCurrent(keepingPosition: smartVersionAlignment)
    }

    /// The video toggle's other half: when a song's music video is a different
    /// cut (an intro, a skit, a longer ending), the picture cannot be laid over
    /// the song's audio, so the music-video upload plays instead — picture and
    /// sound from one file, always in step. YouTube Music's Song/Video switch
    /// and upstream's version swap do the same.
    ///
    /// The upload is pinned for as long as it plays: the catalogue substitution
    /// would otherwise send a music video straight back to the audio release.
    func playVideoVersion(videoId: String, durationText: String?) {
        guard let entry = current, entry.source.hasPrefix("yt:"), entry.videoId != videoId,
              queue.indices.contains(playingIndex) else { return }
        var version = QueueEntry.youtube(
            videoId: videoId, title: entry.title, artist: entry.artist,
            thumbnailUrl: entry.thumbnailUrl, durationText: durationText, albumName: entry.albumName,
            artistId: entry.artistId, albumId: entry.albumId, fromAutoplay: entry.fromAutoplay,
            isExplicit: entry.isExplicit
        )
        version.contextOrder = entry.contextOrder
        version.smartSuggestion = entry.smartSuggestion
        songVersions[videoId] = entry
        OriginalVersion.shared.pin(videoId: videoId)
        queue[playingIndex] = version
        debugLog.record("video toggle: the music video \(videoId) plays in place of the song", about: entry.id)
        restartCurrent(keepingPosition: smartVersionAlignment)
    }

    /// Puts the song back where the video toggle had swapped in its music video.
    /// Does nothing when the playing entry is the song itself.
    func playSongVersion() {
        guard let entry = current, let song = songVersions.removeValue(forKey: entry.id),
              queue.indices.contains(playingIndex) else { return }
        OriginalVersion.shared.unpin(videoId: entry.id)
        queue[playingIndex] = song
        debugLog.record("video toggle: the song plays again in place of \(entry.id)", about: song.id)
        restartCurrent(keepingPosition: smartVersionAlignment)
    }

    /// Releases the hold and asks again, by hand, for a better copy.
    ///
    /// "By hand" is the load-bearing word: the automatic path may already have
    /// found this candidate and rejected it. This is also the only thing that
    /// clears a pin — an upgrade the app decided on by itself must never
    /// overturn a decision the listener made.
    func upgradeQuality() {
        guard let entry = current, let id = entry.videoId else { return }
        OriginalVersion.shared.unpin(videoId: id)
        QualityUpgrade.askByHand(id)
        debugLog.record("asked again for a better copy", about: id)
        restartCurrent(keepingPosition: smartVersionAlignment)
    }

    /// Reloads the playing entry so a new pin takes effect now rather than the
    /// next time the song comes round.
    func restartCurrent(keepingPosition: Bool) {
        guard queue.indices.contains(playingIndex) else { return }
        let resumeAt = keepingPosition ? position : 0
        // A restart is a new load, so the in-flight guard has to move: a resolve
        // started by the old source must not be able to `loadTrack` into the new.
        playGeneration &+= 1
        dolbyRenderer?.stop()
        dolbyRenderer = nil
        engineLoadedId = nil
        loadedSourcePath = nil
        loadedSourceHeaders = [:]
        sourceHeadersByPath.removeAll(keepingCapacity: true)
        loadCurrent(playingIndex, startAt: resumeAt)
    }

    /// What the output is, for the audio pipeline panel. Read rather than
    /// observed: a panel that has to be told the device changed would be a
    /// panel nobody trusts.
    var outputDevice: OutputDeviceRec { engine.outputDevice() }

    var outputHealth: OutputHealthRec { engine.outputHealth() }

    func persistSession() {
        guard !queue.isEmpty, queue.indices.contains(playingIndex) else { return }
        sessionWriter.schedule { [queue, playingIndex, position, repeatMode, shuffleEnabled, volume,
                                  playbackContextID, playbackContext, playbackContextEntries, contextWindowEntries,
                                  playbackContextContinuation, contextWindowCursor, contextWindowBaseIndex, duration] in
            let settings = PlatformSettings.shared
            if settings.getString(key: "last_playback_context", default: "") != (playbackContext ?? "") {
                settings.putString(key: "last_playback_context", value: playbackContext ?? "")
            }
            LastPlayed.save(
                tracks: PlaybackQueuePolicy.withoutSuggestions(queue, after: playingIndex),
                index: playingIndex, position: position, repeatMode: repeatMode,
                shuffleEnabled: shuffleEnabled, volume: volume,
                contextID: playbackContextID, contextTitle: playbackContext,
                contextEntries: playbackContextEntries, orderedContextEntries: contextWindowEntries,
                contextContinuation: playbackContextContinuation, contextCursor: contextWindowCursor,
                contextBaseIndex: contextWindowBaseIndex, duration: duration
            )
        }
    }

    /// Remember where the track at `playingIndex` was left, so the resume can
    /// only ever be applied back to it. See `restoredStart`.
    private func rememberRestoredStart(_ position: Double, of entryId: String? = nil) {
        let id = entryId
            ?? (queue.indices.contains(playingIndex) ? queue[playingIndex].id : current?.id)
        restoredStart = id.map { (entryId: $0, position: position) }
    }

    func restoreSession() {
        guard let snap = LastPlayed.load() else { return }
        let savedContext = PlatformSettings.shared.getString(key: "last_playback_context", default: "")
        playbackContext = snap.contextTitle ?? (savedContext.isEmpty ? nil : savedContext)
        playbackContextID = snap.contextID
        contextContinuationTask?.cancel()
        contextContinuationTask = nil
        contextWindowGeneration &+= 1
        contextWindowInstalling = true
        playbackContextEntries = snap.contextEntries
        contextWindowEntries = snap.orderedContextEntries
        playbackContextContinuation = snap.contextContinuation
        contextWindowCursor = min(max(0, snap.contextCursor), contextWindowEntries.count)
        contextWindowBaseIndex = min(max(0, snap.contextBaseIndex), contextWindowEntries.count)
        queue = snap.tracks
        playingIndex = snap.index
        contextWindowInstalling = false
        current = queue[snap.index]
        position = snap.position
        duration = current?.durationSeconds ?? 0
        repeatMode = snap.repeatMode
        smartShuffleEnabled = false
        shuffleEnabled = snap.shuffleEnabled
        volume = snap.volume
        repeatAllStash = []
        repeatAllStashSeed = nil
        rememberRestoredStart(snap.position, of: current?.id)
        maintainContextWindow()
        dolbyRenderer?.stop()
        dolbyRenderer = nil
        engineLoadedId = nil
        loadedSourcePath = nil
        loadedSourceHeaders = [:]
        sourceHeadersByPath.removeAll(keepingCapacity: true)
        state = .paused
        if let entry = current {
            nowPlaying.update(
                id: entry.id, title: entry.title, artist: entry.artist,
                duration: duration, artworkData: entry.artworkData,
                thumbnailUrl: entry.thumbnailUrl, isPlaying: false, position: position,
                isExplicit: entry.isExplicit
            )
            widgetPublisher.publish(entry: entry, isPlaying: false,
                                    canNext: playingIndex + 1 < queue.count,
                                    canPrevious: playingIndex > 0)
            // A restored track is paused, not unloaded: its lyric is a network
            // lookup with no audio behind it, and without it the pane claims
            // "No lyrics for this track." about a song nobody has asked yet.
            fetchLyrics(for: entry)
        }
    }

    func playNext(_ entry: QueueEntry) {
        playNext([entry])
    }

    /// A collection's "play next": the batch inserts once, in order — looping
    /// the single-entry form would insert each song in front of the one before
    /// it and the album would play next backwards.
    ///
    /// On an idle player this is still a request to play, and it starts with
    /// the collection's first track: the array lands whole at the playing
    /// slot, so `loadCurrent` picks index 0 of it.
    func playNext(_ entries: [QueueEntry]) {
        guard !entries.isEmpty else { return }
        noteLocalIntent()
        if partyTakes(.add(entries, next: true)) { return }
        let wasEmpty = queue.isEmpty
        let prepared = entries.map { entry -> QueueEntry in
            var entry = entry
            entry.smartSuggestion = nil
            entry.contextOrder = nil
            entry.fromAutoplay = false
            return entry
        }
        removeAutoplayDuplicates(matching: Set(prepared.lazy.map(\.id)))
        let at = min(playingIndex + 1, queue.count)
        queue.insert(contentsOf: prepared, at: at)
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        persistSession()
        // As `addToQueue`: "play next" on an idle player is a request to play.
        if wasEmpty, isIdle {
            playingIndex = 0
            loadCurrent(0)
            return
        }
        syncEngineQueueNext()
    }

    /// Upstream `playRadio`: seed plus related mix via `next` + QueueBuilder.
    func playRadio(_ entry: QueueEntry, context: String? = nil) {
        play([entry], at: 0, context: context)
    }

    /// SwiftUI `onMove` entry: destination is the pre-remove insertion index.
    func moveQueue(from source: IndexSet, to destination: Int) {
        guard let from = source.first else { return }
        let media3 = destination > from ? destination - 1 : destination
        moveQueueItem(from: from, to: media3)
    }

    /// Media3 `moveMediaItem(from, to)`: the item at `from` lands at `to`.
    /// Upcoming tracks only; a drag never crosses the manual/autoplay boundary.
    func moveQueueItem(from: Int, to requested: Int) {
        guard queue.indices.contains(from), from != playingIndex else { return }
        let section = autoplaySectionStart
        let inMix = from >= section
        let lo = inMix ? section : playingIndex + 1
        let hi = inMix ? queue.count : section
        guard from >= lo, from < hi || (inMix && from < queue.count) else { return }
        let maxTo = inMix ? queue.count - 1 : max(lo, hi - 1)
        var to = min(max(requested, lo), maxTo)
        if !inMix { to = min(to, hi - 1) }
        if to == from || to < lo { return }
        var copy = queue
        var item = copy.remove(at: from)
        if !inMix { item.contextOrder = nil; item.smartSuggestion = nil }
        let insertAt = min(max(to, 0), copy.count)
        copy.insert(item, at: insertAt)
        queue = copy
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        persistSession()
        syncEngineQueueNext()
    }

    /// Reorder within one visible queue tier without changing row membership
    /// or pulling a context/user row into another section.
    func moveQueueItem(from: Int, to destination: Int, within positions: [Int]) {
        guard let reordered = PlaybackQueuePolicy.reordered(
            queue, from: from, to: destination, within: positions
        ) else { return }
        queue = reordered
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        persistSession()
        syncEngineQueueNext()
    }

    /// Where AutoPlay's section begins — heading index and play-next insertion point.
    var autoplaySectionStart: Int {
        Self.autoplaySectionStart(fromAutoplay: queue.map(\.fromAutoplay), currentIndex: playingIndex)
    }

    /// First upcoming index that may be dragged in the manual section.
    var firstMovableQueueIndex: Int {
        min(playingIndex + 1, autoplaySectionStart)
    }

    static func autoplaySectionStart(fromAutoplay: [Bool], currentIndex: Int) -> Int {
        let after = min(max(currentIndex + 1, 0), fromAutoplay.count)
        if after >= fromAutoplay.count { return fromAutoplay.count }
        return (after..<fromAutoplay.count).first { fromAutoplay[$0] } ?? fromAutoplay.count
    }

    /// Upstream `addToQueue`: the item joins the end of what the *listener*
    /// queued, which outranks whatever AutoPlay lined up behind it.
    ///
    /// Adding to an idle player is also how playback *starts*. Upstream inserts
    /// into the player's own playlist, and ExoPlayer takes an item added to an
    /// empty playlist as the thing to play; the port appended to its model and
    /// called `syncEngineQueueNext`, which looks at the item *after* the
    /// playing one — and with nothing playing there is no such item. The song
    /// then simply sat there until Next was pressed.
    func addToQueue(_ entry: QueueEntry) {
        noteLocalIntent()
        if partyTakes(.add([entry], next: false)) { return }
        let wasEmpty = queue.isEmpty
        var entry = entry
        entry.smartSuggestion = nil
        entry.contextOrder = nil
        entry.fromAutoplay = false
        removeAutoplayDuplicates(matching: [entry.id])
        // Spotify's queue: songs the listener added play next, in the order
        // they were added, and the rest of the album/playlist (and then
        // AutoPlay) follows. So the row lands right after the last
        // listener-queued row, ahead of the context rows — not at the end of
        // the playlist.
        let lastUser = PlaybackQueuePolicy.upcomingIndices(queue, after: playingIndex, tier: .user).last
        let at = min((lastUser ?? playingIndex) + 1, queue.count)
        queue.insert(entry, at: at)
        queueEditRevision &+= 1
        queueUndoManager.invalidate()
        persistSession()
        if wasEmpty, isIdle {
            // Nothing was playing and nothing was queued: this is the queue.
            playingIndex = 0
            loadCurrent(0)
            return
        }
        syncEngineQueueNext()
    }

    private func removeAutoplayDuplicates(matching ids: Set<String>) {
        let duplicateIndices = queue.indices.filter {
            $0 > playingIndex && (queue[$0].fromAutoplay || queue[$0].smartSuggestion == true) && ids.contains(queue[$0].id)
        }
        guard !duplicateIndices.isEmpty else { return }
        queue.remove(atOffsets: IndexSet(duplicateIndices))
    }

    /// Nothing loaded into the engine and nothing on its way there.
    private var isIdle: Bool {
        engineLoadedId == nil && state != .playing && state != .buffering
    }

    /// Run `body` without its transport changes being reported as the listener's.
    func withLocalIntentSuppressed<T>(_ body: () -> T) -> T {
        intentSuppression += 1
        defer { intentSuppression -= 1 }
        return body()
    }

    func noteLocalIntent(_ action: StaticString = #function) {
        pendingPlayOrder?.cancel()
        pendingPlayOrder = nil
        guard intentSuppression == 0 else { return }
        LoadingMonitor.shared.noteAction(action)
        onLocalIntent?()
    }

    // MARK: - Queue parity: bulk removal with undo, section actions

    /// Removes the queue entries at `indices`, recording an undo so the
    /// listener can restore them from the notice. The current track is never
    /// removed by this path — callers filter it out, matching upstream where
    /// the playing row is not part of the removable set.
    ///
    /// Returns the undo token if a removal happened and an undo was recorded.
    @discardableResult
    func removeQueueEntriesWithUndo(at indices: IndexSet) -> String? {
        noteLocalIntent()
        let adjusted = indices.filter { $0 != playingIndex && queue.indices.contains($0) }
        guard !adjusted.isEmpty else { return nil }

        let beforeQueue = queue
        let beforePlayingIndex = playingIndex
        let beforePosition = position
        let beforeContextCursor = contextWindowCursor

        let removedIds = Set(adjusted.map { queue[$0].id })
        queue.remove(atOffsets: IndexSet(adjusted))
        removedIds.forEach { QualityUpgrade.forget($0) }
        playingIndex -= adjusted.filter { $0 < playingIndex }.count
        playingIndex = min(playingIndex, max(0, queue.count - 1))
        queueEditRevision &+= 1
        persistSession()
        syncEngineQueueNext()

        let removedCount = adjusted.count
        let token = UUID().uuidString
        let edit = QueueUndoEdit(
            token: token,
            beforeQueue: beforeQueue,
            beforePlayingIndex: beforePlayingIndex,
            beforePosition: beforePosition,
            beforeContextCursor: beforeContextCursor,
            removedCurrent: false,
            afterQueue: queue,
            afterPlayingIndex: playingIndex,
            expiresAt: Date().addingTimeInterval(QueueUndoManager.undoWindow),
            message: removedCount == 1
                ? String(localized: "Removed \(beforeQueue[adjusted.first!].title)")
                : String(localized: "Removed \(removedCount) songs")
        )
        queueUndoManager.record(edit)
        return token
    }

    /// Single-row removal with undo, mirroring upstream `removeQueueItemWithUndo`.
    @discardableResult
    func removeQueueItemWithUndo(at index: Int) -> String? {
        removeQueueEntriesWithUndo(at: IndexSet(integer: index))
    }

    /// Clears everything after the current track, with undo. Upstream's
    /// `clearUserQueueWithUndo` only clears the user-queued section; here the
    /// manual + autoplay tail is cleared together, matching the existing
    /// `clearUpcoming` semantics this wraps.
    @discardableResult
    func clearUpcomingWithUndo() -> String? {
        noteLocalIntent()
        guard playingIndex + 1 < queue.count else { return nil }

        let beforeQueue = queue
        let beforePlayingIndex = playingIndex
        let beforePosition = position
        let beforeContextCursor = contextWindowCursor

        let removed = queue[(playingIndex + 1)...]
        removed.forEach { QualityUpgrade.forget($0.id) }
        queue.removeSubrange((playingIndex + 1)...)
        queueEditRevision &+= 1
        persistSession()
        syncEngineQueueNext()

        let token = UUID().uuidString
        let edit = QueueUndoEdit(
            token: token,
            beforeQueue: beforeQueue,
            beforePlayingIndex: beforePlayingIndex,
            beforePosition: beforePosition,
            beforeContextCursor: beforeContextCursor,
            removedCurrent: false,
            afterQueue: queue,
            afterPlayingIndex: playingIndex,
            expiresAt: Date().addingTimeInterval(QueueUndoManager.undoWindow),
            message: String(localized: "Queue cleared")
        )
        queueUndoManager.record(edit)
        return token
    }

    /// Restores the queue to its state before the edit identified by `token`.
    /// Only valid while the queue still matches the post-edit snapshot; any
    /// intervening mutation invalidates the undo (checked by the manager).
    func undoQueueEdit(token: String) {
        guard let edit = queueUndoManager.consume(
            token: token,
            currentQueue: queue,
            currentPlayingIndex: playingIndex
        ) else { return }

        noteLocalIntent()
        let savedPosition = position
        queue = edit.beforeQueue
        playingIndex = edit.beforePlayingIndex
        contextWindowCursor = min(edit.beforeContextCursor, contextWindowEntries.count)
        queueEditRevision &+= 1

        // If the removed set included the current track, restore the position
        // too; otherwise leave the playhead where the listener has taken it.
        if edit.removedCurrent {
            position = edit.beforePosition
        } else {
            position = savedPosition
        }

        persistSession()
        syncEngineQueueNext()

        // The restored current entry may differ from what the engine has
        // loaded; reload if so.
        if queue.indices.contains(playingIndex), current?.id != queue[playingIndex].id {
            loadCurrent(playingIndex, startAt: position)
        }
    }

    /// Invalidates any pending queue undo. Called on queue mutations that are
    /// not themselves undoable (reorders, adds, track changes) so a stale
    /// inverse cannot be applied on top of a changed queue.
    func invalidateQueueUndo() {
        queueUndoManager.invalidate()
    }

    // MARK: - Section identity for "add all to playlist"

    /// The stable selection key for a queue row: entry id plus queue index as
    /// a tiebreaker for duplicate entries of the same song.
    func selectionKey(forQueueIndex index: Int) -> String {
        guard queue.indices.contains(index) else { return "" }
        return "\(queue[index].id)#\(index)"
    }

    /// All selection keys currently valid in the queue, for pruning stale
    /// selections after a mutation.
    var allSelectionKeys: Set<String> {
        Set(queue.indices.map { selectionKey(forQueueIndex: $0) })
    }

    /// The queue entries in a section, for "add all to playlist". Sections
    /// match the UI: history, user queue, context, and AutoPlay upcoming.
    enum QueueSection: Sendable {
        case history
        case manual
        case context
        case autoplay
    }

    func entries(in section: QueueSection) -> [QueueEntry] {
        switch section {
        case .history:
            guard playingIndex > 0 else { return [] }
            return Array(queue.prefix(min(playingIndex, queue.count)))
        case .manual:
            return PlaybackQueuePolicy.upcomingIndices(queue, after: playingIndex, tier: .user).map { queue[$0] }
        case .context:
            // Smart Shuffle's picks are not part of the list being played.
            return PlaybackQueuePolicy.listIndices(queue, after: playingIndex).map { queue[$0] }
        case .autoplay:
            return PlaybackQueuePolicy.upcomingIndices(queue, after: playingIndex, tier: .autoplay).map { queue[$0] }
        }
    }
}

// MARK: - The queue as the Mac's Now Playing shows it

#if os(macOS)
extension PlaybackController {
    func shareQueueWithSystem() {
        nowPlaying.systemQueue.rows = { [weak self] offsets in self?.systemQueueRows(offsets) ?? (0, []) }
        nowPlaying.systemQueue.play = { [weak self] id in self?.playSystemQueueRow(id) ?? false }
    }

    func systemQueueChanged() {
        nowPlaying.systemQueue.changed()
    }

    /// `queue` is already in playing order, shuffled or not.
    private func systemQueueRows(_ offsets: ClosedRange<Int>) -> (first: Int, rows: [SystemPlaybackQueue.Row]) {
        guard current != nil, queue.indices.contains(playingIndex) else { return (0, []) }
        let lower = max(offsets.lowerBound, -playingIndex)
        let upper = min(offsets.upperBound, queue.count - 1 - playingIndex)
        guard lower <= upper else { return (0, []) }
        let ids = systemQueueIDs(through: playingIndex + upper)
        let rows = (playingIndex + lower ... playingIndex + upper).map { index in
            let entry = queue[index]
            return SystemPlaybackQueue.Row(
                id: ids[index], key: entry.id, title: entry.title, artist: entry.artist,
                album: entry.albumName, duration: entry.durationSeconds, isExplicit: entry.isExplicit,
                artworkData: entry.artworkData, artworkURL: entry.thumbnailUrl)
        }
        return (lower, rows)
    }

    /// One identifier per row, stable while the rows ahead of it stay put.
    private func systemQueueIDs(through last: Int) -> [String] {
        var seen: [String: Int] = [:]
        return queue.prefix(last + 1).map { entry in
            let copy = seen[entry.id, default: 0]
            seen[entry.id] = copy + 1
            return "\(copy):\(entry.id.prefix(480))"
        }
    }

    private func playSystemQueueRow(_ id: String) -> Bool {
        guard !queue.isEmpty,
              let index = systemQueueIDs(through: queue.count - 1).firstIndex(of: id) else { return false }
        playQueueItem(at: index)
        return true
    }
}
#else
extension PlaybackController {
    func systemQueueChanged() {}
}
#endif
