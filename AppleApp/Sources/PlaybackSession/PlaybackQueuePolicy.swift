import Foundation

/// Queue transformations share one boundary: played rows stay put, manual rows
/// keep their slots, and recommendations remain a separate tail.
enum PlaybackQueuePolicy {
    enum HeroState { case inactive, playing, paused }

    /// Upstream's three upcoming queue tiers. Context rows come from the active
    /// album/playlist; user rows were explicitly queued by the listener.
    enum QueueTier: Equatable, Sendable { case user, context, autoplay }

    static func tier(of entry: QueueEntry) -> QueueTier {
        if entry.fromAutoplay { return .autoplay }
        return entry.contextOrder == nil && entry.smartSuggestion != true ? .user : .context
    }

    /// Classify every upcoming row independently, as upstream's `splitQueue`
    /// does. A recommendation early in the timeline must not capture later
    /// user or context rows into the AutoPlay section.
    static func upcomingIndices(_ queue: [QueueEntry], after index: Int, tier: QueueTier) -> [Int] {
        queue.indices.filter { position in
            position > index && PlaybackQueuePolicy.tier(of: queue[position]) == tier
        }
    }

    /// Source-only section titles, matching upstream's `queue_from_*` labels.
    static func sourceTitle(for tier: QueueTier, context: String? = nil) -> String {
        switch tier {
        case .user:
            return String(localized: "From Queue")
        case .autoplay:
            return String(localized: "From AutoPlay")
        case .context:
            let name = displayContext(context?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            return name.isEmpty ? String(localized: "From Queue") : String(localized: "From \(name)")
        }
    }

    /// The app's own context names are stored and compared in English; translate
    /// them for display only. Playlist, album and shelf names pass through.
    static func displayContext(_ context: String) -> String {
        switch context {
        case "On Device": String(localized: "On Device")
        case "Downloads": String(localized: "Downloads")
        case "Songs": String(localized: "Songs")
        case "Library": String(localized: "Library")
        case "Recently Played": String(localized: "Recently Played")
        case "Recents": String(localized: "Recents")
        case "Search": String(localized: "Search")
        case "Listen together": String(localized: "Listen together")
        case "Unknown artist": String(localized: "Unknown artist")
        default: context
        }
    }

    static let autoplayRefillThreshold = 3
    /// How many recommendations the tail is topped up to.
    static let autoplayTarget = 8
    /// Upcoming rows nothing automatic may move: the listener can see them.
    static let committedRows = 2
    /// Rows after the committed queue that can be reconsidered by AutoMix.
    static let sequencingWindowRows = 10

    static func shouldRefillAutoplay(upcomingCount: Int) -> Bool {
        upcomingCount < autoplayRefillThreshold
    }

    static func heroState(
        origin: String?, listID: String, hasQueue: Bool, stopped: Bool, playingOrBuffering: Bool
    ) -> HeroState {
        guard origin == listID, hasQueue, !stopped else { return .inactive }
        return playingOrBuffering ? .playing : .paused
    }

    static func listIndices(_ queue: [QueueEntry], after index: Int) -> [Int] {
        upcomingIndices(queue, after: index, tier: .context).filter { queue[$0].smartSuggestion != true }
    }

    /// Only the playlist Play action rolls a seed. Explicit selections keep their prefix.
    static func start(_ entries: [QueueEntry], at index: Int, hero: Bool, shuffle: Bool,
                      seed: () -> Int) -> ([QueueEntry], Int) {
        guard shuffle else { return (entries, index) }
        // A tapped song plays first and the whole rest of the list is
        // shuffled after it. Starting at its own position shuffled only the
        // songs below it; the ones above sat in the played part, never heard.
        return (startingWith(entries, seed: hero ? seed() : index), 0)
    }

    static func withoutSuggestions(_ queue: [QueueEntry], after index: Int) -> [QueueEntry] {
        queue.prefix(index + 1) + queue.dropFirst(index + 1).filter { $0.smartSuggestion != true }
    }

    /// Suggestions belong to the context but never consume a canonical playlist slot.
    static func interleaved(_ queue: [QueueEntry], from index: Int, candidates: [QueueEntry],
                            excluding originals: [QueueEntry]) -> [QueueEntry] {
        guard queue.indices.contains(index) else { return queue }
        var known = Set(originals.lazy.map(\.id))
        known.formUnion(queue.lazy.map(\.id))
        var incoming = candidates.filter { known.insert($0.id).inserted }.makeIterator()
        let last = queue.indices.last { $0 >= index && queue[$0].smartSuggestion == true }
        let start = last.map { $0 + 1 } ?? index
        var result = Array(queue.prefix(start))
        var count = 0
        for row in queue.dropFirst(start) {
            result.append(row)
            guard row.contextOrder != nil else { continue }
            count += 1
            if count == 3, var suggestion = incoming.next() {
                suggestion.smartSuggestion = true
                suggestion.contextOrder = nil
                suggestion.fromAutoplay = false
                result.append(suggestion)
                count = 0
            }
        }
        return result
    }

    /// The visible lead-in is fixed; only a bounded list window after it rolls.
    static func rollingListWindow(_ queue: [QueueEntry], after index: Int) -> [Int] {
        listIndices(queue, after: index)
            .filter { $0 > index + committedRows }
            .prefix(sequencingWindowRows)
            .map { $0 }
    }

    static func autoplayIndices(_ queue: [QueueEntry], after index: Int) -> [Int] {
        upcomingIndices(queue, after: index, tier: .autoplay)
    }

    /// A Shuffle hero picks a seed without losing the earlier list tracks. Row
    /// selections keep their selected index and the existing played prefix.
    static func startingWith(_ queue: [QueueEntry], seed: Int) -> [QueueEntry] {
        guard queue.indices.contains(seed) else { return queue }
        return [queue[seed]] + queue.enumerated().filter { $0.offset != seed }.map(\.element)
    }

    static func orderList(
        _ queue: [QueueEntry], after index: Int, automix: Bool, shuffle: Bool, scores: [Double],
        history: [String: Double] = [:]
    ) -> [QueueEntry] {
        let positions = listIndices(queue, after: index)
        let ordered: [Int]
        // Shuffle wins over AutoMix's sequencing: ranking by taste put the
        // favourite artist's songs first, in one block, and called it shuffle.
        if shuffle {
            ordered = smartShuffled(positions, in: queue, after: index, history: history)
        } else if automix {
            ordered = ranked(positions, scores: scores)
        } else {
            ordered = positions.sorted { (queue[$0].contextOrder ?? 0) < (queue[$1].contextOrder ?? 0) }
        }
        return replacing(queue, at: positions, with: ordered.map { queue[$0] })
    }

    /// Shuffle over a playlist that arrives a page at a time: the new rows and
    /// every list row not yet committed (queued or still waiting) are shuffled
    /// together, so the next songs can come from any page, not only the first.
    static func shufflingContinuation(
        _ queue: [QueueEntry], after index: Int, remainder: [QueueEntry], additions: [QueueEntry],
        history: [String: Double] = [:]
    ) -> (queue: [QueueEntry], remainder: [QueueEntry]) {
        let movable = listIndices(queue, after: index).filter { $0 > index + committedRows }
        let combined = queue + remainder + additions
        let positions = movable + Array(queue.count..<combined.count)
        let ordered = smartShuffled(positions, in: combined, after: index, history: history).map { combined[$0] }
        return (replacing(queue, at: movable, with: Array(ordered.prefix(movable.count))),
                Array(ordered.dropFirst(movable.count)))
    }

    /// What the spread-aware shuffle reads from one row (artist/album, and whether
    /// it was heard recently). Short keys match the shared module's JSON bridge.
    struct ShuffleRow: Encodable, Equatable, Sendable {
        var a: String
        var ai: String?
        var al: String?
        var ali: String?
        var r: Bool = false
        /// Latest play anywhere in the app, unix seconds; 0 = never played.
        var p: Double = 0

        init(_ entry: QueueEntry, recent: Bool = false, lastPlayed: Double = 0) {
            a = entry.artist
            ai = entry.artistId
            al = entry.albumName
            ali = entry.albumId
            r = recent
            p = lastPlayed
        }
    }

    /// Set by the app to the shared module's smart shuffle. Returns the new
    /// order as indices into its first argument, or nil when it cannot answer;
    /// nil (and an unset provider) fall back to a plain shuffle.
    nonisolated(unsafe) static var smartOrderProvider: (@Sendable (_ rows: [ShuffleRow], _ before: [ShuffleRow]) -> [Int]?)?

    /// Spread-aware shuffle of the given queue slots: no same artist back to
    /// back, albums spread, tracks already played this session kept out of the
    /// opening. The played prefix (up to [index]) supplies the recent ids and
    /// the tracks directly ahead of the shuffled part. Always a permutation.
    static func smartShuffled(_ positions: [Int], in queue: [QueueEntry], after index: Int, history: [String: Double]) -> [Int] {
        guard positions.count > 1 else { return positions }
        let played = queue.indices.contains(index) ? Array(queue[...index]) : []
        let recent = Set(played.map(\.id))
        let rows = positions.map {
            ShuffleRow(queue[$0], recent: recent.contains(queue[$0].id), lastPlayed: history[queue[$0].id] ?? 0)
        }
        // Whatever is fixed directly ahead of the first shuffled slot: the playing
        // track and any Play Next / manual rows queued after it.
        let ahead = positions.first.map { Array(queue[..<$0]) } ?? played
        let before = ahead.suffix(4).map { ShuffleRow($0) }
        return shuffled(positions, rows: rows, before: before)
    }

    /// The provider's answer when it is a valid permutation of [positions],
    /// otherwise a plain shuffle.
    static func shuffled(_ positions: [Int], rows: [ShuffleRow], before: [ShuffleRow]) -> [Int] {
        guard let provider = smartOrderProvider,
              let order = provider(rows, before),
              order.count == positions.count,
              Set(order).count == order.count,
              order.allSatisfy({ positions.indices.contains($0) })
        else { return positions.shuffled() }
        return order.map { positions[$0] }
    }

    static func ranked(_ positions: [Int], scores: [Double]) -> [Int] {
        positions.sorted {
            let left = scores.indices.contains($0) ? scores[$0] : 0
            let right = scores.indices.contains($1) ? scores[$1] : 0
            return left == right ? $0 < $1 : left > right
        }
    }

    static func replacing(_ queue: [QueueEntry], at positions: [Int], with entries: [QueueEntry]) -> [QueueEntry] {
        var result = queue
        for (position, entry) in zip(positions, entries) { result[position] = entry }
        return result
    }

    /// Reorder one row among the visible positions of a single queue tier.
    /// `destination` is the row's final position in `positions`, not a raw
    /// timeline index. Other tiers keep their slots and every row keeps its
    /// tier metadata, including a context row's `contextOrder`.
    static func reordered(
        _ queue: [QueueEntry], from: Int, to destination: Int, within positions: [Int]
    ) -> [QueueEntry]? {
        guard queue.indices.contains(from),
              positions == positions.sorted(),
              Set(positions).count == positions.count,
              positions.allSatisfy({ queue.indices.contains($0) }),
              let fromPosition = positions.firstIndex(of: from),
              positions.indices.contains(destination),
              fromPosition != destination
        else { return nil }
        let rowTier = tier(of: queue[from])
        guard positions.allSatisfy({ tier(of: queue[$0]) == rowTier }) else { return nil }

        var entries = positions.map { queue[$0] }
        let entry = entries.remove(at: fromPosition)
        entries.insert(entry, at: destination)
        var result = queue
        for (position, entry) in zip(positions, entries) { result[position] = entry }
        return result
    }

    /// Room left in the recommendation tail before it reaches [autoplayTarget].
    static func fillRoom(_ queue: [QueueEntry], after index: Int) -> Int {
        autoplayTarget - autoplayIndices(queue, after: index).count
    }

    /// A fill's only effect on the queue: new entries appended. Nothing already
    /// queued is removed, moved or replaced, and nothing is queued twice.
    static func appendingFill(_ queue: [QueueEntry], extras: [QueueEntry]) -> [QueueEntry] {
        var known = Set(queue.map(\.id))
        return queue + extras.filter { known.insert($0.id).inserted }
    }

    static func score(transitionFit: Double?, affinity: Double, playedAt: Double?, now: Double) -> Double {
        let recent = (playedAt ?? 0) > now - 14 * 24 * 60 * 60 * 1000
        let novelty = playedAt == nil ? 1.0 : (recent ? 0.0 : 0.65)
        return (transitionFit ?? 0.5) * 0.60 + affinity * 0.25 + novelty * 0.15 - (recent ? 0.25 : 0)
    }
}

enum QueuePlaybackDeckScrollAction: Equatable {
    case hide, reveal
}

/// Direct-finger travel for the phone queue's lower deck. Reversing direction
/// starts a fresh 20 pt measurement, so a small counter-scroll reveals the deck
/// without first returning to the gesture's original start point.
struct QueuePlaybackDeckScrollTracker {
    static let slop = 20.0
    private var travel = 0.0
    private var previousTranslation = 0.0
    private var direction = 0

    mutating func reset() {
        travel = 0
        previousTranslation = 0
        direction = 0
    }

    mutating func update(translation: Double) -> QueuePlaybackDeckScrollAction? {
        let delta = translation - previousTranslation
        previousTranslation = translation
        guard delta != 0 else { return nil }
        let nextDirection = delta > 0 ? 1 : -1
        if direction != 0, direction != nextDirection { travel = 0 }
        direction = nextDirection
        travel += delta
        if travel <= -Self.slop {
            travel = 0
            direction = 0
            return .hide
        }
        if travel >= Self.slop {
            travel = 0
            direction = 0
            return .reveal
        }
        return nil
    }
}

enum QueuePlaybackDeckPolicy {
    static func isVisible(
        queueOpen: Bool,
        controlsOpen: Bool,
        selectionActive: Bool,
        collapsible: Bool
    ) -> Bool {
        guard queueOpen, collapsible else { return true }
        return controlsOpen && !selectionActive
    }
}

/// Derived sorting does not change this context. A user queue edit, selection,
/// repeat policy or account change invalidates a recommendation response.
struct AutoplayRefreshState {
    struct Context: Equatable {
        let source: String
        let index: Int
        let playbackGeneration: UInt64
        let queueEditRevision: UInt64
        let sessionGeneration: Int64
    }
    struct Request: Equatable {
        let context: Context
        let serial: UInt64
    }
    private var latest: Request?
    private var serial: UInt64 = 0

    mutating func begin(_ context: Context, force: Bool = false) -> Request? {
        guard force || latest?.context != context else { return nil }
        serial &+= 1
        let request = Request(context: context, serial: serial)
        latest = request
        return request
    }

    func accepts(_ request: Request, current: Context) -> Bool {
        latest == request && request.context == current
    }

    /// A reply that landed while the context moved — usually the first song of a
    /// session, whose load is still settling when the recommendations arrive —
    /// is asked for again, but only while it is still the newest request and at
    /// most `maxRetries` times. Without this, a session started from one song
    /// never filled: nothing else asks until the queue is already empty.
    static let maxRetries = 3
    private var retries = 0

    mutating func shouldRetry(_ request: Request) -> Bool {
        guard latest == request, retries < Self.maxRetries else { return false }
        retries += 1
        return true
    }

    /// A fill landed, so the next miss starts a fresh retry budget.
    mutating func noteFilled() {
        retries = 0
    }

    mutating func invalidate() {
        serial &+= 1
        latest = nil
        retries = 0
    }
}
