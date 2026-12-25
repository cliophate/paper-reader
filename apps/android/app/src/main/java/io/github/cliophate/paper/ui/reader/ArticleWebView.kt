package io.github.cliophate.paper.ui.reader

import android.annotation.SuppressLint
import android.content.Context
import android.os.SystemClock
import android.view.MotionEvent
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewAssetLoader
import kotlin.math.roundToInt

/**
 * Shows one [ReaderPage]. JavaScript is off, so the article can't run code and Paper has no
 * bridge into it. Scroll tracking and position restore use the view itself.
 */
class ArticleWebView(context: Context) : WebView(context) {
    var onProgress: (Float) -> Unit = {}
    var onScrolled: (articleId: String, fraction: Double) -> Unit = { _, _ -> }
    var onLink: (String) -> Unit = {}
    var onCrash: () -> Unit = {}

    private val document = DocumentHandler()
    private var address = ""
    private var loads = 0
    private var lastRange = -1
    private var restoreUntil = 0L

    /** Where to hold the page while fonts and images change its height. Null once someone scrolls. */
    private var target: Double? = null
    private var fraction = 0.0

    private val assets = WebViewAssetLoader.Builder()
        .addPathHandler(ReaderTemplate.FONT_PATH, FontHandler(context.applicationContext))
        .addPathHandler(ReaderTemplate.DOCUMENT_PATH, document)
        .build()

    init {
        settings.apply {
            javaScriptEnabled = false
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

    fun show(next: ReaderPage, position: Double) {
        if (document.page == next) return
        val sameArticle = document.page?.articleId == next.articleId
        // A new font, theme or full-text body keeps the place the reader has reached.
        target = if (sameArticle && loads > 0) fraction else position
        fraction = target ?: 0.0
        document.page = next
        loads += 1
        lastRange = -1
        restoreUntil = 0
        address = "${ReaderTemplate.DOCUMENT}-$loads"
        loadUrl(address)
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
            if (range != lastRange && range > 0) {
                lastRange = range
                scrollTo(0, (range * wanted).roundToInt())
            }
            if (SystemClock.uptimeMillis() < restoreUntil) postDelayed(this, 100) else target = null
        }
    }

    private fun startRestoring() {
        restoreUntil = SystemClock.uptimeMillis() + RESTORE_WINDOW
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
        if (event.actionMasked == MotionEvent.ACTION_DOWN) release()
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
            if (request.isForMainFrame && request.hasGesture()) onLink(request.url.toString())
            return true
        }

        override fun onPageCommitVisible(view: WebView, url: String) = startRestoring()

        override fun onPageFinished(view: WebView, url: String) {
            if (url != address) return
            clearHistory()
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
    }
}
