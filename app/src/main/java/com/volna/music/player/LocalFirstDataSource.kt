package com.volna.music.player

import android.net.Uri
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.FileDataSource
import androidx.media3.datasource.TransferListener
import com.volna.music.data.Downloads

/**
 * Скачанный трек играет прямо из файла (без интернета и без копии в кэше),
 * остальное — как обычно, через кэш и YouTube.
 */
@UnstableApi
class LocalFirstDataSource(private val online: DataSource) : DataSource {
    private val file = FileDataSource()
    private var active: DataSource? = null

    override fun addTransferListener(transferListener: TransferListener) {
        online.addTransferListener(transferListener)
        file.addTransferListener(transferListener)
    }

    override fun open(dataSpec: DataSpec): Long {
        val uri = dataSpec.uri
        val local = if (uri.scheme == MediaItems.SCHEME) uri.lastPathSegment?.let { Downloads.file(it) } else null
        return if (local != null) {
            active = file
            file.open(dataSpec.withUri(Uri.fromFile(local)))
        } else {
            active = online
            online.open(dataSpec)
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int = active!!.read(buffer, offset, length)

    override fun getUri(): Uri? = active?.uri

    override fun getResponseHeaders(): Map<String, List<String>> = active?.responseHeaders ?: emptyMap()

    override fun close() {
        try { active?.close() } finally { active = null }
    }

    class Factory(private val online: DataSource.Factory) : DataSource.Factory {
        override fun createDataSource(): DataSource = LocalFirstDataSource(online.createDataSource())
    }
}
