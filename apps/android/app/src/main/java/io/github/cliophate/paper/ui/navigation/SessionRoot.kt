package io.github.cliophate.paper.ui.navigation

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperArticleLink
import io.github.cliophate.paper.data.api.ReportClient
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.ui.SharedLink
import io.github.cliophate.paper.ui.common.ArticleLabelsSheet
import io.github.cliophate.paper.ui.common.composeEmail
import io.github.cliophate.paper.ui.common.openInBrowser
import io.github.cliophate.paper.ui.common.shareLink
import io.github.cliophate.paper.ui.library.DrawerActions
import io.github.cliophate.paper.ui.library.LibraryDrawer
import io.github.cliophate.paper.ui.library.LibraryEvent
import io.github.cliophate.paper.ui.library.LibraryScreen
import io.github.cliophate.paper.ui.library.ListActions
import io.github.cliophate.paper.ui.library.StoryActions
import io.github.cliophate.paper.ui.reader.AppearanceSheet
import io.github.cliophate.paper.ui.reader.ReaderActions
import io.github.cliophate.paper.ui.reader.ReaderScreen
import io.github.cliophate.paper.ui.reader.ReaderServices
import io.github.cliophate.paper.ui.reader.ReportSheet
import io.github.cliophate.paper.ui.settings.SettingsActions
import io.github.cliophate.paper.ui.settings.SettingsScreen
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import io.github.cliophate.paper.ui.theme.PaperPalette
import kotlinx.coroutines.launch

private const val LIBRARY = "library"
private const val READER = "reader"
private const val SETTINGS = "settings"

/** At this width the sidebar stays open. */
private val EXPANDED = 840.dp

/** At this width the reader also fits beside the list. */
private val TWO_PANE = 1200.dp

/** The library, reader and settings for one signed-in server. */
@Composable
fun SessionRoot(
    session: PaperSession,
    device: DeviceSettings,
    shared: SharedLink?,
    onSharedHandled: () -> Unit,
    onSignOut: () -> Unit,
) {
    val model = viewModel(key = "session:${System.identityHashCode(session)}") { SessionModel(session) }
    val navigation = rememberNavController()
    val route = navigation.currentBackStackEntryAsState().value?.destination?.route
    val snackbar = remember { SnackbarHostState() }
    val status by session.library.status.collectAsStateWithLifecycle()
    val reading by session.readingSettings.current.collectAsStateWithLifecycle()

    LaunchedEffect(model) {
        model.list.events.collect { event ->
            snackbar.currentSnackbarData?.dismiss()
            launch { snackbar.show(event, model) }
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { model.reader.pause() }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val expanded = maxWidth >= EXPANDED
        val twoPane = maxWidth >= TWO_PANE
        fun showReader() {
            if (!twoPane) navigation.navigate(READER) { launchSingleTop = true }
        }

        LaunchedEffect(route, twoPane) {
            if (route == READER && twoPane) navigation.popBackStack(LIBRARY, inclusive = false)
            if (route == LIBRARY && !twoPane) model.reader.leave()
        }
        SharedLinkHandler(shared, session, model, ::showReader, onSharedHandled)

        NavHost(navigation, startDestination = LIBRARY) {
            composable(LIBRARY) {
                LibraryRoute(
                    model, device, expanded, twoPane, snackbar, ::showReader,
                    openSettings = { navigation.navigate(SETTINGS) { launchSingleTop = true } },
                )
            }
            composable(READER) {
                val state by model.reader.state.collectAsStateWithLifecycle()
                var openId by rememberSaveable { mutableStateOf<String?>(null) }
                LaunchedEffect(state.entry?.id) { state.entry?.let { openId = it.id } }
                LaunchedEffect(Unit) {
                    // Android restored this screen after stopping the app. Open the same article again.
                    val current = model.reader.state.value
                    if (current.entry == null && !current.loading && current.issue == null) {
                        openId?.let { model.reader.open(PaperArticleLink.ById(it)) } ?: navigation.popBackStack()
                    }
                }
                ReaderPane(model, device, snackbar, back = { navigation.popBackStack() })
            }
            composable(SETTINGS) {
                val server by session.serverStatus.collectAsStateWithLifecycle()
                SettingsScreen(
                    host = session.api.server.host,
                    tokenless = session.tokenless,
                    serverVersion = server?.serverVersion,
                    device = device,
                    reading = reading,
                    status = status,
                    actions = SettingsActions(
                        back = { navigation.popBackStack() },
                        setAppearance = model::setAppearance,
                        setDynamicColor = model::setDynamicColor,
                        setAutoMarkRead = model::setAutoMarkRead,
                        setCap = model::setCap,
                        syncNow = model::syncNow,
                        retryEdits = session.library::retryEdits,
                        clearOffline = model::clearOffline,
                        signOut = onSignOut,
                    ),
                )
            }
        }
    }
}

private suspend fun SnackbarHostState.show(event: LibraryEvent, model: SessionModel) = when (event) {
    is LibraryEvent.Message -> {
        showSnackbar(event.text)
        Unit
    }
    is LibraryEvent.MarkedRead -> {
        val text = if (event.count == 0) "Nothing to mark read" else "Marked ${event.count} read"
        val result = showSnackbar(
            text, if (event.undoToken == null) null else "Undo", duration = SnackbarDuration.Long,
        )
        if (result == SnackbarResult.ActionPerformed) model.list.undoMarkRead(event)
        Unit
    }
}

@Composable
private fun LibraryRoute(
    model: SessionModel,
    device: DeviceSettings,
    expanded: Boolean,
    twoPane: Boolean,
    snackbar: SnackbarHostState,
    showReader: () -> Unit,
    openSettings: () -> Unit,
) {
    val session = model.session
    val state by model.list.state.collectAsStateWithLifecycle()
    val prompt by model.list.prompt.collectAsStateWithLifecycle()
    val status by session.library.status.collectAsStateWithLifecycle()
    val reader by model.reader.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val palette = LocalPaperPalette.current
    val scope = rememberCoroutineScope()
    val drawer = rememberDrawerState(DrawerValue.Closed)
    var labelling by remember { mutableStateOf<Entry?>(null) }
    val icons = remember(status.navigation) {
        status.navigation?.feeds.orEmpty().associate { it.id to session.api.server.iconUrl(it.iconUrl)?.toString() }
    }
    fun closing(action: () -> Unit) {
        action()
        scope.launch { drawer.close() }
    }

    val drawerContent = @Composable {
        LibraryDrawer(
            status, state.filter, device.openFolders, { icons[it.id] },
            DrawerActions(
                open = { closing { model.list.open(it) } },
                openRecent = { closing(model.list::openRecent) },
                openOffline = { closing(model.list::openOffline) },
                openSettings = { closing(openSettings) },
                toggleFolder = model::toggleFolder,
                createLabel = { model.list.createLabel(it) },
                renameLabel = { id, title -> model.list.renameLabel(id, title) },
                deleteLabel = { model.list.deleteLabel(it) },
            ),
        )
    }
    val list = @Composable { modifier: Modifier ->
        LibraryScreen(
            state = state,
            status = status,
            prompt = prompt,
            openId = reader.entry?.id.takeIf { twoPane },
            iconUrl = icons::get,
            actions = ListActions(
                openDrawer = if (expanded) null else ({ scope.launch { drawer.open() } }),
                setFilter = model.list::setReadFilter,
                setOrder = model.list::setOrder,
                search = model.list::search,
                refresh = model.list::refresh,
                loadMore = model.list::loadMore,
                markAllRead = model.list::askToMarkAllRead,
                confirmMarkAllRead = model.list::confirmMarkAllRead,
                cancelMarkAllRead = model.list::cancelMarkAllRead,
                retryEdits = session.library::retryEdits,
                dismissNotice = model::dismissNotice,
            ),
            stories = StoryActions(
                open = {
                    model.reader.open(it)
                    showReader()
                },
                toggleRead = model.list::toggleRead,
                toggleStar = model.list::toggleStar,
                markRelative = model.list::markRelative,
                editLabels = { labelling = it },
                share = { entry -> entry.originalUrl?.let { context.shareLink(it, entry.headline) } },
                openInBrowser = { entry ->
                    entry.originalUrl?.let { if (!context.openInBrowser(it, palette)) model.list.message(NO_BROWSER) }
                },
            ),
            snackbar = snackbar,
            modifier = modifier,
        )
    }
    val content = @Composable {
        if (twoPane) {
            Row(Modifier.fillMaxSize()) {
                list(Modifier.width(400.dp).fillMaxHeight())
                VerticalDivider()
                // The list beside it already shows the messages.
                ReaderPane(model, device, remember { SnackbarHostState() }, back = null)
            }
        } else {
            list(Modifier)
        }
    }

    if (expanded) {
        PermanentNavigationDrawer({
            PermanentDrawerSheet(Modifier.width(300.dp), drawerContainerColor = palette.background) { drawerContent() }
        }) { content() }
    } else {
        ModalNavigationDrawer(
            drawerContent = {
                ModalDrawerSheet(drawer, drawerContainerColor = palette.background) { drawerContent() }
            },
            drawerState = drawer,
            // Swiping a row to the right marks it read, so only the button opens the drawer.
            gesturesEnabled = drawer.isOpen,
        ) { content() }
    }

    labelling?.let { target ->
        val entry = state.entries.firstOrNull { it.id == target.id } ?: target
        LabelsSheet(model, entry.id, entry.labels.orEmpty()) { labelling = null }
    }
}

private const val NO_BROWSER = "No browser can open this link."

@Composable
private fun LabelsSheet(
    model: SessionModel, entryId: String, assigned: List<ArticleLabel>, onDismiss: () -> Unit,
) {
    val status by model.session.library.status.collectAsStateWithLifecycle()
    ArticleLabelsSheet(
        assigned = assigned,
        labels = status.navigation?.labels.orEmpty(),
        onEdit = { change -> model.list.editLabels(entryId, change)?.let { model.reader.labelsChanged(entryId, it) } },
        entryId = entryId,
        onDismiss = onDismiss,
    )
}

private enum class ReaderSheet { Appearance, Labels, Report }

@Composable
private fun ReaderPane(
    model: SessionModel,
    device: DeviceSettings,
    snackbar: SnackbarHostState,
    back: (() -> Unit)?,
) {
    val session = model.session
    val state by model.reader.state.collectAsStateWithLifecycle()
    val rows by model.list.state.collectAsStateWithLifecycle()
    val status by session.library.status.collectAsStateWithLifecycle()
    val reading by session.readingSettings.current.collectAsStateWithLifecycle()
    val server by session.serverStatus.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val palette = LocalPaperPalette.current
    var sheet by rememberSaveable { mutableStateOf<ReaderSheet?>(null) }

    val article = state.article
    val index = rows.entries.indexOfFirst { it.id == state.entry?.id }
    val services = remember(server, status.navigation, article?.id) {
        val folders = article?.let { status.navigation?.foldersOf(it.summary.feedId) }.orEmpty().map { it.id }.toSet()
        ReaderServices(
            destinations = server?.destinations.orEmpty(),
            webhook = article != null && server?.hasManualWebhook(article.summary.feedId, folders) == true,
            report = server != null,
        )
    }
    fun browse(url: String?) {
        if (url != null && !context.openInBrowser(url, palette)) model.list.message(NO_BROWSER)
    }

    ReaderScreen(
        state = state,
        online = status.online,
        hasPrevious = index > 0,
        hasNext = index >= 0 && index < rows.entries.lastIndex,
        settings = reading,
        textSize = device.textSize,
        services = services,
        actions = ReaderActions(
            back = back,
            move = model.reader::move,
            toggleRead = model.reader::toggleRead,
            toggleStar = model.reader::toggleStar,
            showFullText = model.reader::showFullText,
            showFeedVersion = model.reader::showFeedVersion,
            dismissFullTextIssue = model.reader::dismissFullTextIssue,
            setFullTextMode = model.reader::setFullTextMode,
            openAppearance = { sheet = ReaderSheet.Appearance },
            openLabels = { sheet = ReaderSheet.Labels },
            share = { article?.originalUrl?.let { context.shareLink(it, article.summary.headline) } },
            openInBrowser = { browse(article?.originalUrl) },
            save = model.reader::save,
            sendToWebhook = model.reader::sendToWebhook,
            report = { sheet = ReaderSheet.Report },
            openLink = { url ->
                val internal = PaperArticleLink.parse(url, session.api.server)
                when {
                    internal != null -> model.reader.open(internal)
                    url.startsWith("mailto:", ignoreCase = true) -> context.composeEmail(url)
                    url.startsWith("https:", ignoreCase = true) || url.startsWith("http:", ignoreCase = true) -> browse(url)
                }
            },
            scrolled = model.reader::scrolled,
            retry = model.reader::retry,
        ),
        snackbar = snackbar,
    )

    when (sheet) {
        ReaderSheet.Appearance -> AppearanceSheet(device, reading, model.appearance) { sheet = null }
        ReaderSheet.Labels -> article?.let { LabelsSheet(model, it.id, it.labels) { sheet = null } }
        ReaderSheet.Report -> article?.let {
            val window = LocalWindowInfo.current.containerDpSize
            ReportSheet(it, { issue, note ->
                model.reader.report(
                    issue, note,
                    ReportClient(
                        location = "android",
                        viewport = "${window.width.value.toInt()}x${window.height.value.toInt()}",
                        userAgent = PaperApi.USER_AGENT,
                        theme = themeName(palette),
                        fullText = state.displayed?.fullText == true,
                    ),
                )
            }) { sheet = null }
        }
        null -> Unit
    }
}

private fun themeName(palette: PaperPalette) = when {
    palette.dark && palette.readerBackground == PaperPalette.Black.readerBackground -> "black"
    palette.dark -> "dark"
    else -> "light"
}

/** A shared Paper link opens the article. Any other link can be saved, if the server supports that. */
@Composable
private fun SharedLinkHandler(
    shared: SharedLink?, session: PaperSession, model: SessionModel, showReader: () -> Unit, onHandled: () -> Unit,
) {
    val server by session.serverStatus.collectAsStateWithLifecycle()
    val internal = remember(shared) { shared?.let { PaperArticleLink.parse(it.url, session.api.server) } }
    LaunchedEffect(internal) {
        if (internal != null) {
            model.reader.open(internal)
            showReader()
            onHandled()
        }
    }
    if (shared == null || internal != null) return
    val canSave = server?.features?.saveLibraryUrl
    AlertDialog(
        onDismissRequest = onHandled,
        title = { Text("Save to Paper?") },
        text = {
            Text(
                when (canSave) {
                    true -> shared.title?.let { "$it\n${shared.url}" } ?: shared.url
                    false -> "Saving links needs a standalone Paper library."
                    null -> "Connect to your server to save this link."
                },
            )
        },
        confirmButton = {
            TextButton({
                model.list.saveLink(shared.url, shared.title)
                onHandled()
            }, enabled = canSave == true) { Text("Save") }
        },
        dismissButton = { TextButton(onHandled) { Text("Cancel") } },
    )
}
