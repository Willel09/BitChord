import Foundation

extension PlaybackController {
    /// Repeat-all with shuffle: when the last track of a cycle is playing, the
    /// wrap-around is about to replay the queue from the top. Reshuffle the rows
    /// before it first (once per cycle) so every lap has a fresh order, the
    /// tracks that closed this lap do not open the next, and the seam between
    /// laps keeps the artist/album spread. The playing track stays last, manual
    /// and AutoPlay rows keep their slots, and `contextOrder` is untouched, so
    /// turning shuffle off still restores the source order.
    func reshuffleRepeatAllCycleIfNeeded() {
        guard repeatMode == .all, shuffleEnabled, !automixSequencingEnabled,
              queue.count > 2, queue.indices.contains(playingIndex),
              nextPlayableIndex(after: playingIndex) == nil,
              cycleShuffleMark != queue[playingIndex].id else { return }
        cycleShuffleMark = queue[playingIndex].id
        let positions = PlaybackQueuePolicy.listIndices(queue, after: -1).filter { $0 < playingIndex }
        guard positions.count > 1 else { return }
        let tail = Set(queue.suffix(min(5, queue.count - 1)).map(\.id))
        let rows = positions.map { PlaybackQueuePolicy.ShuffleRow(queue[$0], recent: tail.contains(queue[$0].id)) }
        let before = queue.suffix(4).map { PlaybackQueuePolicy.ShuffleRow($0) }
        let order = PlaybackQueuePolicy.shuffled(positions, rows: rows, before: before)
        queue = PlaybackQueuePolicy.replacing(queue, at: positions, with: order.map { queue[$0] })
        queueEditRevision &+= 1
        persistSession()
    }
}
