package com.volna.music.net

import android.content.Context
import com.volna.music.App
import okhttp3.Interceptor

/**
 * Капча Google («я не робот»). Когда с вашего адреса слишком много запросов, YouTube отвечает 429
 * и просит пройти проверку. Её показываем в приложении (CaptchaActivity); после неё Google
 * выдаёт cookie GOOGLE_ABUSE_EXEMPTION — подставляем его во все запросы к YouTube.
 */
object Captcha {
    private val prefs by lazy { App.instance.getSharedPreferences("captcha", Context.MODE_PRIVATE) }
    private const val TTL = 12 * 3_600_000L

    /** YouTube только что ответил 429 — нужна проверка. */
    @Volatile
    var required = false

    fun cookie(): String? = runCatching {
        val c = prefs.getString("cookie", null) ?: return null
        if (System.currentTimeMillis() - prefs.getLong("at", 0) > TTL) null else c
    }.getOrNull()

    fun save(cookie: String) {
        prefs.edit().putString("cookie", cookie).putLong("at", System.currentTimeMillis()).apply()
        required = false
    }

    private fun isGoogle(host: String) =
        host.endsWith("youtube.com") || host.endsWith("googleapis.com") || host.endsWith("google.com")

    val interceptor = Interceptor { chain ->
        var req = chain.request()
        val c = cookie()
        if (c != null && isGoogle(req.url.host)) {
            val old = req.header("Cookie")
            req = req.newBuilder().header("Cookie", if (old.isNullOrBlank()) c else "$old; $c").build()
        }
        val r = chain.proceed(req)
        if (r.code == 429 && isGoogle(req.url.host)) required = true
        r
    }
}
