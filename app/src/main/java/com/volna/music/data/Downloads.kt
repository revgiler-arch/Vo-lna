package com.volna.music.data

import com.volna.music.App
import com.volna.music.net.Net
import com.volna.music.net.OkDownloader
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import org.schabi.newpipe.extractor.services.youtube.YoutubeParsingHelper
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile

/**
 * Скачанная музыка. Файлы лежат во внутренней папке «Волны» — их не видно в галерее,
 * «Музыке» и файлах телефона, и они удаляются вместе с приложением. Слушать можно без интернета.
 */
object Downloads {
    class Item(val track: Track, val file: File, val size: Long, val at: Long)

    private val dir by lazy { File(App.instance.filesDir, "downloads").apply { mkdirs() } }
    private val indexFile get() = File(dir, "index.json")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val queue = Channel<Track>(Channel.UNLIMITED)

    private val _items = MutableStateFlow<List<Item>>(emptyList())
    /** Скачанное, новое сверху. */
    val items: StateFlow<List<Item>> get() = _items

    private val _progress = MutableStateFlow<Map<String, Float>>(emptyMap())
    /** Что качается сейчас или ждёт очереди: id → доля 0..1 (0 — ещё в очереди). */
    val progress: StateFlow<Map<String, Float>> get() = _progress

    private val _errors = MutableStateFlow<String?>(null)
    val lastError: StateFlow<String?> get() = _errors

    @Volatile private var started = false

    private fun start() {
        if (started) return
        synchronized(this) {
            if (started) return
            started = true
            _items.value = load()
            scope.launch { for (t in queue) runCatching { downloadOne(t) } }
        }
    }

    fun init() = start()

    fun isDownloaded(id: String): Boolean = file(id) != null

    /** Файл скачанного трека или null. */
    fun file(id: String): File? {
        start()
        return _items.value.firstOrNull { it.track.id == id }?.file?.takeIf { it.exists() && it.length() > 0 }
    }

    fun enqueue(tracks: List<Track>) {
        start()
        val busy = _progress.value.keys
        val todo = tracks.distinctBy { it.id }.filter { !isDownloaded(it.id) && it.id !in busy }
        if (todo.isEmpty()) return
        _progress.value = _progress.value + todo.associate { it.id to 0f }
        todo.forEach { queue.trySend(it) }
    }

    fun delete(id: String) {
        start()
        _items.value.firstOrNull { it.track.id == id }?.file?.delete()
        _items.value = _items.value.filterNot { it.track.id == id }
        save()
    }

    fun totalSize(): Long = _items.value.sumOf { it.size }

    // ---------- загрузка ----------

    private fun downloadOne(t: Track) {
        try {
            var lastError: Exception? = null
            repeat(2) { attempt ->
                try {
                    if (attempt > 0) Yt.forget(t.id) // ссылка могла протухнуть — берём свежую
                    val url = Yt.resolveAudioUrl(t.id)
                    val f = fetch(t.id, url)
                    _items.value = listOf(Item(t, f, f.length(), System.currentTimeMillis())) +
                        _items.value.filterNot { it.track.id == t.id }
                    save()
                    return
                } catch (e: Exception) {
                    lastError = e
                }
            }
            _errors.value = "Не удалось скачать «${t.title}»: ${lastError?.message ?: "ошибка"}"
        } finally {
            _progress.value = _progress.value - t.id
        }
    }

    /** Качаем кусками по 1 МБ (YouTube не любит один огромный запрос). */
    private fun fetch(id: String, url: String): File {
        val ua = YtFallback.userAgentFor(url)
            ?: if (YoutubeParsingHelper.isVisionOsStreamingUrl(url)) YoutubeParsingHelper.getVisionOsUserAgent(null)
            else OkDownloader.USER_AGENT
        val part = File(dir, "$id.part")
        part.delete()
        val chunk = 1L shl 20
        var pos = 0L
        var total = -1L
        RandomAccessFile(part, "rw").use { out ->
            while (total < 0 || pos < total) {
                val end = if (total > 0) minOf(pos + chunk, total) - 1 else pos + chunk - 1
                val req = Request.Builder().url(url).header("User-Agent", ua).header("Range", "bytes=$pos-$end").build()
                Net.client.newCall(req).execute().use { r ->
                    if (r.code != 206 && r.code != 200) throw IOException("HTTP ${r.code}")
                    if (total < 0) {
                        total = r.header("Content-Range")?.substringAfter('/')?.toLongOrNull()
                            ?: r.body?.contentLength()?.takeIf { r.code == 200 && it > 0 }
                            ?: throw IOException("неизвестный размер")
                    }
                    val bytes = r.body?.bytes() ?: throw IOException("пустой ответ")
                    if (bytes.isEmpty()) throw IOException("пустой ответ")
                    out.seek(pos)
                    out.write(bytes)
                    pos += bytes.size
                    if (r.code == 200) pos = total // сервер отдал всё сразу
                }
                _progress.value = _progress.value + (id to (pos.toFloat() / total).coerceIn(0.01f, 1f))
            }
        }
        val dest = File(dir, "$id.audio")
        dest.delete()
        if (!part.renameTo(dest)) throw IOException("не удалось сохранить файл")
        return dest
    }

    // ---------- список ----------

    private fun load(): List<Item> = runCatching {
        val a = JSONArray(indexFile.readText())
        (0 until a.length()).mapNotNull { i ->
            val o = a.getJSONObject(i)
            val f = File(dir, o.getString("file"))
            if (!f.exists()) return@mapNotNull null
            Item(
                Track(o.getString("id"), o.optString("title"), o.optString("artist"),
                    o.optString("artistUrl").ifEmpty { null }, o.optString("thumb").ifEmpty { null }, o.optLong("dur")),
                f, f.length(), o.optLong("at"),
            )
        }
    }.getOrDefault(emptyList())

    @Synchronized
    private fun save() {
        val a = JSONArray(_items.value.map {
            JSONObject().put("id", it.track.id).put("title", it.track.title).put("artist", it.track.artist)
                .put("artistUrl", it.track.artistUrl ?: "").put("thumb", it.track.thumb ?: "")
                .put("dur", it.track.durationSec).put("file", it.file.name).put("at", it.at)
        })
        runCatching {
            val tmp = File(dir, "index.json.tmp")
            tmp.writeText(a.toString())
            tmp.renameTo(indexFile)
        }
    }
}
