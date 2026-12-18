package com.volna.music.player

import android.app.PendingIntent
import android.content.Intent
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.volna.music.App
import com.volna.music.data.Continuation
import com.volna.music.data.QueueSource
import com.volna.music.data.Track
import com.volna.music.data.Yt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Фоновое воспроизведение: уведомление, кнопки на экране блокировки и в наушниках —
 * всё это даёт MediaSessionService из Media3.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaSessionService() {

    private var session: MediaSession? = null
    private lateinit var player: ExoPlayer
    private val scope = MainScope()
    private val db get() = App.instance.db

    private var radioJob: Job? = null
    private val retried = HashSet<String>()
    private val forcedFallback = HashSet<String>()
    private var autoRetries = 0
    private var skipsInRow = 0

    // учёт прослушивания текущего трека
    private var playRow = -1L
    private var playDurationSec = 0L
    private var listenedMs = 0L
    private var playingSince = 0L

    override fun onCreate() {
        super.onCreate()
        com.volna.music.Diag.mark(this, "service:create")

        val http = androidx.media3.datasource.okhttp.OkHttpDataSource.Factory(com.volna.music.net.Net.client)
        val resolving = ResolvingDataSource.Factory(http, StreamResolver)
        val cached = CacheDataSource.Factory()
            .setCache(AudioCache.get(this))
            .setUpstreamDataSourceFactory(resolving)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

        // звук проходит через BeatTap — для темы «RGB — под музыку»
        val renderers = object : androidx.media3.exoplayer.DefaultRenderersFactory(this) {
            override fun buildAudioSink(
                context: android.content.Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean,
            ): androidx.media3.exoplayer.audio.AudioSink =
                androidx.media3.exoplayer.audio.DefaultAudioSink.Builder(context)
                    .setAudioProcessors(arrayOf(BeatTap()))
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                    .build()
        }
        player = ExoPlayer.Builder(this, renderers)
            .setMediaSourceFactory(DefaultMediaSourceFactory(this).setDataSourceFactory(LocalFirstDataSource.Factory(cached)))
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                true, // ставим на паузу при звонке / другом плеере
            )
            .setHandleAudioBecomingNoisy(true) // пауза, когда выдернули наушники
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        player.addListener(listener)
        com.volna.music.Diag.mark(this, "service:player ok")

        val open = PendingIntent.getActivity(
            this, 0,
            packageManager.getLaunchIntentForPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        session = MediaSession.Builder(this, player)
            .setCallback(callback)
            .setSessionActivity(open)
            .build()
        com.volna.music.Diag.mark(this, "service:session ok")
        watchSleepTimer()
    }

    // ---------- таймер сна ----------

    private fun watchSleepTimer() {
        scope.launch {
            SleepTimer.endOfTrack.collect { on ->
                player.pauseAtEndOfMediaItems = on
                if (!on) player.volume = 1f
            }
        }
        scope.launch {
            var fading = false
            while (true) {
                val end = SleepTimer.endAt.value
                if (end == null) {
                    if (fading) { player.volume = 1f; fading = false }
                } else {
                    val left = end - System.currentTimeMillis()
                    when {
                        left <= 0 -> {
                            SleepTimer.cancel()
                            player.pause()
                            player.volume = 1f
                            fading = false
                        }
                        left < SleepTimer.FADE_MS -> {
                            fading = true
                            player.volume = (left.toFloat() / SleepTimer.FADE_MS).coerceIn(0.05f, 1f)
                        }
                        fading -> { player.volume = 1f; fading = false }
                    }
                }
                kotlinx.coroutines.delay(if (end != null && end - System.currentTimeMillis() < SleepTimer.FADE_MS + 2000) 250 else 1000)
            }
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo) = session

    // ---------- уведомление «Воспроизведение остановлено» ----------

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_RESUME -> { cancelStopped(); resume() }
            ACTION_DISMISS -> cancelStopped()
        }
        return super.onStartCommand(intent, flags, startId)
    }

    private fun resume() {
        if (player.mediaItemCount == 0) return
        player.currentMediaItem?.mediaId?.let(StreamResolver::invalidate)
        retried.clear(); forcedFallback.clear(); autoRetries = 0; skipsInRow = 0
        if (player.playbackState == Player.STATE_ENDED) {
            if (player.hasNextMediaItem()) player.seekToNextMediaItem() else { launchRadio(); return }
        }
        player.prepare()
        player.play()
    }

    private fun showStopped(text: String) {
        val nm = getSystemService(android.app.NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(ALERT_CHANNEL) == null) {
            nm.createNotificationChannel(
                android.app.NotificationChannel(
                    ALERT_CHANNEL, "Остановка воспроизведения", android.app.NotificationManager.IMPORTANCE_HIGH,
                ).apply { description = "Когда музыка остановилась и нужно нажать «Продолжить»" },
            )
        }
        fun action(a: String, code: Int) = PendingIntent.getService(
            this, code, Intent(this, PlaybackService::class.java).setAction(a),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open = PendingIntent.getActivity(
            this, 3, packageManager.getLaunchIntentForPackage(packageName),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = androidx.core.app.NotificationCompat.Builder(this, ALERT_CHANNEL)
            .setSmallIcon(com.volna.music.R.drawable.ic_stat_volna)
            .setContentTitle("Волна: музыка остановилась")
            .setContentText(text)
            .setStyle(androidx.core.app.NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(androidx.core.app.NotificationCompat.PRIORITY_HIGH)
            .setCategory(androidx.core.app.NotificationCompat.CATEGORY_STATUS)
            .setContentIntent(open)
            .setAutoCancel(true)
            .addAction(0, "Продолжить", action(ACTION_RESUME, 1))
            .addAction(0, "ОК", action(ACTION_DISMISS, 2))
            .build()
        runCatching { nm.notify(ALERT_ID, n) }
    }

    private fun cancelStopped() {
        getSystemService(android.app.NotificationManager::class.java)?.cancel(ALERT_ID)
    }

    companion object {
        const val ACTION_RESUME = "com.volna.music.RESUME"
        const val ACTION_DISMISS = "com.volna.music.DISMISS"
        private const val ALERT_CHANNEL = "alerts"
        private const val ALERT_ID = 4242
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // смахнули приложение: если музыка не играет — закрываемся
        if (!player.playWhenReady || player.mediaItemCount == 0) stopSelf()
    }

    override fun onDestroy() {
        finishCurrentPlay()
        scope.cancel()
        session?.run {
            player.release()
            release()
        }
        session = null
        super.onDestroy()
    }

    private val callback = object : MediaSession.Callback {
        override fun onAddMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: MutableList<MediaItem>,
        ): ListenableFuture<MutableList<MediaItem>> =
            Futures.immediateFuture(mediaItems.map(MediaItems::rebuild).toMutableList())
    }

    private val listener = object : Player.Listener {
        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            // «После этого трека»: плеер встал в конце трека — таймер отработал
            if (!playWhenReady && reason == Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM && SleepTimer.endOfTrack.value) {
                SleepTimer.cancel()
                if (player.hasNextMediaItem()) player.seekToNextMediaItem()
            }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            finishCurrentPlay()
            if (mediaItem != null) startPlay(mediaItem)
            extendRadioIfNeeded()
        }

        override fun onTimelineChanged(timeline: androidx.media3.common.Timeline, reason: Int) {
            extendRadioIfNeeded()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            val now = System.currentTimeMillis()
            if (isPlaying) {
                playingSince = now
                autoRetries = 0
                skipsInRow = 0
                cancelStopped()
            } else if (playingSince > 0) {
                listenedMs += now - playingSince
                playingSince = 0
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            val id = player.currentMediaItem?.mediaId ?: return
            StreamResolver.invalidate(id)
            val blocked = com.volna.music.ui.isBotBlock(error)
            com.volna.music.Diag.mark(this@PlaybackService, "player error: ${error.errorCodeName} blocked=$blocked")
            val http = generateSequence(error as Throwable) { it.cause?.takeIf { c -> c !== it } }
                .firstNotNullOfOrNull { (it as? androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException)?.responseCode }
            when {
                // ссылка могла протухнуть — сразу пробуем ещё раз
                !blocked && retried.add(id) -> { player.prepare(); player.play() }
                // свежая ссылка тоже 403 — основной клиент YouTube не пускает: берём ссылку запасным путём
                (http == 403 || http == 410) && forcedFallback.add(id) -> {
                    com.volna.music.data.YtFallback.markBlocked()
                    StreamResolver.invalidate(id)
                    player.prepare(); player.play()
                }
                // YouTube просит «подтвердить, что не бот» — подождём и попробуем сами один раз
                blocked && autoRetries < 1 -> {
                    autoRetries++
                    scope.launch {
                        kotlinx.coroutines.delay(15_000)
                        StreamResolver.invalidate(id)
                        player.prepare(); player.play()
                    }
                }
                // этот трек не играет — пропускаем, но не больше трёх подряд
                !blocked && player.hasNextMediaItem() && skipsInRow < 3 -> {
                    skipsInRow++
                    player.seekToNextMediaItem(); player.prepare(); player.play()
                }
                else -> showStopped(
                    if (blocked) "YouTube приостановил выдачу (проверка на бота). Нажмите «Продолжить»."
                    else "Не удалось загрузить трек: ${com.volna.music.ui.shortError(error)}",
                )
            }
        }

        override fun onPlaybackStateChanged(state: Int) {
            if (state != Player.STATE_ENDED || player.repeatMode != Player.REPEAT_MODE_OFF) return
            // таймер сна «после трека» остановил сам — продолжение не нужно
            if (SleepTimer.endOfTrack.value) return
            // очередь кончилась: догружаем продолжение; если так и не вышло — сообщаем
            launchRadio()
            scope.launch {
                kotlinx.coroutines.delay(35_000)
                if (player.playbackState == Player.STATE_ENDED) {
                    showStopped("Не удалось загрузить продолжение радио. Нажмите «Продолжить».")
                }
            }
        }
    }

    private fun startPlay(item: MediaItem) {
        val track = MediaItems.track(item)
        playDurationSec = track.durationSec
        listenedMs = 0
        playingSince = if (player.isPlaying) System.currentTimeMillis() else 0
        // запись в локальную SQLite — доли миллисекунды, делаем сразу
        db.saveTrack(track)
        playRow = db.addPlay(track.id)
    }

    private fun finishCurrentPlay() {
        val row = playRow
        if (row < 0) return
        if (playingSince > 0) {
            listenedMs += System.currentTimeMillis() - playingSince
            playingSince = System.currentTimeMillis()
        }
        val listened = listenedMs
        // пропуск = выключили в первые 30 секунд (и это не очень короткий трек)
        val skipped = listened < 30_000 && (playDurationSec == 0L || playDurationSec > 45)
        playRow = -1
        db.finishPlay(row, listened, skipped)
    }

    /** Сколько треков ещё впереди (с учётом «вперемешку»). */
    private fun remaining(): Int {
        val tl = player.currentTimeline
        if (tl.isEmpty) return 0
        var i = player.currentMediaItemIndex
        var n = 0
        while (n < 10) {
            i = tl.getNextWindowIndex(i, Player.REPEAT_MODE_OFF, player.shuffleModeEnabled)
            if (i == C.INDEX_UNSET) break
            n++
        }
        return n
    }

    /** Когда впереди осталось ≤ 3 трека — догружаем продолжение, очередь не кончается. */
    private fun extendRadioIfNeeded() {
        if (player.mediaItemCount == 0) return
        if (player.repeatMode != Player.REPEAT_MODE_OFF) return
        if (remaining() > 3 || radioJob?.isActive == true) return
        launchRadio()
    }

    private fun launchRadio() {
        if (radioJob?.isActive == true) return
        val seed = player.currentMediaItem?.mediaId ?: return

        radioJob = scope.launch {
            var add: List<Track> = emptyList()
            // до трёх попыток: сеть могла моргнуть, YouTube мог вернуть пусто
            for (attempt in 0 until 3) {
                val queued = (0 until player.mediaItemCount)
                    .map { player.getMediaItemAt(it).mediaId }.toSet()
                add = withContext(Dispatchers.IO) {
                    runCatching { Continuation.more(db, seed, queued, attempt) }.getOrDefault(emptyList())
                        .filter { it.id !in queued }
                }
                if (add.isNotEmpty()) break
                kotlinx.coroutines.delay(4_000L * (attempt + 1))
            }
            com.volna.music.Diag.mark(this@PlaybackService, "continue ${QueueSource.mode}: +${add.size}")
            if (add.isEmpty()) return@launch
            trimPlayed()
            val ended = player.playbackState == Player.STATE_ENDED
            player.addMediaItems(add.map(MediaItems::of))
            if (ended) {
                player.seekToNextMediaItem(); player.prepare(); player.play()
            }
        }
    }

    /** Бесконечная очередь не должна разрастаться: давно сыгранное (кроме последних 100) убираем. */
    private fun trimPlayed() {
        if (player.shuffleModeEnabled) return
        val cur = player.currentMediaItemIndex
        if (cur > 150) player.removeMediaItems(0, cur - 100)
    }
}
