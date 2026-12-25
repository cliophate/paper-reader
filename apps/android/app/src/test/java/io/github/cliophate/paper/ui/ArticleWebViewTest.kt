package io.github.cliophate.paper.ui

import android.content.Context
import android.net.Uri
import android.view.ActionMode
import android.view.MenuItem
import android.view.View
import android.webkit.WebResourceRequest
import android.widget.FrameLayout
import android.widget.PopupMenu
import io.github.cliophate.paper.R
import io.github.cliophate.paper.context
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.Passages
import io.github.cliophate.paper.ui.reader.ArticleWebView
import io.github.cliophate.paper.ui.reader.PassageAction
import io.github.cliophate.paper.ui.reader.ReaderPage
import io.github.cliophate.paper.ui.reader.ReaderTemplate
import io.github.cliophate.paper.ui.reader.UpNext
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

    @Test fun `files, content providers and storage are off`() {
        assertFalse(view.settings.allowFileAccess)
        assertFalse(view.settings.allowContentAccess)
        assertFalse(view.settings.domStorageEnabled)
        assertEquals(100, view.settings.textZoom)
    }

    @Test fun `serves the page with its policy and the bundled fonts`() {
        view.show(page, 0.0)
        val document = load(shadowOf(view).lastLoadedUrl)!!
        assertEquals(page.html, document.data.reader().readText())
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

    @Test fun `the footer and note markers go to Paper, not to a browser`() {
        val client = shadowOf(view).webViewClient
        val log = mutableListOf<String>()
        view.onNext = { log += "next" }
        view.onPassageTap = { log += it }
        assertTrue(client.shouldOverrideUrlLoading(view, request(ReaderTemplate.NEXT, gesture = false)))
        assertTrue(log.isEmpty())
        client.shouldOverrideUrlLoading(view, request(ReaderTemplate.NEXT))
        client.shouldOverrideUrlLoading(view, request("${Passages.LINK}feed-0-4"))
        assertEquals(listOf("next", "feed-0-4"), log)
        assertTrue(links.isEmpty())
    }

    @Test fun `a new footer changes in place`() {
        view.show(page, 0.0)
        val first = shadowOf(view).lastLoadedUrl
        shadowOf(view).webViewClient.onPageFinished(view, first)
        view.show(page.copy(next = UpNext("Up next", "Tides \"now\" </script>")), 0.0)
        assertEquals(first, shadowOf(view).lastLoadedUrl)
        val script = shadowOf(view).lastEvaluatedJavascript
        assertTrue(script.contains("""paperReader.footer("Up next", "Tides \"now\" </script>")"""))
        assertTrue("A reload in between must not get the change", script.contains("""if (location.href !== "$first") return null;"""))
        assertTrue("A later load serves the new footer", load(first)!!.data.reader().readText().contains("Tides &quot;now&quot;"))
    }

    // The menu around a selection

    private class Menu(context: Context) : ActionMode() {
        val items = PopupMenu(context, View(context)).menu
        var finished = false
        override fun getMenu() = items
        override fun finish() { finished = true }
        override fun invalidate() = Unit
        override fun setTitle(title: CharSequence?) = Unit
        override fun setTitle(id: Int) = Unit
        override fun setSubtitle(title: CharSequence?) = Unit
        override fun setSubtitle(id: Int) = Unit
        override fun setCustomView(view: View?) = Unit
        override fun getTitle(): CharSequence = ""
        override fun getSubtitle(): CharSequence = ""
        override fun getCustomView(): View? = null
        override fun getMenuInflater() = throw UnsupportedOperationException()
    }

    /** Stands in for WebView's own menu, which starts over each time it is prepared. */
    private val original = object : ActionMode.Callback {
        val clicked = mutableListOf<Int>()
        override fun onCreateActionMode(mode: ActionMode, menu: android.view.Menu) = true
        override fun onPrepareActionMode(mode: ActionMode, menu: android.view.Menu): Boolean {
            menu.clear()
            menu.add(0, 1, 0, "Copy")
            return true
        }
        override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = clicked.add(item.itemId)
        override fun onDestroyActionMode(mode: ActionMode) = Unit
    }

    private fun select(actions: List<PassageAction>): Pair<ActionMode.Callback, Menu> {
        var wrapped: ActionMode.Callback? = null
        val parent = object : FrameLayout(context) {
            override fun startActionModeForChild(child: View, callback: ActionMode.Callback, type: Int): ActionMode? {
                wrapped = callback
                return null
            }
        }
        parent.addView(view)
        view.passageActions = actions
        view.startActionMode(original, ActionMode.TYPE_FLOATING)
        val mode = Menu(context)
        val callback = wrapped!!
        assertTrue(callback.onCreateActionMode(mode, mode.items))
        assertTrue(callback.onPrepareActionMode(mode, mode.items))
        return callback to mode
    }

    private val Menu.titles get() = (0 until items.size()).map { items.getItem(it).title.toString() }

    @Test fun `selected text offers Paper's actions beside Android's`() {
        val (callback, mode) = select(PassageAction.entries)
        assertEquals(setOf("Highlight", "Note", "Send to Kirby", "Discuss", "Copy"), mode.titles.toSet())
        callback.onPrepareActionMode(mode, mode.items)
        assertEquals("Nothing doubles", 5, mode.titles.size)
        callback.onActionItemClicked(mode, mode.items.findItem(1))
        assertEquals(listOf(1), original.clicked)
    }

    @Test fun `unconfigured services stay out of the menu`() {
        val (_, mode) = select(listOf(PassageAction.Highlight, PassageAction.Note))
        assertEquals(setOf("Highlight", "Note", "Copy"), mode.titles.toSet())
    }

    @Test fun `the selection is checked before anything uses it`() {
        val received = mutableListOf<Pair<PassageAction, PassageAnchor?>>()
        view.onPassageAction = { action, anchor -> received += action to anchor }
        view.show(page, 0.0)
        val (callback, mode) = select(PassageAction.entries)
        fun answer(value: String?) {
            callback.onActionItemClicked(mode, mode.items.findItem(R.id.passage_note))
            assertTrue(shadowOf(view).lastEvaluatedJavascript.contains("return paperReader.selection();"))
            shadowOf(view).lastEvaluatedJavascriptCallback.onReceiveValue(value)
        }
        fun anchor(exact: String, start: Int, end: Int) =
            """{"body":"feed","quote":{"exact":"$exact","prefix":"","suffix":""},"position":{"start":$start,"end":$end}}"""
        answer(anchor("bird", 5, 9))
        assertTrue("Finishing clears the selection, so it comes last", mode.finished)
        assertEquals(PassageAction.Note, received.single().first)
        assertEquals("bird", received.single().second!!.quote.exact)
        for (bad in listOf(
            "null", null, "\"text\"", "{}", anchor("bird", 5, 6), anchor("bird", -4, 0), anchor(" ", 0, 1), anchor("x".repeat(32_001), 0, 32_001),
        )) {
            answer(bad)
            assertNull(received.last().second)
        }
    }

    @Test fun `the same page doesn't reload and a changed one does`() {
        view.show(page, 0.0)
        val first = shadowOf(view).lastLoadedUrl
        view.show(page.copy(), 0.5)
        assertEquals(first, shadowOf(view).lastLoadedUrl)
        view.show(page.copy(content = "<p>Bigger</p>"), 0.5)
        assertNotEquals(first, shadowOf(view).lastLoadedUrl)
    }
}
