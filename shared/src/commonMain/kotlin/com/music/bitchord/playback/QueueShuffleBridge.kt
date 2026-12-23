package com.music.bitchord.playback

import com.music.bitchord.data.model.Song
import kotlin.random.Random
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json

/**
 * JSON wrapper so Swift can run [QueueShuffle.smartOrder] / [QueueShuffle.nextCycle]
 * without mapping Kotlin collections across the FFI. Input rows carry only what
 * the spread rules read; output is the new order as indices into the input.
 * Every call returns "[]" on malformed input, which Swift treats as "fall back".
 */
object QueueShuffleBridge {
    private val json = Json { ignoreUnknownKeys = true }
    private val rows = ListSerializer(Row.serializer())
    private val ints = ListSerializer(Int.serializer())

    @Serializable
    data class Row(
        /** Artist display name. */
        val a: String = "",
        /** Artist id, when the catalogue has one. */
        val ai: String? = null,
        /** Album name. */
        val al: String? = null,
        /** Album id. */
        val ali: String? = null,
        /** Heard recently in this session: kept out of the opening slots. */
        val r: Boolean = false,
        /** Latest play of this track anywhere, unix seconds; 0 = never. */
        val p: Double = 0.0,
    )

    private fun song(index: Int, row: Row) = Song(
        videoId = index.toString(), title = "", artist = row.a,
        artistId = row.ai, albumName = row.al, albumId = row.ali,
    )

    private fun parse(text: String): List<Row>? = runCatching { json.decodeFromString(rows, text) }.getOrNull()

    private fun random(seed: Long) = if (seed == 0L) Random.Default else Random(seed)

    /**
     * Smart order of [songsJson] (array of [Row]) played after [beforeJson]
     * (the tracks directly ahead, last = most recent). A non-zero [seed] makes
     * it deterministic. Returns a JSON array of indices into [songsJson].
     */
    fun orderJson(songsJson: String, beforeJson: String, seed: Long): String {
        val items = parse(songsJson) ?: return "[]"
        val before = parse(beforeJson) ?: emptyList()
        val songs = items.mapIndexed { i, r -> song(i, r) }
        val recent = items.indices.filter { items[it].r }.map { it.toString() }.toSet()
        val out = QueueShuffle.smartOrder(songs, before.mapIndexed { i, r -> song(-1 - i, r) }, recent, random(seed))
        return json.encodeToString(ints, out.map { it.videoId.toInt() })
    }

    /**
     * Next repeat-all cycle. Same shape as [orderJson]: rows flagged `r` are the
     * tail of the previous cycle (kept out of the opening, see
     * [QueueShuffle.CYCLE_AVOID]) and [lastCycleJson] is that tail in play
     * order, so the seam between cycles respects the artist/album spread.
     */
    fun nextCycleJson(songsJson: String, lastCycleJson: String, seed: Long): String =
        orderJson(songsJson, lastCycleJson, seed)

    /**
     * [orderJson] with an explicit shuffle [mode] (0 Standard, 1 Fewer Repeats,
     * 2 Spread) and [nowSeconds] (unix) for the recency of each row's `p`.
     */
    fun orderModeJson(songsJson: String, beforeJson: String, mode: Int, nowSeconds: Double, seed: Long): String {
        val items = parse(songsJson) ?: return "[]"
        val before = parse(beforeJson) ?: emptyList()
        val songs = items.mapIndexed { i, r -> song(i, r) }
        val m = QueueShuffle.Mode.entries.getOrElse(mode) { QueueShuffle.Mode.FewerRepeats }
        val lastPlayed = HashMap<String, Double>()
        items.forEachIndexed { i, r -> if (r.p > 0.0) lastPlayed[i.toString()] = r.p }
        val recent = items.indices.filter { items[it].r }.map { it.toString() }.toSet()
        val out = QueueShuffle.order(
            songs, m, before.mapIndexed { i, r -> song(-1 - i, r) }, recent, lastPlayed, nowSeconds, random(seed),
        )
        return json.encodeToString(ints, out.map { it.videoId.toInt() })
    }
}
