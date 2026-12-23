package com.music.bitchord.playback

import com.music.bitchord.data.model.Song
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class QueueShuffleTest {
    private fun song(id: String, artist: String, album: String? = null, auto: Boolean = false) =
        Song(videoId = id, title = id, artist = artist, albumName = album, fromAutoplay = auto)

    /** [artists] artists with [per] tracks each, album per artist. */
    private fun library(artists: Int, per: Int): List<Song> =
        (0 until artists).flatMap { a -> (0 until per).map { t -> song("a${a}t$t", "Artist $a", "Album $a") } }

    private fun ids(l: List<Song>) = l.map { it.videoId }

    @Test fun permutationCompleteNoDuplicates() {
        val src = library(6, 7)
        repeat(30) { seed ->
            val out = QueueShuffle.smartOrder(src, random = Random(seed))
            assertEquals(src.size, out.size)
            assertEquals(ids(src).toSet(), ids(out).toSet())
            assertEquals(out.size, ids(out).toSet().size)
        }
    }

    @Test fun noSameArtistBackToBackWhenFeasible() {
        val src = library(5, 8)
        repeat(100) { seed ->
            val out = QueueShuffle.smartOrder(src, random = Random(seed))
            out.zipWithNext().forEach { (a, b) -> assertNotEquals(a.artist, b.artist, "seed $seed") }
        }
    }

    @Test fun artistSpreadWithinWindowBeatsPlainShuffle() {
        val src = library(8, 5)
        fun violations(l: List<Song>) =
            l.indices.sumOf { i -> (1..3).count { d -> i + d < l.size && l[i].artist == l[i + d].artist } }
        val smart = (0 until 100).sumOf { violations(QueueShuffle.smartOrder(src, random = Random(it))) }
        val plain = (0 until 100).sumOf { violations(src.shuffled(Random(it))) }
        assertTrue(smart * 10 < plain, "smart=$smart plain=$plain")
    }

    @Test fun albumSpread() {
        // One artist per track (so artist is no constraint), 4 albums of 6.
        val src = (0 until 4).flatMap { a -> (0 until 6).map { t -> song("al${a}t$t", "Solo ${a}_$t", "Album $a") } }
        repeat(50) { seed ->
            val out = QueueShuffle.smartOrder(src, random = Random(seed))
            out.zipWithNext().forEach { (a, b) -> assertNotEquals(a.albumName, b.albumName, "seed $seed") }
        }
    }

    @Test fun sameArtistTwoDominantStillAlternates() {
        val src = (0 until 5).map { song("x$it", "X") } + (0 until 5).map { song("y$it", "Y") }
        repeat(50) { seed ->
            val out = QueueShuffle.smartOrder(src, random = Random(seed))
            out.zipWithNext().forEach { (a, b) -> assertNotEquals(a.artist, b.artist, "seed $seed") }
        }
    }

    @Test fun seedDeterminismAndVariation() {
        val src = library(5, 6)
        assertEquals(ids(QueueShuffle.smartOrder(src, random = Random(7))), ids(QueueShuffle.smartOrder(src, random = Random(7))))
        val orders = (0 until 10).map { ids(QueueShuffle.smartOrder(src, random = Random(it))) }.toSet()
        assertTrue(orders.size > 5)
    }

    @Test fun currentTrackKeptInPlaceAndHistoryUntouched() {
        val src = library(4, 5)
        val out = QueueShuffle.shuffleQueue(src, 3, Random(1))
        assertEquals(ids(src.take(4)), ids(out.take(4)))
        assertEquals(ids(src).toSet(), ids(out).toSet())
        assertEquals(src.size, out.size)
    }

    @Test fun shuffledStartLeadsWithPickedTrack() {
        val src = library(4, 5)
        val out = QueueShuffle.isShuffledStart(src, 7, Random(3))
        assertEquals(src[7].videoId, out.first().videoId)
        assertEquals(ids(src).toSet(), ids(out).toSet())
        assertEquals(src.size, out.size)
    }

    @Test fun seamWithCurrentTrackAvoidsSameArtist() {
        val src = library(4, 5)
        repeat(50) { seed ->
            val out = QueueShuffle.shuffleQueue(src, 0, Random(seed), mode = QueueShuffle.Mode.Spread)
            assertNotEquals(out[0].artist, out[1].artist, "seed $seed")
        }
    }

    @Test fun unshuffleRestoresOriginalOrder() {
        val src = library(4, 5)
        val shuffled = QueueShuffle.shuffleQueue(src, 2, Random(5))
        assertNotEquals(ids(src), ids(shuffled))
        assertEquals(ids(src), ids(QueueShuffle.restoreQueue(shuffled, 2)))
    }

    @Test fun reshuffleThenUnshuffleStillRestoresOriginal() {
        val src = library(4, 5)
        val once = QueueShuffle.shuffleQueue(src, 0, Random(1))
        val twice = QueueShuffle.shuffleQueue(once, 0, Random(2))
        assertEquals(ids(src), ids(QueueShuffle.restoreQueue(twice, 0)))
    }

    @Test fun restoreWhenNotShuffledIsNoop() {
        val src = library(2, 3)
        QueueShuffle.shuffleQueue(src, 0, Random(1)).let { QueueShuffle.restoreQueue(it, 0) }
        assertEquals(ids(src), ids(QueueShuffle.restoreQueue(src, 0)))
    }

    @Test fun autoplayStaysBelowOwnTracks() {
        val own = library(3, 3)
        val mix = (0 until 4).map { song("m$it", "Mix $it", auto = true) }
        val out = QueueShuffle.shuffleQueue(own + mix, 0, Random(4))
        assertTrue(out.takeLast(4).all { it.fromAutoplay })
        assertTrue(out.dropLast(4).none { it.fromAutoplay })
    }

    @Test fun recentTracksKeptOutOfOpening() {
        val src = library(6, 4)
        val recent = src.take(5).map { it.videoId }.toSet()
        repeat(30) { seed ->
            val out = QueueShuffle.smartOrder(src, recentIds = recent, random = Random(seed))
            assertTrue(out.take(8).none { it.videoId in recent }, "seed $seed")
        }
    }

    @Test fun repeatAllCycleDoesNotOpenWithPreviousTail() {
        val src = library(6, 4)
        var cycle = QueueShuffle.smartOrder(src, random = Random(0))
        repeat(30) { seed ->
            val next = QueueShuffle.nextCycle(cycle, cycle, Random(seed))
            val tail = ids(cycle.takeLast(QueueShuffle.CYCLE_AVOID)).toSet()
            assertTrue(next.take(QueueShuffle.CYCLE_AVOID).none { it.videoId in tail }, "seed $seed")
            assertNotEquals(cycle.last().artist, next.first().artist)
            assertEquals(ids(src).toSet(), ids(next).toSet())
            cycle = next
        }
    }

    @Test fun edgeCases() {
        assertEquals(emptyList(), QueueShuffle.smartOrder(emptyList()))
        val one = listOf(song("a", "A"))
        assertEquals(one, QueueShuffle.smartOrder(one))
        val two = listOf(song("a", "A"), song("b", "B"))
        assertEquals(setOf("a", "b"), ids(QueueShuffle.smartOrder(two, random = Random(1))).toSet())
        assertEquals(emptyList(), QueueShuffle.shuffleQueue(emptyList(), 0))
        assertEquals(one, QueueShuffle.shuffleQueue(one, 0))
        assertEquals(2, QueueShuffle.nextCycle(two, two, Random(2)).size)
        assertEquals(one, QueueShuffle.nextCycle(one, one))
    }

    @Test fun allSameArtistIsStillAPermutation() {
        val src = (0 until 20).map { song("s$it", "Same") }
        val out = QueueShuffle.smartOrder(src, random = Random(9))
        assertEquals(ids(src).toSet(), ids(out).toSet())
        assertEquals(20, out.size)
        assertNotEquals(ids(src), ids(out))
    }

    @Test fun dominantArtistIsSpreadOutRatherThanRandomClumps() {
        // 10 of A, 3 of B: adjacency is unavoidable, but nothing may be dropped.
        val src = (0 until 10).map { song("a$it", "A") } + (0 until 3).map { song("b$it", "B") }
        val out = QueueShuffle.smartOrder(src, random = Random(2))
        assertEquals(ids(src).toSet(), ids(out).toSet())
    }

    @Test fun smallQueuesKeepManyOrders() {
        for (n in 3..5) {
            val src = (0 until n).map { song("s$it", "Artist $it", "Album $it") }
            val orders = (0 until 600).map { ids(QueueShuffle.smartOrder(src, random = Random(it))) }.toSet()
            val factorial = (1..n).fold(1) { a, b -> a * b }
            assertTrue(orders.size >= factorial * 3 / 4, "n=$n only ${orders.size} of $factorial orders")
        }
    }
}
