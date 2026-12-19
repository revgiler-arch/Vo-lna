package com.volna.music

import android.annotation.SuppressLint
import android.os.Bundle
import android.webkit.CookieManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.volna.music.net.Captcha

/**
 * Проверка Google «я не робот» прямо в приложении. Открываем YouTube: если Google просит капчу,
 * откроется её страница (/sorry/). Как только вы её прошли и вернулись на YouTube — запоминаем
 * пропуск (cookie) и закрываемся.
 */
class CaptchaActivity : ComponentActivity() {
    private val cookies = CookieManager.getInstance()
    private var sawCaptcha = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val web = WebView(this)
        cookies.setAcceptCookie(true)
        cookies.setAcceptThirdPartyCookies(web, true)
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.settings.userAgentString = web.settings.userAgentString.replace("; wv", "")
        web.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String) = check(url)
        }
        ViewCompat.setOnApplyWindowInsetsListener(web) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        setContentView(web)
        web.loadUrl("https://www.youtube.com/results?search_query=music")
    }

    private fun check(url: String) {
        if ("/sorry/" in url) {
            if (!sawCaptcha) Toast.makeText(this, "Отметьте «Я не робот» и пройдите проверку", Toast.LENGTH_LONG).show()
            sawCaptcha = true
            return
        }
        if (!url.contains("youtube.com")) return
        val exemption = listOf("https://www.youtube.com", "https://www.google.com", "https://google.com")
            .flatMap { (cookies.getCookie(it) ?: "").split(';') }
            .map { it.trim() }
            .firstOrNull { it.startsWith("GOOGLE_ABUSE_EXEMPTION=") }
        cookies.flush()
        when {
            exemption != null -> {
                Captcha.save(exemption)
                Toast.makeText(this, "Проверка пройдена", Toast.LENGTH_SHORT).show()
                setResult(RESULT_OK)
                finish()
            }
            !sawCaptcha -> {
                // Google сейчас капчу не просит — значит, мешает именно «вход для подтверждения»
                Captcha.required = false
                Toast.makeText(
                    this,
                    "Сейчас Google не просит капчу. Если музыка не играет — смените сеть или подождите пару минут.",
                    Toast.LENGTH_LONG,
                ).show()
                setResult(RESULT_OK)
                finish()
            }
        }
    }
}
