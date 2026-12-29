package com.music.bitchord.playback

import com.music.bitchord.data.model.Song
import kotlin.random.Random

/**
 * Port of upstream `playback/QueueShuffle.kt`, reshaped for an Apple-side
 * queue owner: upstream drives ExoPlayer's live queue with move operations;
 * here the queue is an immutable list the Swift controller applies. The
 * decision logic — picked track leads, AutoPlay below the user's own,
 * pre-shuffle order remembered for restore — is upstream's; the ordering
 * itself is Spotify-style (see [standardOrder], [fewerRepeatsOrder]); the artist/album spread repair ([smartOrder]) stays as [Mode.Spread].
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

    /** How the upcoming tracks are put in order. */
    enum class Mode {
        /** Pure random: a uniform permutation. */
        Standard,

        /** Spotify's default: the freshest of several independent random orders. */
        FewerRepeats,

        /** Random repaired to spread artists and albums (not Spotify's behaviour). */
        Spread,
    }

    /** Independent random orders compared by [fewerRepeatsOrder]. */
    const val DEFAULT_CANDIDATES = 24

    /** Hours for a play's recency weight to fall by a factor of e. */
    private const val RECENCY_HALF_LIFE_HOURS = 72.0

    /** Position weight is 1 / (1 + index / POSITION_SCALE): early slots count most. */
    private const val POSITION_SCALE = 8.0

    private fun uniformPermutation(n: Int, random: Random): IntArray {
        val a = IntArray(n) { it }
        for (i in n - 1 downTo 1) {
            val j = random.nextInt(i + 1)
            val t = a[i]; a[i] = a[j]; a[j] = t
        }
        return a
    }

    /**
     * "Standard Shuffle": every track gets an independent random value and the
     * list is sorted by it, which is exactly a uniform random permutation. A
     * Fisher-Yates shuffle is that same distribution in O(n). Deterministic for a
     * given [random].
     */
    fun standardOrder(songs: List<Song>, random: Random = Random.Default): List<Song> {
        if (songs.size < 2) return songs
        return uniformPermutation(songs.size, random).map { songs[it] }
    }

    /**
     * "Fewer Repeats" (Spotify's default): draw [candidates] independent uniform
     * random orders, score each for freshness, return the freshest. Randomness is
     * untouched; it only chooses among random orders.
     *
     * A candidate's penalty is the sum over slots i of
     * `recency(track_i) * 1 / (1 + i / 8)`, where `recency = exp(-ageHours / 72)`
     * (0 for a track never played, 1 for one played just now). A recently heard
     * track costs more the earlier it appears. [lastPlayed] maps video id to
     * unix seconds of the latest play anywhere in the app, so it covers both this
     * playlist and everything else heard. With no history every candidate scores
     * 0, so the first one is returned and the result is identical in
     * distribution to [standardOrder]. Cost is O([candidates] * n).
     */
    fun fewerRepeatsOrder(
        songs: List<Song>,
        lastPlayed: Map<String, Double>,
        now: Double,
        candidates: Int = DEFAULT_CANDIDATES,
        random: Random = Random.Default,
        arrange: (IntArray) -> IntArray = { it },
    ): List<Song> {
        val n = songs.size
        if (n < 2) return songs
        val recency = DoubleArray(n)
        var anyRecent = false
        for (i in 0 until n) {
            val t = lastPlayed[songs[i].videoId] ?: continue
            val ageHours = maxOf(0.0, now - t) / 3600.0
            recency[i] = kotlin.math.exp(-ageHours / RECENCY_HALF_LIFE_HOURS)
            if (recency[i] > 1e-9) anyRecent = true
        }
        var best = arrange(uniformPermutation(n, random))
        if (!anyRecent || candidates < 2) return best.map { songs[it] }
        val weight = DoubleArray(n) { 1.0 / (1.0 + it / POSITION_SCALE) }
        fun penalty(order: IntArray): Double {
            var sum = 0.0
            for (i in 0 until n) sum += recency[order[i]] * weight[i]
            return sum
        }
        var bestScore = penalty(best)
        for (c in 1 until candidates) {
            val candidate = arrange(uniformPermutation(n, random))
            val score = penalty(candidate)
            if (score < bestScore) { bestScore = score; best = candidate }
        }
        return best.map { songs[it] }
    }

    /** Candidates compared on long lists, where spreading each one is not free. */
    private const val LONG_LIST = 500
    private const val LONG_LIST_CANDIDATES = 8

    /**
     * Spreads the credited artists of a random order evenly over the whole list
     * and keeps the same artist from playing twice in a row whenever the mix
     * allows it (no artist holds more than half of the list, rounded up).
     *
     * Each artist's tracks, in their random order, are placed at even steps from
     * a random offset with some jitter; a final pass removes the remaining
     * neighbours. A permutation of [base], still different every time.
     */
    private fun spreadArtists(songs: List<Song>, base: IntArray, before: List<Song>, random: Random): IntArray {
        val n = base.size
        if (n < 2) return base
        val intern = HashMap<String, Int>()
        val artist = IntArray(songs.size) { i ->
            val name = leadArtist(songs[i])
            // An unknown artist is nobody's neighbour: give it a key of its own.
            intern.getOrPut(name.ifEmpty { "\u0000$i" }) { intern.size }
        }
        val count = IntArray(intern.size)
        for (i in base) count[artist[i]]++
        val offset = DoubleArray(intern.size) { random.nextDouble() }
        val seen = IntArray(intern.size)
        val key = DoubleArray(songs.size)
        for (i in base) {
            val a = artist[i]
            key[i] = (seen[a]++ + offset[a] + (random.nextDouble() - 0.5) * 0.4) / count[a]
        }
        val sorted = base.sortedBy { key[it] }.toIntArray()
        val groups = Groups(intern.size, base.map { artist[it] })
        if (groups.max > (n + 1) / 2) {
            // One artist is most of the list, so neighbours are unavoidable:
            // deal everyone else out evenly among that artist's tracks.
            val top = groups.topKey()
            var others = 0
            var own = 0
            for (i in sorted) {
                key[i] = if (artist[i] == top) (own++ + 0.5) / groups.max
                    else (others++ + 0.2 + 0.6 * random.nextDouble()) / (n - groups.max)
            }
            return sorted.sortedBy { key[it] }.toIntArray()
        }

        var previous = before.lastOrNull()?.let { intern[leadArtist(it)] } ?: -1
        var earlier = -1
        val out = IntArray(n)
        var left = n
        for (slot in 0 until n) {
            // An artist holding more than half of what is left has to go now.
            val top = if (groups.max * 2 > left) groups.topKey() else -1
            val forced = if (top != previous) top else -1
            var pick = -1
            var fallback = -1
            var i = 0
            while (i < left && (i < SCAN_CAP || fallback < 0)) {
                val a = artist[sorted[i]]
                if (forced >= 0) {
                    if (a == forced) { pick = i; break }
                } else if (a != previous) {
                    if (fallback < 0) fallback = i
                    if (a != earlier) { pick = i; break }
                }
                i++
            }
            if (pick < 0) pick = if (fallback >= 0) fallback else 0
            val chosen = sorted[pick]
            sorted.copyInto(sorted, pick, pick + 1, left)
            left--
            groups.remove(artist[chosen])
            earlier = previous
            previous = artist[chosen]
            out[slot] = chosen
        }
        return out
    }

    /** The first credited artist, lowercased; "" when there is none. */
    private fun leadArtist(song: Song): String {
        val lower = song.artist.lowercase().trim()
        val simple = lower.none { it == ',' || it == '&' || it == ';' || it == '/' } &&
            !lower.contains("feat") && !lower.contains("ft")
        val name = if (simple) lower else lower.split(Keys.splitter).firstOrNull { it.isNotBlank() }?.trim() ?: lower
        return name.ifEmpty { song.artistId.orEmpty() }
    }

    /**
     * Orders [songs] by [mode] (history only matters to [Mode.FewerRepeats]).
     * Every mode spreads artists; see [spreadArtists].
     */
    fun order(
        songs: List<Song>,
        mode: Mode,
        before: List<Song> = emptyList(),
        recentIds: Set<String> = emptySet(),
        lastPlayed: Map<String, Double> = emptyMap(),
        now: Double = 0.0,
        random: Random = Random.Default,
    ): List<Song> = when (mode) {
        Mode.Standard -> spreadArtists(songs, uniformPermutation(songs.size, random), before, random)
            .map { songs[it] }
        Mode.FewerRepeats -> fewerRepeatsOrder(
            songs, lastPlayed, now,
            if (songs.size > LONG_LIST) LONG_LIST_CANDIDATES else DEFAULT_CANDIDATES, random,
        ) { spreadArtists(songs, it, before, random) }
        Mode.Spread -> smartOrder(songs, before, recentIds, random)
    }

    private fun remember(ids: List<String>) {
        // Re-shuffling an already shuffled queue must not lose the real order.
        if (original.isNotEmpty() && original.sorted() == ids.sorted()) return
        original = ids
    }

    fun isShuffledStart(
        songs: List<Song>,
        startIndex: Int,
        random: Random = Random.Default,
        mode: Mode = Mode.FewerRepeats,
        lastPlayed: Map<String, Double> = emptyMap(),
        now: Double = 0.0,
    ): List<Song> {
        remember(songs.map { it.videoId })
        val head = songs[startIndex]
        val rest = songs.filterIndexed { i, _ -> i != startIndex }
        return listOf(head) + order(rest, mode, listOf(head), emptySet(), lastPlayed, now, random)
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
            val splitter = Regex("\\s*(?:,|&|;|/|\\bfeat\\.?|\\bft\\.?)\\s*", RegexOption.IGNORE_CASE)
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
        mode: Mode = Mode.FewerRepeats,
        lastPlayed: Map<String, Double> = emptyMap(),
        now: Double = 0.0,
    ): List<Song> {
        if (queue.isEmpty() || playingIndex >= queue.size) return queue
        remember(queue.map { it.videoId })
        val from = playingIndex + 1
        val head = queue.take(from)
        val tail = queue.drop(from)
        val recent = recentIds + head.map { it.videoId }
        val own = order(tail.filterNot { it.fromAutoplay }, mode, head, recent, lastPlayed, now, random)
        val mix = order(tail.filter { it.fromAutoplay }, mode, (head + own).takeLast(4), recent, lastPlayed, now, random)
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
