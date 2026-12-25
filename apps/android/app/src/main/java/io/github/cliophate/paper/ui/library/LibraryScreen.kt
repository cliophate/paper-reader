package io.github.cliophate.paper.ui.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SearchBar
import androidx.compose.material3.SearchBarDefaults
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import java.text.NumberFormat
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged

class ListActions(
    /** Null when the drawer is always visible. */
    val openDrawer: (() -> Unit)?,
    val setFilter: (ReadFilter) -> Unit,
    val setOrder: (String) -> Unit,
    val search: (String) -> Unit,
    val refresh: () -> Unit,
    val loadMore: () -> Unit,
    val markAllRead: () -> Unit,
    val confirmMarkAllRead: () -> Unit,
    val cancelMarkAllRead: () -> Unit,
    val retryEdits: () -> Unit,
    val dismissNotice: () -> Unit,
)

fun listTitle(filter: StoryFilter, status: LibraryStatus): String = when {
    filter.recent -> "Recently read"
    filter.stream == Stream.All && filter.readFilter == ReadFilter.Starred -> "Starred"
    else -> status.navigation?.title(filter.stream) ?: "All"
}

private fun subtitle(state: StoryListState, status: LibraryStatus): String? {
    val number = NumberFormat.getIntegerInstance()
    val filter = state.filter
    val navigation = status.navigation
    if (!filter.recent && filter.query.isEmpty()) {
        val unread = navigation?.unreadCount(filter.stream)
        if (filter.readFilter == ReadFilter.Unread && unread != null) return "${number.format(unread)} unread"
        if (filter.readFilter == ReadFilter.Starred && filter.stream == Stream.All && navigation != null) {
            return "${number.format(navigation.starred)} starred"
        }
    }
    if (state.loading && state.entries.isEmpty()) return null
    val more = if (state.hasMore) "+" else ""
    return "${number.format(state.entries.size)}$more article${if (state.entries.size == 1 && !state.hasMore) "" else "s"}"
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(
    state: StoryListState,
    status: LibraryStatus,
    prompt: MarkReadPrompt?,
    openId: String?,
    iconUrl: (feedId: String) -> String?,
    actions: ListActions,
    stories: StoryActions,
    snackbar: SnackbarHostState,
    modifier: Modifier = Modifier,
) {
    var searching by rememberSaveable { mutableStateOf(state.filter.query.isNotEmpty()) }
    val scroll = TopAppBarDefaults.enterAlwaysScrollBehavior()
    val palette = LocalPaperPalette.current
    val title = listTitle(state.filter, status)
    val closeSearch = {
        searching = false
        actions.search("")
    }
    BackHandler(searching) { closeSearch() }

    Scaffold(
        modifier = modifier.nestedScroll(scroll.nestedScrollConnection),
        containerColor = palette.panel,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Surface(color = palette.panel) {
                Column {
                    if (searching) {
                        StorySearch(state.filter.query, title, actions.search, closeSearch)
                    } else {
                        TopAppBar(
                            title = {
                                Column {
                                    Text(
                                        title, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                        fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() },
                                    )
                                    subtitle(state, status)?.let {
                                        Text(
                                            it, style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            },
                            navigationIcon = {
                                actions.openDrawer?.let { ActionIcon(PaperIcons.Menu, "Open menu", onClick = it) }
                            },
                            actions = {
                                if (!state.filter.recent) {
                                    ActionIcon(PaperIcons.Search, "Search") { searching = true }
                                }
                                if (state.filter.canMarkRead) {
                                    ActionIcon(PaperIcons.CheckCircle, "Mark all read", onClick = actions.markAllRead)
                                }
                            },
                            colors = TopAppBarDefaults.topAppBarColors(
                                containerColor = palette.panel, scrolledContainerColor = palette.panel,
                            ),
                            scrollBehavior = scroll,
                        )
                    }
                    if (!state.filter.recent) FilterBar(state, status, actions)
                    HorizontalDivider()
                }
            }
        },
    ) { padding ->
        PullToRefreshBox(
            isRefreshing = state.refreshing,
            onRefresh = actions.refresh,
            modifier = Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize(),
        ) {
            StoryList(state, status, openId, iconUrl, actions, stories, padding.calculateBottomPadding())
        }
    }

    if (prompt != null) MarkReadDialog(prompt, actions)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun StorySearch(query: String, title: String, onSearch: (String) -> Unit, onClose: () -> Unit) {
    var draft by rememberSaveable { mutableStateOf(query) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (query.isEmpty()) focus.requestFocus() }
    LaunchedEffect(draft) {
        if (draft.isNotEmpty()) delay(250)
        onSearch(draft)
    }
    // Results replace the list below, so the bar never needs its own expanded view.
    SearchBar(
        inputField = {
            SearchBarDefaults.InputField(
                query = draft,
                onQueryChange = { draft = it },
                onSearch = { onSearch(it) },
                expanded = false,
                onExpandedChange = {},
                placeholder = { Text("Search $title", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                leadingIcon = { ActionIcon(PaperIcons.Back, "Close search", onClick = onClose) },
                trailingIcon = {
                    if (draft.isNotEmpty()) ActionIcon(PaperIcons.Close, "Clear search") { draft = "" }
                },
                modifier = Modifier.focusRequester(focus).testTag("search"),
            )
        },
        expanded = false,
        onExpandedChange = {},
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 4.dp),
    ) {}
}

@Composable
private fun FilterBar(state: StoryListState, status: LibraryStatus, actions: ListActions) = Row(
    Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
    horizontalArrangement = Arrangement.spacedBy(6.dp),
    verticalAlignment = Alignment.CenterVertically,
) {
    ReadFilter.entries.forEach { filter ->
        // Only the server can evaluate a saved view.
        if (filter == ReadFilter.Offline && (status.supported == false || state.filter.stream is Stream.View)) return@forEach
        FilterChip(
            selected = state.filter.readFilter == filter,
            onClick = { actions.setFilter(filter) },
            label = { Text(filter.title) },
        )
    }
    val order = state.order
    if (order != null && state.filter.query.isEmpty() && state.confirmed) {
        val oldest = order == OfflineStore.OLDEST
        AssistChip(
            onClick = { actions.setOrder(if (oldest) OfflineStore.NEWEST else OfflineStore.OLDEST) },
            enabled = status.online && !state.loading,
            label = {
                Text(
                    if (oldest) "Oldest" else "Newest",
                    Modifier.semantics { contentDescription = if (oldest) "Oldest first" else "Newest first" },
                )
            },
            leadingIcon = { Icon(if (oldest) PaperIcons.SortUp else PaperIcons.SortDown, null, Modifier.size(16.dp)) },
        )
    }
}

@Composable
private fun StoryList(
    state: StoryListState,
    status: LibraryStatus,
    openId: String?,
    iconUrl: (String) -> String?,
    actions: ListActions,
    stories: StoryActions,
    bottomPadding: Dp,
) {
    // Each list keeps its own scroll position, also across the reader and rotation.
    val scroll = rememberSaveable(state.filter.toString(), saver = LazyListState.Saver) { LazyListState() }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            now = System.currentTimeMillis()
            delay(60_000)
        }
    }
    LaunchedEffect(scroll, state.hasMore, state.loading, state.issue, state.entries.size) {
        if (!state.hasMore || state.loading || state.issue != null) return@LaunchedEffect
        snapshotFlow {
            val layout = scroll.layoutInfo
            (layout.visibleItemsInfo.lastOrNull()?.index ?: 0) >= layout.totalItemsCount - 10
        }.distinctUntilChanged().collect { nearEnd -> if (nearEnd) actions.loadMore() }
    }

    val zone = ZoneId.systemDefault()
    val locale = LocalConfiguration.current.locales[0]
    val today = StoryDates.day(now, zone)
    val chronological = !state.filter.recent && state.filter.query.isEmpty()
    // The server's order wins, so a day can appear twice when timestamps are out of order.
    val sections = remember(state.entries, chronological, today, zone) {
        val sections = mutableListOf<Pair<LocalDate?, MutableList<Entry>>>()
        for (entry in state.entries) {
            val day = if (chronological) StoryDates.day(entry.timestamp, zone) else null
            if (sections.lastOrNull()?.first != day || sections.isEmpty()) sections += day to mutableListOf()
            sections.last().second += entry
        }
        sections
    }

    LazyColumn(
        state = scroll,
        contentPadding = PaddingValues(bottom = bottomPadding + 16.dp),
        modifier = Modifier.fillMaxSize().testTag("stories"),
    ) {
        banners(status, actions)
        sections.forEachIndexed { index, (day, rows) ->
            if (day != null) {
                stickyHeader(key = "day:$index:$day") {
                    Text(
                        StoryDates.heading(day, today, locale),
                        style = MaterialTheme.typography.titleSmall,
                        modifier = Modifier.fillMaxWidth().background(LocalPaperPalette.current.panel)
                            .padding(start = 24.dp, top = 12.dp, bottom = 6.dp).semantics { heading() },
                    )
                }
            }
            items(rows, key = { it.id }) { entry ->
                Column(Modifier.animateItem()) {
                    StoryRow(
                        entry = entry,
                        age = StoryDates.age(entry.timestamp, now, zone, locale),
                        iconUrl = iconUrl(entry.feedId),
                        selected = entry.id == openId,
                        canMarkRelative = state.confirmed && state.filter.canMarkRead,
                        actions = stories,
                    )
                    HorizontalDivider(Modifier.padding(start = 24.dp))
                }
            }
        }
        item(key = "footer") { Footer(state, status, actions) }
    }
}

private fun LazyListScope.banners(status: LibraryStatus, actions: ListActions) {
    status.notice?.let { notice ->
        item(key = "notice") { Banner(notice, "Dismiss", actions.dismissNotice) }
    }
    status.queueIssue?.let { issue ->
        item(key = "queue") { Banner(issue, "Retry", actions.retryEdits) }
    }
}

@Composable
private fun LazyItemScope.Banner(text: String, action: String, onAction: () -> Unit) = Surface(
    color = MaterialTheme.colorScheme.surfaceContainer,
    shape = MaterialTheme.shapes.medium,
    modifier = Modifier.animateItem().padding(horizontal = 16.dp, vertical = 8.dp),
) {
    Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, Modifier.weight(1f).padding(vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
        TextButton(onAction) { Text(action) }
    }
}

/** Loading, errors, the end of the list and every empty state. */
@Composable
private fun Footer(state: StoryListState, status: LibraryStatus, actions: ListActions) {
    val empty = state.entries.isEmpty()
    Box(
        Modifier.fillMaxWidth().heightIn(min = if (empty) 320.dp else 72.dp).padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        when {
            state.issue != null -> Message(
                PaperIcons.Offline.takeIf { empty },
                if (empty) "Couldn't load articles" else null,
                state.issue, "Retry", if (empty) actions.refresh else actions.loadMore,
            )
            state.loading && !state.refreshing -> CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
            state.loading -> Unit
            state.caughtUp -> Message(
                PaperIcons.CheckCircle, "All caught up", "Revisit articles you've read.", "Show all",
            ) { actions.setFilter(ReadFilter.All) }
            empty && state.filter.query.isNotEmpty() ->
                Message(PaperIcons.Search, "No results", "Nothing matches \"${state.filter.query}\".")
            empty && state.filter.readFilter == ReadFilter.Offline ->
                Message(PaperIcons.Download, "No offline articles", "Paper downloads stars and the newest unread articles.")
            empty -> Message(PaperIcons.Inbox, "No articles", null)
            !status.online && !state.confirmed && !state.hasMore ->
                Message(null, null, "Older articles are available when online.")
        }
    }
}

@Composable
private fun Message(
    icon: ImageVector?, title: String?, detail: String?, action: String? = null, onAction: () -> Unit = {},
) = Column(
    Modifier.widthIn(max = 360.dp),
    horizontalAlignment = Alignment.CenterHorizontally,
    verticalArrangement = Arrangement.spacedBy(8.dp),
) {
    icon?.let { Icon(it, null, Modifier.size(28.dp), MaterialTheme.colorScheme.onSurfaceVariant) }
    title?.let { Text(it, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center) }
    detail?.let {
        Text(
            it, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    action?.let { TextButton(onAction) { Text(it) } }
}

@Composable
private fun MarkReadDialog(prompt: MarkReadPrompt, actions: ListActions) = AlertDialog(
    onDismissRequest = actions.cancelMarkAllRead,
    title = { Text("Mark all read?") },
    text = {
        val count = prompt.count
        val articles = when (count) {
            null -> "every article"
            1 -> "1 article"
            else -> "${NumberFormat.getIntegerInstance().format(count)} articles"
        }
        Text("This marks $articles in ${prompt.title} as read.")
    },
    confirmButton = { Button(actions.confirmMarkAllRead) { Text("Mark read") } },
    dismissButton = { TextButton(actions.cancelMarkAllRead) { Text("Cancel") } },
)

@Composable
fun ActionIcon(
    icon: ImageVector, description: String, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit,
) = IconButton(onClick, modifier, enabled) { Icon(icon, description, Modifier.size(22.dp)) }
