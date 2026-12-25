package io.github.cliophate.paper.ui

import android.net.Uri
import android.webkit.WebResourceRequest
import io.github.cliophate.paper.context
import io.github.cliophate.paper.ui.reader.ArticleWebView
import io.github.cliophate.paper.ui.reader.ReaderPage
import io.github.cliophate.paper.ui.reader.ReaderTemplate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
class ArticleWebViewTest {
    private lateinit var view: ArticleWebView
    private val links = mutableListOf<String>()
    private val page = ReaderPage("a", "<p>Hello</p>", "default-src 'none'")

    @Before fun create() {
        view = ArticleWebView(context).apply { onLink = { links += it } }
    }

    private fun request(url: String, gesture: Boolean = true, main: Boolean = true) = object : WebResourceRequest {
        override fun getUrl(): Uri = Uri.parse(url)
        override fun isForMainFrame() = main
        override fun isRedirect() = false
        override fun hasGesture() = gesture
        override fun getMethod() = "GET"
        override fun getRequestHeaders() = emptyMap<String, String>()
    }

    private fun load(url: String) = shadowOf(view).webViewClient.shouldInterceptRequest(view, request(url))

    @Test fun `scripts, files and content providers are off`() {
        assertFalse(view.settings.javaScriptEnabled)
        assertFalse(view.settings.allowFileAccess)
        assertFalse(view.settings.allowContentAccess)
        assertFalse(view.settings.domStorageEnabled)
        assertEquals(100, view.settings.textZoom)
    }

    @Test fun `serves the page with its policy and the bundled fonts`() {
        view.show(page, 0.0)
        val document = load(shadowOf(view).lastLoadedUrl)!!
        assertEquals("<p>Hello</p>", document.data.reader().readText())
        assertEquals("default-src 'none'", document.responseHeaders["Content-Security-Policy"])
        val font = load("${ReaderTemplate.ORIGIN}${ReaderTemplate.FONT_PATH}literata-latin-wght-normal.woff2")!!
        assertEquals("font/woff2", font.mimeType)
        assertTrue(font.data.readBytes().decodeToString(0, 4) == "wOF2")
    }

    @Test fun `nothing else on the app's origin resolves, and nothing reaches the network`() {
        for (path in listOf("/assets/reader/ReaderFonts.css", "${ReaderTemplate.FONT_PATH}../ReaderFonts.css", "${ReaderTemplate.FONT_PATH}missing.woff2", "/")) {
            assertNull(path, load(ReaderTemplate.ORIGIN + path)!!.data)
        }
        assertNull("Images load normally", load("https://cdn.example.org/a.png"))
    }

    @Test fun `only a tap follows a link, and never inside the reader`() {
        val client = shadowOf(view).webViewClient
        assertTrue(client.shouldOverrideUrlLoading(view, request("https://example.org/", gesture = false)))
        assertTrue(client.shouldOverrideUrlLoading(view, request("https://example.org/frame", main = false)))
        assertTrue(links.isEmpty())
        assertTrue(client.shouldOverrideUrlLoading(view, request("https://example.org/story")))
        assertEquals(listOf("https://example.org/story"), links)
    }

    @Test fun `the same page doesn't reload and a changed one does`() {
        view.show(page, 0.0)
        val first = shadowOf(view).lastLoadedUrl
        view.show(page.copy(), 0.5)
        assertEquals(first, shadowOf(view).lastLoadedUrl)
        view.show(page.copy(html = "<p>Bigger</p>"), 0.5)
        assertNotEquals(first, shadowOf(view).lastLoadedUrl)
    }
}
