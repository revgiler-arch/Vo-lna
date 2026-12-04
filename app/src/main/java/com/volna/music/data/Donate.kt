package com.volna.music.data

import android.content.Context
import com.volna.music.App
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/**
 * «Поддержать разработчиков». Способы лежат в файле donate.json в репозитории —
 * их можно менять без обновления приложения. Последний ответ запоминаем (работает без сети).
 */
object Donate {
    private const val URL = "https://raw.githubusercontent.com/revgiler-arch/Vo-lna/main/donate.json"

    /** [url] — открыть ссылку; [copy] — показать и скопировать (номер кошелька/карты). */
    class Method(val title: String, val note: String?, val url: String?, val copy: String?)

    class Info(val message: String, val methods: List<Method>)

    private val prefs by lazy { App.instance.getSharedPreferences("donate", Context.MODE_PRIVATE) }
    private val http = OkHttpClient.Builder().connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()

    fun cached(): Info? = prefs.getString("json", null)?.let { runCatching { parse(it) }.getOrNull() }

    suspend fun load(): Info = withContext(Dispatchers.IO) {
        val text = runCatching {
            http.newCall(Request.Builder().url(URL).header("Cache-Control", "no-cache").build()).execute().use { r ->
                if (!r.isSuccessful) error("HTTP ${r.code}")
                r.body?.string().orEmpty()
            }
        }.getOrNull()
        val info = text?.let { runCatching { parse(it) }.getOrNull() }
        if (info != null) prefs.edit().putString("json", text).apply()
        info ?: cached() ?: Info(DEFAULT_MESSAGE, emptyList())
    }

    private fun parse(s: String): Info {
        val j = JSONObject(s)
        val arr = j.optJSONArray("methods")
        val methods = (0 until (arr?.length() ?: 0)).mapNotNull { i ->
            val m = arr!!.optJSONObject(i) ?: return@mapNotNull null
            val title = m.optString("title").ifBlank { return@mapNotNull null }
            Method(
                title = title,
                note = m.optString("note").ifBlank { null },
                url = m.optString("url").ifBlank { null },
                copy = m.optString("copy").ifBlank { null },
            ).takeIf { it.url != null || it.copy != null }
        }
        return Info(j.optString("message").ifBlank { DEFAULT_MESSAGE }, methods)
    }

    private const val DEFAULT_MESSAGE =
        "«Волна» бесплатная и без рекламы. Если она вам нравится — можно поддержать разработку."
}
