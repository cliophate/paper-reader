package io.github.cliophate.paper.data.local

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import io.github.cliophate.paper.data.api.readerLink
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * Feed icons, cached in memory and on disk. They can come from any host,
 * so this client never sees the Paper token or a cookie.
 */
class FeedIcons(
    private val directory: File,
    private val client: OkHttpClient = defaultClient,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val images = object : LruCache<String, Bitmap>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private val retryAfter = ConcurrentHashMap<String, Long>()
    private val slots = Semaphore(4)

    fun cached(url: String): Bitmap? = images.get(url)

    suspend fun load(url: String): Bitmap? = images.get(url) ?: withContext(Dispatchers.IO) {
        slots.withPermit {
            images.get(url)?.let { return@withPermit it }
            val file = File(directory, digest(url))
            val saved = file.takeIf { it.exists() }?.let { decode(it.readBytes()) }
            val image = saved ?: fetch(url, file) ?: return@withPermit null
            images.put(url, image)
            image
        }
    }

    private fun fetch(url: String, file: File): Bitmap? {
        if ((retryAfter[url] ?: 0) > now()) return null
        val bytes = try {
            url.toHttpUrlOrNull()?.let(::download)
        } catch (_: IOException) {
            null
        }
        val image = bytes?.let(::decode)
        if (image == null) {
            retryAfter[url] = now() + 300_000
            return null
        }
        try {
            directory.mkdirs()
            file.writeBytes(bytes)
        } catch (_: IOException) {
            // The icon still shows. Paper fetches it again next time.
        }
        return image
    }

    private fun download(start: HttpUrl): ByteArray? {
        var url = start
        repeat(MAX_REDIRECTS + 1) {
            client.newCall(Request.Builder().url(url).header("Accept", "image/*").build()).execute().use { response ->
                if (response.isRedirect) {
                    val next = response.header("Location")?.let(url::resolve) ?: return null
                    // Each hop is a new request without credentials, and none may drop to HTTP.
                    if (readerLink(next.toString()) == null || (url.isHttps && !next.isHttps)) return null
                    url = next
                    return@repeat
                }
                if (!response.isSuccessful || response.body.contentLength() > MAX_BYTES) return null
                val source = response.body.source()
                if (source.request(MAX_BYTES + 1)) return null
                return source.readByteArray()
            }
        }
        return null
    }

    fun clear() {
        images.evictAll()
        retryAfter.clear()
        directory.listFiles()?.forEach { it.delete() }
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val longest = maxOf(bounds.outWidth, bounds.outHeight)
        if (longest <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = 1
            while (longest / (inSampleSize * 2) >= TARGET_PIXELS) inSampleSize *= 2
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private fun digest(url: String) =
        MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).joinToString("") { "%02x".format(it) }

    private companion object {
        const val MAX_REDIRECTS = 3
        const val MAX_BYTES = 512L * 1024
        const val TARGET_PIXELS = 96

        val defaultClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .followRedirects(false)
                .followSslRedirects(false)
                .cookieJar(CookieJar.NO_COOKIES)
                .callTimeout(12, TimeUnit.SECONDS)
                .build()
        }
    }
}
