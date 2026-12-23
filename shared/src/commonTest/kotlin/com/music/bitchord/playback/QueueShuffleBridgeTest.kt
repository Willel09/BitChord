package com.music.bitchord.playback

import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue
import kotlin.time.TimeSource

class QueueShuffleBridgeTest {
    private fun rows(n: Int, artists: Int, recent: (Int) -> Boolean = { false }) =
        (0 until n).joinToString(prefix = "[", postfix = "]") {
            """{"a":"Artist ${it % artists}","al":"Album ${it % (artists * 2)}","r":${recent(it)}}"""
        }

    private fun parse(s: String) = s.trim('[', ']').split(',').filter { it.isNotBlank() }.map { it.trim().toInt() }

    @Test fun permutationDeterministicAndSpread() {
        val json = rows(60, 6)
        val a = parse(QueueShuffleBridge.orderJson(json, "[]", 42))
        assertEquals(a, parse(QueueShuffleBridge.orderJson(json, "[]", 42)))
        assertEquals((0 until 60).toSet(), a.toSet())
        assertEquals(60, a.size)
        a.zipWithNext().forEach { (x, y) -> assertNotEquals(x % 6, y % 6) }
    }

    @Test fun recentFlagKeepsTracksOutOfOpening() {
        val out = parse(QueueShuffleBridge.orderJson(rows(40, 8) { it < 5 }, "[]", 3))
        assertTrue(out.take(10).none { it < 5 })
    }

    @Test fun seamRespectsPreviousTrack() {
        repeat(20) { seed ->
            val out = parse(QueueShuffleBridge.nextCycleJson(rows(30, 5), """[{"a":"Artist 2"}]""", seed + 1L))
            assertNotEquals(2, out.first() % 5)
        }
    }

    @Test fun malformedInputYieldsEmpty() {
        assertEquals("[]", QueueShuffleBridge.orderJson("nope", "[]", 1))
    }

    @Test fun fiveThousandTracksStayFast() {
        val json = rows(5000, 400)
        QueueShuffleBridge.orderJson(json, "[]", 1) // warm
        val mark = TimeSource.Monotonic.markNow()
        val out = parse(QueueShuffleBridge.orderJson(json, "[]", 2))
        val ms = mark.elapsedNow().inWholeMilliseconds
        assertEquals(5000, out.toSet().size)
        println("SHUFFLE5K ms=$ms")
        val songs = (0 until 5000).map { com.music.bitchord.data.model.Song("v$it", "t", "Artist ${it % 400}", albumName = "Album ${it % 800}") }
        QueueShuffle.smartOrder(songs, random = Random(1))
        val m3 = TimeSource.Monotonic.markNow()
        QueueShuffle.smartOrder(songs, random = Random(2))
        println("SHUFFLE5K core-only ms=${m3.elapsedNow().inWholeMilliseconds}")
        assertTrue(ms < 200, "took $ms ms")
        val same = rows(5000, 1)
        val m2 = TimeSource.Monotonic.markNow()
        parse(QueueShuffleBridge.orderJson(same, "[]", 2))
        println("SHUFFLE5K same-artist ms=${m2.elapsedNow().inWholeMilliseconds}")
    }
}
