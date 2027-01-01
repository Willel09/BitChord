package com.music.bitchord.data.innertube

import com.music.bitchord.data.model.Song
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement

/**
 * Swift-facing bridge for the AutoPlay radio — the `next` endpoint that
 * returns related tracks after the current queue runs out.
 */
object AutoPlayBridge {

    private val bridgeScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val json = Json { ignoreUnknownKeys = true }
    private val songListSerializer = ListSerializer(Song.serializer())

    fun interface AutoPlayCallback {
        fun onResult(json: String?, message: String?)
    }

    /**
     * Song versions only, unless there are none: a music video's queue is
     * videos from end to end, and dropping them all left nothing to play next.
     */
    internal fun radioQueue(response: JsonElement): List<Song> {
        val all = InnertubeParser.parseWatchQueue(response)
        return all.filterNot { it.isVideo }.ifEmpty { all }
    }

    fun related(videoId: String, callback: AutoPlayCallback) {
        val generation = Innertube.sessionGeneration
        bridgeScope.launch {
            try {
                Innertube.checkSession(generation)
                val response = Innertube.next(videoId)
                val songs = radioQueue(response)
                Innertube.checkSession(generation)
                callback.onResult(
                    json.encodeToString(songListSerializer, songs),
                    null,
                )
            } catch (e: Throwable) {
                callback.onResult(null, e.message ?: e.toString())
            }
        }
    }
}
