package io.github.cliophate.paper.sync

import android.graphics.Bitmap
import android.os.Looper
import androidx.work.ListenableWorker
import androidx.work.testing.TestListenableWorkerBuilder
import io.github.cliophate.paper.PaperApplication
import io.github.cliophate.paper.context
import io.github.cliophate.paper.data.local.ImageCache
import io.github.cliophate.paper.data.sync.SyncWorker
import io.github.cliophate.paper.eventually
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class BackgroundTest {
    @get:Rule val folder = TemporaryFolder()

    private val png = ByteArrayOutputStream().also {
        Bitmap.createBitmap(300, 300, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it)
    }.toByteArray()

    private fun image() = MockResponse.Builder().body(Buffer().write(png)).build()
    private fun redirect(to: String) = MockResponse.Builder().code(302).setHeader("Location", to).build()

    @Config(application = PaperApplication::class)
    @Test fun `background sync does nothing while signed out`() {
        val worker = TestListenableWorkerBuilder<SyncWorker>(context).build()
        // WorkManager calls from its own thread while the app finishes launching on the main one.
        val result = CoroutineScope(Dispatchers.IO).async { worker.doWork() }
        eventually {
            shadowOf(Looper.getMainLooper()).idle()
            result.isCompleted
        }
        assertEquals(ListenableWorker.Result.success(), runBlocking { result.await() })
    }

    @Test fun `icons are fetched without credentials, shrunk and kept on disk`() = runBlocking {
        MockWebServer().use { web ->
            web.start()
            web.enqueue(redirect("/real.png"))
            web.enqueue(image())
            val url = web.url("/icon.png").toString()
            val icon = ImageCache(folder.root).load(url)!!
            assertEquals(150, icon.width)
            repeat(2) {
                val request = web.takeRequest()
                assertNull(request.headers["Authorization"])
                assertNull(request.headers["Cookie"])
            }
            assertNotNull("From disk", ImageCache(folder.root).load(url))
            assertEquals(2, web.requestCount)
        }
    }

    @Test fun `icons that loop, balloon or aren't images fall back and wait`() = runBlocking {
        MockWebServer().use { web ->
            web.start()
            var now = 0L
            val icons = ImageCache(folder.root, now = { now })
            repeat(4) { web.enqueue(redirect("/again")) }
            assertNull(icons.load(web.url("/loop").toString()))
            assertNull("Not retried yet", icons.load(web.url("/loop").toString()))
            assertEquals(4, web.requestCount)
            web.enqueue(MockResponse(body = "x".repeat(600 * 1024)))
            assertNull(icons.load(web.url("/big").toString()))
            web.enqueue(MockResponse(body = "<svg/>"))
            assertNull(icons.load(web.url("/text").toString()))
            now += 300_001
            web.enqueue(image())
            assertNotNull(icons.load(web.url("/loop").toString()))
        }
    }
}
