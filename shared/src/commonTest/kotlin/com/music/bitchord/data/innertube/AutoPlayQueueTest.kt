package com.music.bitchord.data.innertube

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals

/** Shapes trimmed from a `next` watch queue: a catalogue track is credited with its album, a video with its views. */
class AutoPlayQueueTest {

    private fun row(id: String, byline: String) = """
        { "playlistPanelVideoRenderer": {
          "videoId": "$id",
          "title": { "runs": [ { "text": "Title $id" } ] },
          "longBylineText": { "runs": [ { "text": "Artist" }, { "text": " • " }, { "text": "$byline" } ] }
        } }"""

    private fun song(id: String) = row(id, "Album")
    private fun video(id: String) = row(id, "1.8B views")

    private fun ids(vararg rows: String): List<String> {
        val response: JsonObject =
            Json.parseToJsonElement("""{ "contents": [ ${rows.joinToString(",")} ] }""").jsonObject
        return AutoPlayBridge.radioQueue(response).map { it.videoId }
    }

    @Test
    fun songQueueIsKeptWhole() = assertEquals(listOf("a", "b"), ids(song("a"), song("b")))

    @Test
    fun videosAreLeftOutWhenThereAreSongs() =
        assertEquals(listOf("a", "c"), ids(song("a"), video("b"), song("c")))

    @Test
    fun videoOnlyQueueIsNotEmptied() = assertEquals(listOf("a", "b"), ids(video("a"), video("b")))
}
