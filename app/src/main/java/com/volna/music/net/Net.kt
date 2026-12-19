package com.volna.music.net

import okhttp3.Dns
import okhttp3.OkHttpClient
import java.net.Inet4Address
import java.util.concurrent.TimeUnit

/**
 * Один HTTP-клиент на всё, что связано с YouTube: и запрос ссылки, и скачивание звука.
 * YouTube привязывает ссылку на поток к адресу, с которого её получили. Если ссылку
 * спросить по IPv6, а звук качать по IPv4 (так бывает на старых Android и через раздачу
 * с телефона), сервер отвечает 403. Поэтому один клиент и всегда сначала IPv4.
 */
object Net {
    private val ipv4First = object : Dns {
        override fun lookup(hostname: String) =
            Dns.SYSTEM.lookup(hostname).sortedBy { if (it is Inet4Address) 0 else 1 }
    }

    val client: OkHttpClient = OkHttpClient.Builder()
        .dns(ipv4First)
        .addInterceptor(Captcha.interceptor)
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()
}
