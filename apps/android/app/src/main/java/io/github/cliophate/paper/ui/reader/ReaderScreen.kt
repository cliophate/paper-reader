package io.github.cliophate.paper.ui.reader

import android.content.Context
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import io.github.cliophate.paper.data.api.FullTextMode
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.PassageMark
import io.github.cliophate.paper.data.api.SaveDestination
import io.github.cliophate.paper.data.sync.ReadingSettingsState
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.library.ActionIcon
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

class ReaderActions(
    /** Null when the list stays visible beside the reader. */
    val back: (() -> Unit)?,
    val move: (Int) -> Unit,
    val toggleRead: () -> Unit,
    val toggleStar: () -> Unit,
    val showFullText: (refresh: Boolean) -> Unit,
    val showFeedVersion: () -> Unit,
    val dismissFullTextIssue: () -> Unit,
    val setFullTextMode: (FullTextMode) -> Unit,
    val openAppearance: () -> Unit,
    val openLabels: () -> Unit,
    val openHighlights: (passage: String?) -> Unit,
    val passageAction: (PassageAction, PassageAnchor?) -> Unit,
    val revealed: (Reveal, Boolean) -> Unit,
    val createKirbyNote: () -> Unit,
    val discuss: () -> Unit,
    val retryHighlight: () -> Unit,
    val discardHighlight: () -> Unit,
    val dismissFolderNotice: () -> Unit,
    val copyLink: () -> Unit,
    val share: () -> Unit,
    val openInBrowser: () -> Unit,
    val save: (SaveDestination) -> Unit,
    val sendToWebhook: () -> Unit,
    val report: () -> Unit,
    val openLink: (String) -> Unit,
    val scrolled: (String, Double) -> Unit,
    val retry: () -> Unit,
)

/** What the owner has configured on the server. Everything else stays hidden. */
data class ReaderServices(
    val destinations: List<SaveDestination> = emptyList(),
    val webhook: Boolean = false,
    val report: Boolean = false,
    val kirby: Boolean = false,
    val discussion: Boolean = false,
)

/** The open article's highlights, and what went wrong with them. */
data class ReaderHighlights(
    val marks: List<PassageMark> = emptyList(),
    val issue: String? = null,
    /** A change keeps failing, so the owner can also give up on it. */
    val failed: Boolean = false,
)

@Composable
fun ReaderScreen(
    state: ReaderState,
    online: Boolean,
    hasPrevious: Boolean,
    hasNext: Boolean,
    settings: ReadingSettingsState,
    textSize: Int,
    services: ReaderServices,
    actions: ReaderActions,
    snackbar: SnackbarHostState,
    modifier: Modifier = Modifier,
    highlights: ReaderHighlights = ReaderHighlights(),
    upNext: UpNext? = null,
) {
    val palette = LocalPaperPalette.current
    val progress = remember(state.entry?.id) { mutableFloatStateOf(0f) }
    Scaffold(
        modifier = modifier,
        containerColor = palette.readerBackground,
        contentWindowInsets = WindowInsets.safeDrawing,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            Surface(color = palette.panel) {
                Column {
                    state.fullTextIssue?.let { FullTextIssue(it, online, actions) }
                    highlights.issue?.let { HighlightIssue(it, highlights.failed, actions) }
                    HorizontalDivider()
                    ReaderBar(state, online, hasPrevious, hasNext, settings, services, highlights.marks.size, actions)
                }
            }
        },
    ) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            ProgressLine { progress.floatValue }
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                when {
                    state.issue != null -> Column(
                        Modifier.padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text("Couldn't open this article", style = MaterialTheme.typography.titleMedium)
                        Text(state.issue, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (state.entry != null) TextButton(actions.retry) { Text("Retry") }
                    }
                    state.displayed != null -> ArticleBody(
                        state, online, settings, textSize, services, highlights.marks, upNext, actions,
                    ) { progress.floatValue = it }
                    state.loading -> CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
                    else -> Text("Choose an article", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                FolderNotice(state.folderNotice, actions.dismissFolderNotice, Modifier.align(Alignment.TopCenter))
            }
        }
    }
}

/** Says which folder reading moved into. It goes away by itself and lets touches through. */
@Composable
private fun FolderNotice(title: String?, onDismiss: () -> Unit, modifier: Modifier) {
    // Keeps the name on screen while the pill fades out.
    var shown by remember { mutableStateOf("") }
    LaunchedEffect(title) {
        if (title == null) return@LaunchedEffect
        shown = title
        delay(NOTICE_TIME)
        onDismiss()
    }
    AnimatedVisibility(title != null, modifier.padding(top = 12.dp), enter = fadeIn(), exit = fadeOut()) {
        Surface(
            shape = CircleShape, color = MaterialTheme.colorScheme.surfaceContainerHighest,
            modifier = Modifier.testTag("folder-notice").semantics { liveRegion = LiveRegionMode.Polite },
        ) {
            Row(
                Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(PaperIcons.Folder, null, Modifier.size(16.dp))
                Text(title ?: shown, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** Reads the scroll in the draw phase, so scrolling never recomposes the reader. */
@Composable
private fun ProgressLine(progress: () -> Float) = LinearProgressIndicator(
    progress = progress,
    color = LocalPaperPalette.current.accent,
    trackColor = LocalPaperPalette.current.readerBackground,
    strokeCap = StrokeCap.Butt,
    gapSize = 0.dp,
    drawStopIndicator = {},
    modifier = Modifier.fillMaxWidth().height(2.dp).semantics { contentDescription = "Reading progress" },
)

private object FontFaces {
    @Volatile private var css: String? = null

    suspend fun load(context: Context): String = css ?: withContext(Dispatchers.IO) {
        context.assets.open("reader/ReaderFonts.css").bufferedReader().use { it.readText() }.also { css = it }
    }
}

@Composable
private fun ArticleBody(
    state: ReaderState,
    online: Boolean,
    settings: ReadingSettingsState,
    textSize: Int,
    services: ReaderServices,
    marks: List<PassageMark>,
    upNext: UpNext?,
    actions: ReaderActions,
    onProgress: (Float) -> Unit,
) {
    val article = state.displayed ?: return
    val palette = LocalPaperPalette.current
    val context = LocalContext.current
    val style = ReaderStyle(
        palette, textSize * LocalDensity.current.fontScale, settings.font, settings.lineHeight, settings.column,
    )
    // Losing the connection mid-article must not reload the page.
    val offline = remember(article) { !online }
    val page by produceState<ReaderPage?>(null, article, style, offline, marks) {
        val fonts = FontFaces.load(context)
        value = withContext(Dispatchers.Default) { ReaderTemplate.render(article, style, fonts, offline, marks) }
    }
    // Android can stop the page renderer to free memory. A new view starts a new one.
    var crashes by remember(article.id) { mutableIntStateOf(0) }
    val ready = page?.takeIf { it.articleId == article.id } ?: return
    if (crashes > MAX_CRASHES) {
        Text("Paper couldn't display this article.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    val passageActions = remember(article, services, online) {
        if (ReaderTemplate.passageSource(article) == null) emptyList()
        else listOfNotNull(
            PassageAction.Highlight, PassageAction.Note, PassageAction.Kirby.takeIf { online && services.kirby },
            PassageAction.Discuss.takeIf { online && services.discussion },
        )
    }
    key(crashes) {
        AndroidView(
            factory = { ArticleWebView(it) },
            onRelease = { it.destroy() },
            update = { view ->
                view.setBackgroundColor(palette.readerBackground.toArgb())
                view.onProgress = onProgress
                view.onScrolled = actions.scrolled
                view.onLink = actions.openLink
                view.onCrash = { crashes += 1 }
                view.onNext = { actions.move(1) }
                view.passageActions = passageActions
                view.onPassageAction = actions.passageAction
                view.onPassageTap = actions.openHighlights
                view.onRevealed = actions.revealed
                view.show(ready.copy(next = upNext), state.position, state.reveal)
            },
            modifier = Modifier.fillMaxSize().testTag("article"),
        )
    }
}

private const val MAX_CRASHES = 2
private const val NOTICE_TIME = 2_000L

@Composable
private fun FullTextIssue(issue: String, online: Boolean, actions: ReaderActions) = Row(
    Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically,
) {
    Text(issue, Modifier.weight(1f).padding(vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
    TextButton({ actions.showFullText(true) }, enabled = online) { Text("Retry") }
    ActionIcon(PaperIcons.Close, "Dismiss", onClick = actions.dismissFullTextIssue)
}

@Composable
private fun HighlightIssue(issue: String, failed: Boolean, actions: ReaderActions) = Row(
    Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically,
) {
    Text(issue, Modifier.weight(1f).padding(vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
    TextButton(actions.retryHighlight) { Text("Retry") }
    if (failed) TextButton(actions.discardHighlight) { Text("Discard") }
}

@Composable
private fun ReaderBar(
    state: ReaderState,
    online: Boolean,
    hasPrevious: Boolean,
    hasNext: Boolean,
    settings: ReadingSettingsState,
    services: ReaderServices,
    highlights: Int,
    actions: ReaderActions,
) = BoxWithConstraints(Modifier.windowInsetsPadding(WindowInsets.navigationBars).fillMaxWidth()) {
    val entry = state.entry
    val ready = state.article != null
    val accent = LocalPaperPalette.current.accent
    val canFetch = state.article?.supportsFullText == true
    // Every button keeps a 48 dp target. What doesn't fit moves into the menu, Discuss first and Read last.
    val slots = listOf(actions.back != null, true, true, true, canFetch, true, true).count { it }
    val spare = (maxWidth / 48.dp).toInt() - slots
    val showRead = spare >= 1
    val showHighlights = spare >= 2
    val showDiscuss = services.discussion && spare >= 3
    var menu by remember { mutableStateOf(false) }
    val readTitle = if (entry?.read == true) "Mark unread" else "Mark read"

    Row(
        Modifier.fillMaxWidth().height(64.dp).padding(horizontal = 4.dp),
        horizontalArrangement = Arrangement.SpaceEvenly,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        actions.back?.let { ActionIcon(PaperIcons.Back, "Back", onClick = it) }
        ActionIcon(PaperIcons.ChevronUp, "Previous article", enabled = hasPrevious) { actions.move(-1) }
        ActionIcon(PaperIcons.ChevronDown, "Next article", enabled = hasNext) { actions.move(1) }
        IconButton(actions.toggleStar, enabled = entry != null) {
            if (entry?.starred == true) Icon(PaperIcons.StarFilled, "Unstar", Modifier.size(22.dp), accent)
            else Icon(PaperIcons.Star, "Star", Modifier.size(22.dp))
        }
        if (showRead) {
            ActionIcon(
                if (entry?.read == true) PaperIcons.CheckCircle else PaperIcons.Unread, readTitle,
                enabled = entry != null, onClick = actions.toggleRead,
            )
        }
        if (canFetch) FullTextButton(state, online, actions)
        ActionIcon(PaperIcons.Text, "Appearance", onClick = actions.openAppearance)
        if (showHighlights) {
            IconButton({ actions.openHighlights(null) }, enabled = ready) {
                BadgedBox({ if (highlights > 0) Badge { Text("$highlights") } }) {
                    Icon(PaperIcons.Highlight, highlightsTitle(highlights), Modifier.size(22.dp))
                }
            }
        }
        if (showDiscuss) ActionIcon(PaperIcons.Discussion, "Discuss", enabled = ready && online, onClick = actions.discuss)
        Box {
            ActionIcon(PaperIcons.More, "More", enabled = ready) { menu = true }
            ReaderMenu(menu, { menu = false }, state, online, settings, services, actions) {
                if (!showRead) MenuItem(readTitle, PaperIcons.Check) { menu = false; actions.toggleRead() }
                if (!showHighlights) {
                    MenuItem(highlightsTitle(highlights), PaperIcons.Highlight) { menu = false; actions.openHighlights(null) }
                }
                if (services.discussion && !showDiscuss) {
                    MenuItem("Discuss", PaperIcons.Discussion, online) { menu = false; actions.discuss() }
                }
            }
        }
    }
}

private fun highlightsTitle(count: Int) = if (count == 0) "Highlights" else "Highlights ($count)"

@Composable
private fun FullTextButton(state: ReaderState, online: Boolean, actions: ReaderActions) {
    if (state.fetchingFullText) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(
                Modifier.size(20.dp).semantics { contentDescription = "Loading full article" }, strokeWidth = 2.dp,
            )
        }
        return
    }
    val active = state.displayed?.fullText == true
    val fetched = state.article?.fullText == true
    IconButton(
        onClick = { if (active) actions.showFeedVersion() else actions.showFullText(false) },
        enabled = active && state.article?.feedBody != null || !active && (fetched || online),
    ) {
        Icon(
            PaperIcons.Reader, if (active) "Show feed version" else "Show full article", Modifier.size(22.dp),
            if (active) MaterialTheme.colorScheme.primary else LocalContentColor.current,
        )
    }
}

@Composable
private fun ReaderMenu(
    open: Boolean,
    onClose: () -> Unit,
    state: ReaderState,
    online: Boolean,
    settings: ReadingSettingsState,
    services: ReaderServices,
    actions: ReaderActions,
    leading: @Composable () -> Unit,
) = DropdownMenu(open, onClose) {
    fun closing(action: () -> Unit): () -> Unit = {
        onClose()
        action()
    }
    val article = state.article
    val linked = article?.originalUrl != null
    leading()
    MenuItem("Labels", PaperIcons.Tag, online, closing(actions.openLabels))
    if (linked) {
        MenuItem("Copy link", PaperIcons.Link, onClick = closing(actions.copyLink))
        MenuItem("Share", PaperIcons.Share, onClick = closing(actions.share))
        MenuItem("Open in browser", PaperIcons.External, onClick = closing(actions.openInBrowser))
        services.destinations.forEach { destination ->
            MenuItem("Save to ${destination.name}", PaperIcons.Bookmark, online && !state.busy, closing { actions.save(destination) })
        }
    }
    if (services.kirby && linked) {
        MenuItem("Send to Kirby", PaperIcons.Edit, online && !state.busy, closing(actions.createKirbyNote))
    }
    if (services.webhook) {
        MenuItem("Send to webhook", PaperIcons.Send, online && !state.busy, closing(actions.sendToWebhook))
    }
    if (services.report) MenuItem("Report a problem", PaperIcons.Flag, online, closing(actions.report))
    if (article?.supportsFullText == true) {
        HorizontalDivider()
        if (article.fullText) {
            MenuItem(
                "Refresh full article", PaperIcons.Refresh, online && !state.fetchingFullText,
                closing { actions.showFullText(true) },
            )
        }
        Text(
            "Full text for this feed", Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        val current = settings.fullTextMode(article.summary.feedId)
        FullTextMode.entries.forEach { mode ->
            DropdownMenuItem(
                text = { Text(mode.title) },
                onClick = closing { actions.setFullTextMode(mode) },
                enabled = online,
                leadingIcon = { RadioButton(mode == current, null, enabled = online) },
            )
        }
    }
}

@Composable
private fun MenuItem(text: String, icon: ImageVector, enabled: Boolean = true, onClick: () -> Unit) = DropdownMenuItem(
    text = { Text(text) }, onClick = onClick, enabled = enabled,
    leadingIcon = { Icon(icon, null, Modifier.size(20.dp)) },
)
