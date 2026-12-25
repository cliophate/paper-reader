package io.github.cliophate.paper.ui.reader

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.os.SystemClock
import android.view.ActionMode
import android.view.GestureDetector
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewAssetLoader
import io.github.cliophate.paper.R
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.Passages
import kotlin.math.roundToInt
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.serializer

/** What someone can do with selected text. Kirby and Discuss only appear when the server has them. */
enum class PassageAction(val title: String, val itemId: Int) {
    Highlight("Highlight", R.id.passage_highlight),
    Note("Note", R.id.passage_note),
    Kirby("Send to Kirby", R.id.passage_kirby),
    Discuss("Discuss", R.id.passage_discuss),
}

/** Asks the reader to scroll to a passage. A new [request] repeats an earlier one. */
data class Reveal(val passage: String, val request: Int)

/**
 * Shows one [ReaderPage]. Its policy blocks every script, inline handler, frame and plugin, so
 * an article can't run code. JavaScript is on only so [evaluateJavascript] works, which that
 * policy doesn't cover. Paper uses it to read the selection, find a tapped highlight, scroll
 * to a passage and update the footer. There is no bridge back into the app, and everything
 * the page returns is checked as untrusted input.
 */
class ArticleWebView(context: Context) : WebView(context) {
    var onProgress: (Float) -> Unit = {}
    var onScrolled: (articleId: String, fraction: Double) -> Unit = { _, _ -> }
    var onLink: (String) -> Unit = {}
    var onCrash: () -> Unit = {}
    var onNext: () -> Unit = {}

    /** The key of a highlight someone tapped. */
    var onPassageTap: (String) -> Unit = {}

    /** The anchor is null when the selection isn't article text. */
    var onPassageAction: (PassageAction, PassageAnchor?) -> Unit = { _, _ -> }
    var onRevealed: (Reveal, found: Boolean) -> Unit = { _, _ -> }

    /** Added to Android's own text selection menu. */
    var passageActions: List<PassageAction> = emptyList()

    private sealed interface Target {
        data class Fraction(val value: Double) : Target
        data class Passage(val reveal: Reveal) : Target
    }

    private val document = DocumentHandler()
    private var address = ""
    private var loads = 0
    private var finished = false
    private var lastRange = NO_RANGE
    private var restoreUntil = 0L
    private var selecting = false
    private var tapDismissesSelection = false

    /** Where to hold the page while fonts and images change its height. Null once someone scrolls. */
    private var target: Target? = null
    private var asked: Reveal? = null
    private var answered: Reveal? = null
    private var fraction = 0.0

    private val library by lazy {
        listOf("ReaderPassage.js", "ReaderSelection.js").joinToString("\n") { name ->
            context.assets.open("reader/$name").bufferedReader().use { it.readText() }
        }
    }

    private val assets = WebViewAssetLoader.Builder()
        .addPathHandler(ReaderTemplate.FONT_PATH, FontHandler(context.applicationContext))
        .addPathHandler(ReaderTemplate.DOCUMENT_PATH, document)
        .build()

    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(event: MotionEvent): Boolean {
            if (!tapDismissesSelection) tapped(event.x, event.y)
            return false
        }
    })

    init {
        settings.apply {
            // The page's policy blocks its own scripts. See the class comment.
            @SuppressLint("SetJavaScriptEnabled")
            javaScriptEnabled = true
            javaScriptCanOpenWindowsAutomatically = false
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            mediaPlaybackRequiresUserGesture = true
            setGeolocationEnabled(false)
            // The template already applies the system font size.
            textZoom = 100
        }
        CookieManager.getInstance().setAcceptCookie(false)
        isHorizontalScrollBarEnabled = false
        webViewClient = Client()
        setOnScrollChangeListener { _, _, y, _, _ -> scrolled(y) }
    }

    fun show(next: ReaderPage, position: Double, reveal: Reveal? = null) {
        val current = document.page
        val wanted = reveal?.takeIf { it != asked }
        if (wanted != null) asked = wanted
        document.page = next
        if (current != null && current.copy(next = next.next) == next) {
            if (current.next != next.next && finished) updateFooter()
            if (wanted != null) {
                target = Target.Passage(wanted)
                if (finished) startRestoring()
            }
            return
        }
        val sameArticle = current?.articleId == next.articleId
        // A new font, highlight or full-text body keeps the place the reader has reached.
        target = when {
            wanted != null -> Target.Passage(wanted)
            sameArticle && target is Target.Passage -> target
            else -> Target.Fraction(if (sameArticle) fraction else position)
        }
        if (!sameArticle) fraction = position
        loads += 1
        lastRange = NO_RANGE
        restoreUntil = 0
        finished = false
        address = "${ReaderTemplate.DOCUMENT}-$loads"
        loadUrl(address)
    }

    /** Runs [expression] in the page that is showing now. Null after a reload or a script error. */
    private fun evaluate(expression: String, result: (String?) -> Unit = {}) {
        val page = address
        evaluateJavascript(
            "(() => {\nif (location.href !== ${quote(page)}) return null;\n$library\nreturn $expression;\n})()",
        ) { value -> result(value?.takeIf { it != "null" && page == address }) }
    }

    private fun quote(text: String) = PaperJson.encodeToString(String.serializer(), text)

    private fun updateFooter() {
        val next = document.page?.next
        evaluate("paperReader.footer(${quote(next?.label.orEmpty())}, ${quote(next?.title.orEmpty())})")
    }

    private fun tapped(x: Float, y: Float) {
        val density = resources.displayMetrics.density
        evaluate("paperReader.passageAt(${x / density}, ${y / density})") { value ->
            decode(String.serializer(), value)?.let(onPassageTap)
        }
    }

    private fun takeSelection(action: PassageAction, mode: ActionMode) = evaluate("paperReader.selection()") { value ->
        val anchor = decode(PassageAnchor.serializer(), value)?.takeIf {
            it.quote.exact.isNotBlank() && it.quote.exact.length <= PassageAnchor.MAX_LENGTH &&
                it.position.start >= 0 && it.position.end - it.position.start == it.quote.exact.length
        }
        // Finishing clears the selection, so it waits until Paper has read it.
        mode.finish()
        onPassageAction(action, anchor)
    }

    private fun <T> decode(strategy: KSerializer<T>, value: String?): T? = value?.let {
        try {
            PaperJson.decodeFromString(strategy, it)
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    override fun startActionMode(callback: ActionMode.Callback, type: Int): ActionMode? =
        super.startActionMode(SelectionMenu(callback), type)

    /** Puts Paper's actions in front of Copy and Share. Everything else stays WebView's. */
    private inner class SelectionMenu(private val original: ActionMode.Callback) : ActionMode.Callback2() {
        // WebView clears the menu each time it prepares it, so the items go in again.
        private fun fill(menu: Menu): Boolean {
            val missing = passageActions.filter { menu.findItem(it.itemId) == null }
            missing.forEach { menu.add(Menu.NONE, it.itemId, Menu.NONE, it.title) }
            return missing.isNotEmpty()
        }

        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
            fill(menu)
            selecting = original.onCreateActionMode(mode, menu)
            if (selecting) fill(menu)
            return selecting
        }

        override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean {
            val changed = original.onPrepareActionMode(mode, menu)
            return fill(menu) || changed
        }

        override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
            val action = PassageAction.entries.firstOrNull { it.itemId == item.itemId }
                ?: return original.onActionItemClicked(mode, item)
            takeSelection(action, mode)
            return true
        }

        override fun onDestroyActionMode(mode: ActionMode) {
            selecting = false
            original.onDestroyActionMode(mode)
        }

        override fun onGetContentRect(mode: ActionMode, view: View, outRect: Rect) {
            if (original is ActionMode.Callback2) original.onGetContentRect(mode, view, outRect)
            else super.onGetContentRect(mode, view, outRect)
        }
    }

    private fun scrolled(y: Int) {
        val range = scrollRange()
        val value = if (range > 0) (y.toDouble() / range).coerceIn(0.0, 1.0) else 0.0
        onProgress(value.toFloat())
        if (target != null) return
        fraction = value
        document.page?.let { onScrolled(it.articleId, value) }
    }

    private fun scrollRange() = computeVerticalScrollRange() - height

    private val restore = object : Runnable {
        override fun run() {
            val wanted = target ?: return
            val range = scrollRange()
            if (range != lastRange) {
                lastRange = range
                when (wanted) {
                    is Target.Fraction -> if (range > 0) scrollTo(0, (range * wanted.value).roundToInt())
                    is Target.Passage -> evaluate("paperReader.reveal(${quote(Passages.ELEMENT + wanted.reveal.passage)})") {
                        // A page that is still arriving may just not have the passage yet.
                        if (answered != wanted.reveal && (it == "true" || finished)) {
                            answered = wanted.reveal
                            onRevealed(wanted.reveal, it == "true")
                        }
                    }
                }
            }
            if (SystemClock.uptimeMillis() < restoreUntil) {
                postDelayed(this, 100)
            } else {
                target = null
                // The passage is a new place in the article, not the one it was opened at.
                if (wanted is Target.Passage) scrolled(scrollY)
            }
        }
    }

    private fun startRestoring() {
        restoreUntil = SystemClock.uptimeMillis() + RESTORE_WINDOW
        lastRange = NO_RANGE
        removeCallbacks(restore)
        post(restore)
    }

    private fun release() {
        target = null
        removeCallbacks(restore)
    }

    // WebView turns touches into clicks itself. This only notes that someone took over the scroll.
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            release()
            tapDismissesSelection = selecting
        }
        taps.onTouchEvent(event)
        return super.onTouchEvent(event)
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_SCROLL) release()
        return super.onGenericMotionEvent(event)
    }

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url
            if (url.host != WebViewAssetLoader.DEFAULT_DOMAIN) return null
            // Nothing for the app's own origin may reach the network.
            return assets.shouldInterceptRequest(url) ?: WebResourceResponse(null, null, null)
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            // Only a tap opens a link. The page itself can't navigate anywhere.
            if (!request.isForMainFrame || !request.hasGesture()) return true
            val url = request.url.toString()
            when {
                url == ReaderTemplate.NEXT -> onNext()
                url.startsWith(Passages.LINK) -> onPassageTap(url.removePrefix(Passages.LINK))
                else -> onLink(url)
            }
            return true
        }

        override fun onPageCommitVisible(view: WebView, url: String) = startRestoring()

        override fun onPageFinished(view: WebView, url: String) {
            if (url != address) return
            clearHistory()
            finished = true
            // It can have changed while the page was loading.
            updateFooter()
            startRestoring()
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            onCrash()
            return true
        }
    }

    /** WebView asks for resources on its own thread, so this holds the page apart from the view. */
    private class DocumentHandler : WebViewAssetLoader.PathHandler {
        @Volatile var page: ReaderPage? = null

        override fun handle(path: String): WebResourceResponse? = page?.let {
            val headers = mapOf("Content-Security-Policy" to it.policy, "Cache-Control" to "no-store")
            WebResourceResponse("text/html", "utf-8", 200, "OK", headers, it.html.byteInputStream())
        }
    }

    private class FontHandler(private val context: Context) : WebViewAssetLoader.PathHandler {
        override fun handle(path: String): WebResourceResponse? {
            if (!path.endsWith(".woff2") || '/' in path) return null
            val stream = runCatching { context.assets.open("reader/fonts/$path") }.getOrNull() ?: return null
            return WebResourceResponse("font/woff2", null, stream)
        }
    }

    private companion object {
        const val RESTORE_WINDOW = 3_000L
        const val NO_RANGE = Int.MIN_VALUE
    }
}
