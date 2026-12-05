package com.volna.music.data

import android.content.Context
import com.volna.music.App
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Последняя подборка главной и страницы исполнителей — на диске. При запуске главная
 * показывается сразу из кэша, а свежая подборка собирается в фоне.
 */
object HomeCache {
    private val prefs by lazy { App.instance.getSharedPreferences("home_cache", Context.MODE_PRIVATE) }

    fun save(key: String, list: List<Track>) {
        runCatching { prefs.edit().putString(key, tracksToJson(list).toString()).apply() }
    }

    fun load(key: String): List<Track> =
        runCatching { tracksFromJson(JSONArray(prefs.getString(key, "[]"))) }.getOrDefault(emptyList())

    // ---------- страницы исполнителей ----------

    private const val PAGE_TTL = 24 * 3_600_000L
    private val dir by lazy { File(App.instance.filesDir, "artist_pages").apply { mkdirs() } }

    fun savePage(p: ArtistPage) {
        runCatching {
            val o = JSONObject()
                .put("at", System.currentTimeMillis())
                .put("name", p.ref.name).put("id", p.ref.id)
                .put("songs", tracksToJson(p.songs))
                .put("similar", JSONArray(p.similar.map { JSONObject().put("n", it.name).put("i", it.id) }))
            File(dir, "${p.ref.id}.json").writeText(o.toString())
            // не копим бесконечно
            dir.listFiles()?.takeIf { it.size > 400 }?.sortedBy { it.lastModified() }?.take(100)?.forEach { it.delete() }
        }
    }

    fun loadPage(id: String): ArtistPage? = runCatching {
        val f = File(dir, "$id.json")
        if (!f.exists()) return null
        val o = JSONObject(f.readText())
        if (System.currentTimeMillis() - o.optLong("at") > PAGE_TTL) return null
        val sim = o.getJSONArray("similar")
        ArtistPage(
            ref = ArtistRef(o.optString("name"), o.optString("id")),
            songs = tracksFromJson(o.getJSONArray("songs")),
            similar = (0 until sim.length()).map { sim.getJSONObject(it).let { s -> ArtistRef(s.optString("n"), s.optString("i")) } },
        )
    }.getOrNull()

    // ---------- JSON ----------

    private fun tracksToJson(list: List<Track>) = JSONArray(list.map {
        JSONObject().put("i", it.id).put("t", it.title).put("a", it.artist)
            .put("u", it.artistUrl ?: "").put("th", it.thumb ?: "").put("d", it.durationSec)
    })

    private fun tracksFromJson(a: JSONArray): List<Track> = (0 until a.length()).mapNotNull { i ->
        val o = a.optJSONObject(i) ?: return@mapNotNull null
        val id = o.optString("i").ifEmpty { return@mapNotNull null }
        Track(id, o.optString("t"), o.optString("a"), o.optString("u").ifEmpty { null },
            o.optString("th").ifEmpty { null }, o.optLong("d"))
    }
}
