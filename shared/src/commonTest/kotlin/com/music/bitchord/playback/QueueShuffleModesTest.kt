package com.music.bitchord.playback

import com.music.bitchord.data.model.Song
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue
import kotlin.time.TimeSource

class QueueShuffleModesTest {
    private fun song(i: Int) = Song(videoId = "v$i", title = "t$i", artist = "Artist ${i % 7}")
    private fun songs(n: Int) = (0 until n).map(::song)
    private fun ids(l: List<Song>) = l.map { it.videoId }
    private val now = 1_800_000_000.0

    @Test fun standardIsUniformOverPermutations() {
        val src = songs(4)
        val draws = 24_000
        val counts = HashMap<List<String>, Int>()
        repeat(draws) {
            val key = ids(QueueShuffle.standardOrder(src, Random(it + 1)))
            counts[key] = (counts[key] ?: 0) + 1
        }
        assertEquals(24, counts.size)
        val expected = draws / 24.0
        val chi = counts.values.sumOf { (it - expected) * (it - expected) / expected }
        // 23 degrees of freedom: 60 is far past the 99.99th percentile.
        assertTrue(chi < 60, "chi-square $chi")
    }

    @Test fun standardIsPermutationAndDeterministic() {
        val src = songs(50)
        val a = QueueShuffle.standardOrder(src, Random(5))
        assertEquals(ids(a), ids(QueueShuffle.standardOrder(src, Random(5))))
        assertEquals(ids(src).toSet(), ids(a).toSet())
        assertEquals(50, a.size)
        assertNotEquals(ids(a), ids(QueueShuffle.standardOrder(src, Random(6))))
    }

    @Test fun neverPlayedLibraryMatchesStandardExactly() {
        val src = songs(40)
        repeat(20) {
            assertEquals(
                ids(QueueShuffle.standardOrder(src, Random(it))),
                ids(QueueShuffle.fewerRepeatsOrder(src, emptyMap(), now, random = Random(it))),
            )
        }
    }

    @Test fun fewerRepeatsMovesRecentTracksLater() {
        val src = songs(100)
        val recent = (0 until 5).associate { "v$it" to now - 600.0 * (it + 1) }
        fun meanPosition(f: (Int) -> List<Song>): Double =
            (0 until 300).sumOf { seed -> f(seed).withIndex().filter { it.value.videoId in recent }.sumOf { it.index } } / (300.0 * 5)
        val standard = meanPosition { QueueShuffle.standardOrder(src, Random(it)) }
        val fewer = meanPosition { QueueShuffle.fewerRepeatsOrder(src, recent, now, random = Random(it)) }
        assertTrue(fewer > standard + 8, "fewer=$fewer standard=$standard")
        // Still a permutation, never a filter.
        assertEquals(ids(src).toSet(), ids(QueueShuffle.fewerRepeatsOrder(src, recent, now, random = Random(1))).toSet())
    }

    @Test fun olderPlaysMatterLessThanFresh() {
        val src = songs(60)
        fun meanPos(age: Double): Double {
            val lp = mapOf("v0" to now - age)
            return (0 until 400).sumOf { QueueShuffle.fewerRepeatsOrder(src, lp, now, random = Random(it)).indexOfFirst { s -> s.videoId == "v0" } } / 400.0
        }
        assertTrue(meanPos(60.0) > meanPos(60.0 * 3600 * 24 * 30), "fresh play should sit later than a month-old one")
    }

    @Test fun fewerRepeatsDeterministic() {
        val src = songs(60)
        val lp = mapOf("v1" to now - 100, "v2" to now - 5000)
        assertEquals(
            ids(QueueShuffle.fewerRepeatsOrder(src, lp, now, random = Random(9))),
            ids(QueueShuffle.fewerRepeatsOrder(src, lp, now, random = Random(9))),
        )
    }

    private fun skewed(): List<Song> {
        // One favourite with 40 of 100 tracks, the rest spread over 20 artists.
        val list = (0 until 40).map { Song(videoId = "f$it", title = "f", artist = "Favourite") } +
            (0 until 60).map { Song(videoId = "o$it", title = "o", artist = "Other ${it % 20}") }
        return list
    }

    @Test fun shuffleNeverPutsAnArtistNextToItselfWhenAvoidable() {
        val src = skewed()
        val lp = (0 until 30).associate { "f$it" to now - 60.0 * it }
        for (mode in listOf(QueueShuffle.Mode.Standard, QueueShuffle.Mode.FewerRepeats)) {
            repeat(200) { seed ->
                val out = QueueShuffle.order(src, mode, lastPlayed = lp, now = now, random = Random(seed))
                assertEquals(ids(src).sorted(), ids(out).sorted(), "$mode whole list, seed $seed")
                assertTrue(out.zipWithNext().none { (a, b) -> a.artist == b.artist }, "$mode seed $seed")
                // Not clustered anywhere: 40 % of the list is 8 of any 20, give or take.
                for (window in out.windowed(20)) {
                    val n = window.count { it.artist == "Favourite" }
                    assertTrue(n in 4..10, "$mode seed $seed: $n of 20")
                }
            }
        }
    }

    @Test fun shuffleStaysRandomAndSpreadsEvenWhenOneArtistIsMostOfTheList() {
        val src = skewed()
        assertNotEquals(
            ids(QueueShuffle.order(src, QueueShuffle.Mode.Standard, random = Random(1))),
            ids(QueueShuffle.order(src, QueueShuffle.Mode.Standard, random = Random(2))),
        )
        val heavy = (0 until 80).map { Song(videoId = "f$it", title = "f", artist = "Favourite") } +
            (0 until 20).map { Song(videoId = "o$it", title = "o", artist = "Other $it") }
        repeat(100) { seed ->
            val out = QueueShuffle.order(heavy, QueueShuffle.Mode.Standard, random = Random(seed))
            assertEquals(100, ids(out).toSet().size)
            // The other 20 are dealt out over the whole list, not bunched.
            for (quarter in out.chunked(25)) assertTrue(quarter.count { it.artist != "Favourite" } in 3..7, "seed $seed")
        }
    }

    @Test fun edgeCases() {
        val lp = mapOf("v0" to now)
        assertEquals(emptyList(), QueueShuffle.standardOrder(emptyList()))
        assertEquals(emptyList(), QueueShuffle.fewerRepeatsOrder(emptyList(), lp, now))
        assertEquals(songs(1), QueueShuffle.fewerRepeatsOrder(songs(1), lp, now))
        assertEquals(songs(1), QueueShuffle.standardOrder(songs(1)))
        val two = songs(2)
        assertEquals(setOf("v0", "v1"), ids(QueueShuffle.fewerRepeatsOrder(two, lp, now, random = Random(1))).toSet())
        // Fresh v0 versus v1: the freshest of the candidates puts v0 last.
        assertEquals(listOf("v1", "v0"), ids(QueueShuffle.fewerRepeatsOrder(two, lp, now, random = Random(1))))
    }

    @Test fun currentTrackPinnedAndRestoreWorks() {
        val src = songs(30)
        val lp = (0 until 10).associate { "v$it" to now - 60.0 * it }
        for (mode in QueueShuffle.Mode.entries) {
            val out = QueueShuffle.shuffleQueue(src, 4, Random(3), mode = mode, lastPlayed = lp, now = now)
            assertEquals(ids(src.take(5)), ids(out.take(5)), "$mode")
            assertEquals(ids(src).toSet(), ids(out).toSet())
            assertEquals(30, out.size)
            assertEquals(ids(src), ids(QueueShuffle.restoreQueue(out, 4)), "$mode restore")
        }
    }

    @Test fun startTrackLeadsInEveryMode() {
        val src = songs(20)
        for (mode in QueueShuffle.Mode.entries) {
            val out = QueueShuffle.isShuffledStart(src, 7, Random(2), mode)
            assertEquals("v7", out.first().videoId)
            assertEquals(20, out.size)
        }
    }

    @Test fun bridgeModesAndHistory() {
        val rows = (0 until 40).joinToString(prefix = "[", postfix = "]") {
            """{"a":"A$it","p":${if (it < 4) 1_800_000_000.0 - 60 * it else 0.0}}"""
        }
        fun parse(s: String) = s.trim('[', ']').split(',').map { it.trim().toInt() }
        for (mode in 0..2) {
            val out = parse(QueueShuffleBridge.orderModeJson(rows, "[]", mode, now, 7))
            assertEquals((0 until 40).toList(), out.sorted(), "mode $mode")
        }
        val standard = parse(QueueShuffleBridge.orderModeJson(rows, "[]", 0, now, 7))
        assertEquals(standard, parse(QueueShuffleBridge.orderModeJson(rows, "[]", 0, now, 7)))
        assertEquals("[]", QueueShuffleBridge.orderModeJson("bad", "[]", 1, now, 1))
    }

    @Test fun fiveThousandTracksTwentyFourCandidatesStayFast() {
        val src = songs(5000)
        val lp = (0 until 300).associate { "v$it" to now - 3600.0 * it }
        QueueShuffle.fewerRepeatsOrder(src, lp, now, random = Random(1))
        val mark = TimeSource.Monotonic.markNow()
        val out = QueueShuffle.fewerRepeatsOrder(src, lp, now, random = Random(2))
        val ms = mark.elapsedNow().inWholeMilliseconds
        println("FEWER5K ms=$ms")
        assertEquals(5000, out.map { it.videoId }.toSet().size)
        assertTrue(ms < 60, "took $ms ms")
    }
}
