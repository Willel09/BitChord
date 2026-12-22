package com.music.bitchord.playback

import com.music.bitchord.data.model.Song
import kotlin.random.Random

/**
 * Port of upstream `playback/QueueShuffle.kt`, reshaped for an Apple-side
 * queue owner: upstream drives ExoPlayer's live queue with move operations;
 * here the queue is an immutable list the Swift controller applies. The
 * decision logic — picked track leads, AutoPlay below the user's own,
 * pre-shuffle order remembered for restore — is upstream's; the ordering
 * itself is a spread-constrained "smart shuffle" (see [smartOrder]).
 */
object QueueShuffle {

    /** Media ids in their pre-shuffle order. Empty while shuffle is off. */
    private var original: List<String> = emptyList()

    /** How many upcoming slots must not replay a recently heard track when avoidable. */
    private const val MAX_RECENT_WINDOW = 10

    /** How many tracks of the previous repeat-all cycle stay out of the next cycle's opening. */
    const val CYCLE_AVOID = 5

    /** Candidates examined per slot; bounds the cost on very long queues. */
    private const val SCAN_CAP = 256

    private fun remember(ids: List<String>) {
        // Re-shuffling an already shuffled queue must not lose the real order.
        if (original.isNotEmpty() && original.sorted() == ids.sorted()) return
        original = ids
    }

    fun isShuffledStart(
        songs: List<Song>,
        startIndex: Int,
        random: Random = Random.Default,
    ): List<Song> {
        remember(songs.map { it.videoId })
        val head = songs[startIndex]
        val rest = songs.filterIndexed { i, _ -> i != startIndex }
        return listOf(head) + smartOrder(rest, listOf(head), emptySet(), random)
    }

    /**
     * Smart shuffle of [songs]: a Fisher-Yates permutation repaired slot by slot so
     * the same artist is not played back-to-back (or within a few tracks when the
     * pool allows it), tracks of one album are spread apart, and anything in
     * [recentIds] is kept out of the opening slots. [before] is what plays
     * immediately ahead (last element = directly preceding track), so the
     * boundary is respected too. Deterministic for a given [random].
     */
    fun smartOrder(
        songs: List<Song>,
        before: List<Song> = emptyList(),
        recentIds: Set<String> = emptySet(),
        random: Random = Random.Default,
    ): List<Song> {
        if (songs.size < 2) return songs
        // Fisher-Yates (unbiased) base permutation.
        val pool = songs.toMutableList()
        for (i in pool.lastIndex downTo 1) {
            val j = random.nextInt(i + 1)
            val t = pool[i]; pool[i] = pool[j]; pool[j] = t
        }
        val keys = HashMap<Song, Keys>(pool.size * 2)
        fun keysOf(s: Song) = keys.getOrPut(s) { Keys.of(s) }
        val distinctArtists = (pool + before).map { keysOf(it).primary }.toSet().size
        val artistWindow = minOf(3, distinctArtists - 1)
        val recentWindow = minOf(MAX_RECENT_WINDOW, maxOf(1, pool.size / 2))

        // Tight groups (artist/album that could no longer be spread out if not
        // placed now) are forced; only attempted when a clean spread exists at all.
        val artistCounts = HashMap<String, Int>()
        val albumCounts = HashMap<String, Int>()
        pool.forEach {
            val k = keysOf(it)
            if (k.primary.isNotEmpty()) artistCounts[k.primary] = (artistCounts[k.primary] ?: 0) + 1
            if (k.album.isNotEmpty()) albumCounts[k.album] = (albumCounts[k.album] ?: 0) + 1
        }
        val feasibleArtists = artistWindow >= 1 &&
            artistCounts.values.all { it * (artistWindow + 1) - artistWindow <= pool.size }
        val feasibleAlbums = albumCounts.values.all { it * 2 - 1 <= pool.size }

        val seq = ArrayList<Song>(before.takeLast(4))
        val out = ArrayList<Song>(pool.size)
        while (pool.isNotEmpty()) {
            val slot = out.size
            var forcedArtist: String? = null
            var forcedAlbum: String? = null
            fun urgent(counts: Map<String, Int>, w: Int, recentKeys: List<String>): String? {
                val top = counts.maxByOrNull { it.value } ?: return null
                return top.key.takeIf { top.value * (w + 1) - w >= pool.size && it !in recentKeys }
            }
            if (feasibleArtists) {
                forcedArtist = urgent(artistCounts, artistWindow, seq.takeLast(artistWindow).map { keysOf(it).primary })
            }
            if (forcedArtist == null && feasibleAlbums) {
                forcedAlbum = urgent(albumCounts, 1, seq.takeLast(1).map { keysOf(it).album })
            }
            var bestIdx = -1
            var bestCost = Int.MAX_VALUE
            val limit = minOf(pool.size, SCAN_CAP)
            var i = 0
            while (i < pool.size && (i < limit || bestIdx < 0)) {
                val c = pool[i]
                val k = keysOf(c)
                if ((forcedArtist == null || k.primary == forcedArtist) && (forcedAlbum == null || k.album == forcedAlbum)) {
                    var cost = 0
                    if (slot < recentWindow && c.videoId in recentIds) cost += 5000
                    for (back in 1..artistWindow) {
                        val other = seq.getOrNull(seq.size - back) ?: break
                        if (k.sharesArtist(keysOf(other))) cost += when (back) { 1 -> 1000; 2 -> 200; else -> 100 }
                    }
                    for (back in 1..2) {
                        val other = seq.getOrNull(seq.size - back) ?: break
                        if (k.album.isNotEmpty() && k.album == keysOf(other).album) cost += if (back == 1) 30 else 10
                    }
                    if (cost < bestCost) { bestCost = cost; bestIdx = i }
                    if (cost == 0) break
                }
                i++
            }
            if (bestIdx < 0) bestIdx = 0
            val pick = pool.removeAt(bestIdx)
            val pk = keysOf(pick)
            val la = (artistCounts[pk.primary] ?: 1) - 1
            if (la > 0) artistCounts[pk.primary] = la else artistCounts.remove(pk.primary)
            val lb = (albumCounts[pk.album] ?: 1) - 1
            if (lb > 0) albumCounts[pk.album] = lb else albumCounts.remove(pk.album)
            out += pick
            seq += pick
        }
        return out
    }

    /**
     * Next repeat-all cycle: reshuffles [songs] so the last [CYCLE_AVOID] tracks of
     * [lastCycle] do not open it (when the list is longer than that) and the seam
     * respects the artist/album spread.
     */
    fun nextCycle(
        songs: List<Song>,
        lastCycle: List<Song>,
        random: Random = Random.Default,
    ): List<Song> {
        val avoid = lastCycle.takeLast(minOf(CYCLE_AVOID, maxOf(0, songs.size - 1)))
        return smartOrder(songs, before = lastCycle.takeLast(4), recentIds = avoid.map { it.videoId }.toSet(), random = random)
    }

    private class Keys(val primary: String, val artists: Set<String>, val album: String) {
        fun sharesArtist(o: Keys): Boolean =
            primary.isNotEmpty() && o.primary.isNotEmpty() && artists.any { it in o.artists }

        companion object {
            private val splitter = Regex("\\s*(?:,|&|;|/|\\bfeat\\.?|\\bft\\.?)\\s*", RegexOption.IGNORE_CASE)
            fun of(s: Song): Keys {
                val names = s.artist.split(splitter).map { it.trim().lowercase() }.filter { it.isNotEmpty() }
                    .ifEmpty { listOfNotNull(s.artist.trim().lowercase().takeIf { it.isNotEmpty() }) }
                val id = s.artistId?.takeIf { it.isNotBlank() }
                val all = (names + listOfNotNull(id)).toSet()
                val primary = id ?: names.firstOrNull() ?: ""
                val album = s.albumId?.takeIf { it.isNotBlank() }
                    ?: s.albumName?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: ""
                return Keys(primary, all, album)
            }
        }
    }

    /** The moves that take [current] into [target] from [from] onwards. */
    internal fun moves(
        current: List<String>,
        from: Int,
        target: List<String>,
    ): List<Pair<Int, Int>> {
        val ids = current.toMutableList()
        val out = mutableListOf<Pair<Int, Int>>()
        target.forEachIndexed { offset, id ->
            val to = from + offset
            if (ids.getOrNull(to) == id) return@forEachIndexed
            val at = (to + 1 until ids.size).firstOrNull { ids[it] == id }
                ?: return@forEachIndexed
            out += at to to
            ids.add(to, ids.removeAt(at))
        }
        return out
    }

    /** Applies the shuffle to the queue tail after the playing index. */
    fun shuffleQueue(
        queue: List<Song>,
        playingIndex: Int,
        random: Random = Random.Default,
        recentIds: Set<String> = emptySet(),
    ): List<Song> {
        if (queue.isEmpty() || playingIndex >= queue.size) return queue
        remember(queue.map { it.videoId })
        val from = playingIndex + 1
        val head = queue.take(from)
        val tail = queue.drop(from)
        val recent = recentIds + head.map { it.videoId }
        val own = smartOrder(tail.filterNot { it.fromAutoplay }, head, recent, random)
        val mix = smartOrder(tail.filter { it.fromAutoplay }, (head + own).takeLast(4), recent, random)
        return head + own + mix
    }

    /** Puts the tracks still to come back into the order they were queued in. */
    fun restoreQueue(queue: List<Song>, playingIndex: Int): List<Song> {
        if (original.isEmpty()) return queue
        val from = playingIndex + 1
        val upcomingIds = queue.drop(from).map { it.videoId }.toMutableList()
        val restored = original.filter { upcomingIds.remove(it) }
            .mapNotNull { id -> queue.firstOrNull { it.videoId == id } } +
            upcomingIds.mapNotNull { id -> queue.firstOrNull { it.videoId == id } }
        original = emptyList()
        return queue.take(from) + restored
    }
}
