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
    private const val SCAN_CAP = 48
    private val EMPTY = IntArray(0)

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
     *
     * Works on interned int keys; each slot looks at a bounded window of
     * candidates, so 5k tracks cost a few million cheap operations.
     */
    fun smartOrder(
        songs: List<Song>,
        before: List<Song> = emptyList(),
        recentIds: Set<String> = emptySet(),
        random: Random = Random.Default,
    ): List<Song> {
        if (songs.size < 2) return songs
        val n = songs.size
        // Items 0 until n are the pool, n until n + m the preceding tracks.
        val tail = before.takeLast(4)
        val m = tail.size
        val all = songs + tail
        val artistIntern = HashMap<String, Int>()
        val albumIntern = HashMap<String, Int>()
        val primary = IntArray(n + m)
        val album = IntArray(n + m)
        val artistSets = arrayOfNulls<IntArray>(n + m)
        for (i in all.indices) {
            val song = all[i]
            val lower = song.artist.lowercase().trim()
            val id = song.artistId?.takeIf { it.isNotBlank() }
            val simple = lower.none { it == ',' || it == '&' || it == ';' || it == '/' } &&
                !lower.contains("feat") && !lower.contains("ft")
            if (simple) {
                // Fast path (the common case): one credited artist, no regex.
                val nameKey = if (lower.isEmpty()) -1 else artistIntern.getOrPut(lower) { artistIntern.size }
                val idKey = if (id == null) -1 else artistIntern.getOrPut(id) { artistIntern.size }
                primary[i] = if (idKey >= 0) idKey else nameKey
                artistSets[i] = when {
                    nameKey >= 0 && idKey >= 0 && nameKey != idKey -> intArrayOf(nameKey, idKey)
                    nameKey >= 0 -> intArrayOf(nameKey)
                    idKey >= 0 -> intArrayOf(idKey)
                    else -> EMPTY
                }
                val albumKey = song.albumId?.takeIf { it.isNotBlank() }
                    ?: song.albumName?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
                album[i] = if (albumKey == null) -1 else albumIntern.getOrPut(albumKey) { albumIntern.size }
            } else {
                val k = Keys.of(song)
                primary[i] = if (k.primary.isEmpty()) -1 else artistIntern.getOrPut(k.primary) { artistIntern.size }
                album[i] = if (k.album.isEmpty()) -1 else albumIntern.getOrPut(k.album) { albumIntern.size }
                artistSets[i] = k.artists.map { artistIntern.getOrPut(it) { artistIntern.size } }.toIntArray()
            }
        }
        fun shares(x: Int, y: Int): Boolean {
            if (primary[x] < 0 || primary[y] < 0) return false
            val sx = artistSets[x]!!
            val sy = artistSets[y]!!
            for (u in sx) for (v in sy) if (u == v) return true
            return false
        }

        // Fisher-Yates (unbiased) base permutation.
        val pool = IntArray(n) { it }
        for (i in n - 1 downTo 1) {
            val j = random.nextInt(i + 1)
            val t = pool[i]; pool[i] = pool[j]; pool[j] = t
        }
        var size = n
        val isRecent = BooleanArray(n) { songs[it].videoId in recentIds }
        val seenPrimary = BooleanArray(artistIntern.size + 1)
        var distinctArtists = 0
        for (i in 0 until n + m) {
            val p = primary[i]
            val slot = if (p < 0) artistIntern.size else p
            if (!seenPrimary[slot]) { seenPrimary[slot] = true; distinctArtists++ }
        }
        // Windows shrink with the pool so small queues keep many valid orders.
        val artistWindow = minOf(3, distinctArtists - 1, maxOf(1, n / 3))
        val recentWindow = minOf(MAX_RECENT_WINDOW, n / 3)

        val artistGroups = Groups(artistIntern.size, (0 until n).map { primary[it] })
        val albumGroups = Groups(albumIntern.size, (0 until n).map { album[it] })
        // Tight groups (that could no longer be spread if not placed now) are
        // forced, but only when a clean spread exists at all.
        val feasibleArtists = artistWindow >= 1 && artistGroups.max * (artistWindow + 1) - artistWindow <= n
        val feasibleAlbums = albumGroups.max * 2 - 1 <= n

        val seq = ArrayList<Int>(n + m)
        for (i in n until n + m) seq += i
        val out = ArrayList<Song>(n)
        while (size > 0) {
            val slot = out.size
            var forcedArtist = -1
            var forcedAlbum = -1
            if (feasibleArtists && artistGroups.max * (artistWindow + 1) - artistWindow >= size) {
                val top = artistGroups.topKey()
                var recentlyUsed = false
                for (b in 1..artistWindow) if (seq.size >= b && primary[seq[seq.size - b]] == top) recentlyUsed = true
                if (!recentlyUsed) forcedArtist = top
            }
            if (forcedArtist < 0 && feasibleAlbums && albumGroups.max * 2 - 1 >= size) {
                val top = albumGroups.topKey()
                if (seq.isEmpty() || album[seq[seq.size - 1]] != top) forcedAlbum = top
            }
            var bestIdx = -1
            var bestCost = Int.MAX_VALUE
            val limit = minOf(size, SCAN_CAP)
            var i = 0
            while (i < size && (i < limit || bestIdx < 0)) {
                val c = pool[i]
                if ((forcedArtist < 0 || primary[c] == forcedArtist) && (forcedAlbum < 0 || album[c] == forcedAlbum)) {
                    var cost = 0
                    if (slot < recentWindow && isRecent[c]) cost += 5000
                    for (back in 1..artistWindow) {
                        if (seq.size < back) break
                        if (shares(c, seq[seq.size - back])) cost += when (back) { 1 -> 1000; 2 -> 200; else -> 100 }
                    }
                    if (album[c] >= 0) {
                        for (back in 1..2) {
                            if (seq.size < back) break
                            if (album[c] == album[seq[seq.size - back]]) cost += if (back == 1) 30 else 10
                        }
                    }
                    if (cost < bestCost) { bestCost = cost; bestIdx = i }
                    if (cost == 0) break
                }
                i++
            }
            if (bestIdx < 0) bestIdx = 0
            val pick = pool[bestIdx]
            // Swap-remove: O(1); the moved element is itself a random pick.
            pool[bestIdx] = pool[size - 1]
            size--
            artistGroups.remove(primary[pick])
            albumGroups.remove(album[pick])
            out += songs[pick]
            seq += pick
        }
        return out
    }

    /** Remaining tracks per group key, with the largest count kept current. */
    private class Groups(keys: Int, members: List<Int>) {
        private val count = IntArray(maxOf(keys, 1))
        private val histogram = IntArray(members.size + 2)
        var max = 0
            private set

        init {
            for (k in members) if (k >= 0) count[k]++
            for (c in count) if (c > 0) histogram[c]++
            max = count.max()
        }

        /** A key holding the current maximum count. */
        fun topKey(): Int = count.indices.first { count[it] == max }

        fun remove(key: Int) {
            if (key < 0) return
            val c = count[key]
            histogram[c]--
            count[key] = c - 1
            if (c > 1) histogram[c - 1]++
            while (max > 0 && histogram[max] == 0) max--
        }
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
                val lower = s.artist.lowercase()
                val simple = lower.none { it == ',' || it == '&' || it == ';' || it == '/' } &&
                    !lower.contains("feat") && !lower.contains("ft")
                val names = if (simple) listOf(lower.trim()).filter { it.isNotEmpty() } else s.artist.split(splitter).map { it.trim().lowercase() }.filter { it.isNotEmpty() }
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
