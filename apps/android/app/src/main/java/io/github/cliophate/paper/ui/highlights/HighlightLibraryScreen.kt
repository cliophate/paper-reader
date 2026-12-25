package io.github.cliophate.paper.ui.highlights

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.HighlightGroup
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.library.ActionIcon
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.FormatStyle
import java.util.Locale

class HighlightLibraryActions(
    /** Null when the drawer is always visible. */
    val openDrawer: (() -> Unit)?,
    val search: (String) -> Unit,
    val refresh: () -> Unit,
    val loadMore: () -> Unit,
    /** Shares what the search shows. */
    val export: () -> Unit,
    val retryChange: () -> Unit,
    val discardChange: () -> Unit,
    /** What the rows of one article can do. */
    val passage: (HighlightGroup) -> PassageActions,
)

/** Every highlight and note, grouped by article. [failure] is a change the server keeps refusing. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HighlightLibraryScreen(
    state: HighlightLibraryState,
    failure: String?,
    actions: HighlightLibraryActions,
    snackbar: SnackbarHostState,
    modifier: Modifier = Modifier,
) {
    val palette = LocalPaperPalette.current
    Scaffold(
        modifier = modifier,
        containerColor = palette.panel,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Surface(color = palette.panel) {
                Column {
                    TopAppBar(
                        title = {
                            Text("Highlights", Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold)
                        },
                        navigationIcon = {
                            actions.openDrawer?.let { ActionIcon(PaperIcons.Menu, "Open menu", onClick = it) }
                        },
                        actions = {
                            ActionIcon(
                                PaperIcons.Share, if (state.query.isEmpty()) "Share highlights" else "Share search results",
                                enabled = state.groups.isNotEmpty(), onClick = actions.export,
                            )
                        },
                        colors = TopAppBarDefaults.topAppBarColors(
                            containerColor = palette.panel, scrolledContainerColor = palette.panel,
                        ),
                    )
                    HighlightSearch(state.query, actions.search)
                    HorizontalDivider()
                }
            }
        },
    ) { padding ->
        PullToRefreshBox(
            isRefreshing = state.loading && state.groups.isNotEmpty() && state.query.isEmpty(),
            onRefresh = actions.refresh,
            modifier = Modifier.padding(top = padding.calculateTopPadding()).fillMaxSize(),
        ) { Groups(state, failure, actions, padding) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HighlightSearch(query: String, onSearch: (String) -> Unit) {
    var draft by rememberSaveable { mutableStateOf(query) }
    fun change(value: String) {
        draft = value
        onSearch(value)
    }
    SearchBar(
        inputField = {
            SearchBarDefaults.InputField(
                query = draft, onQueryChange = ::change, onSearch = ::change, expanded = false, onExpandedChange = {},
                placeholder = { Text("Search highlights and notes", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                leadingIcon = { Icon(PaperIcons.Search, null, Modifier.size(20.dp)) },
                trailingIcon = {
                    if (draft.isNotEmpty()) ActionIcon(PaperIcons.Close, "Clear search") { change("") }
                },
                modifier = Modifier.testTag("highlight-search"),
            )
        },
        expanded = false, onExpandedChange = {},
        // The app bar above already leaves room for the status bar.
        windowInsets = WindowInsets(0),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 8.dp),
    ) {}
}

@Composable
private fun Groups(state: HighlightLibraryState, failure: String?, actions: HighlightLibraryActions, padding: PaddingValues) {
    val locale = LocalConfiguration.current.locales[0]
    LazyColumn(
        contentPadding = PaddingValues(bottom = padding.calculateBottomPadding() + 16.dp),
        modifier = Modifier.fillMaxSize().testTag("highlight-library"),
    ) {
        if (failure != null) {
            item(key = "failure") {
                Row(Modifier.padding(start = 24.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(failure, Modifier.weight(1f).padding(vertical = 12.dp), style = MaterialTheme.typography.bodyMedium)
                    TextButton(actions.retryChange) { Text("Retry") }
                    TextButton(actions.discardChange) { Text("Discard") }
                }
            }
        }
        state.issue?.takeIf { state.groups.isNotEmpty() }?.let { issue ->
            item(key = "issue") {
                Text(
                    issue, Modifier.padding(horizontal = 24.dp, vertical = 12.dp),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        for (group in state.groups) {
            stickyHeader(key = "article:${group.entryId}") { GroupHeader(group, state.feeds[group.entryId], locale) }
            items(group.highlights, key = { it.id }) { highlight ->
                HighlightItem(
                    highlight.shown, "Open ${group.title} at this passage",
                    remember(group, actions) { actions.passage(group) }, Modifier.padding(start = 24.dp, end = 12.dp),
                )
            }
        }
        // A separate key while empty keeps Compose from following the footer to the bottom once rows arrive.
        item(key = if (state.groups.isEmpty()) "empty" else "footer") { Footer(state, actions) }
    }
}

@Composable
private fun GroupHeader(group: HighlightGroup, feed: String?, locale: Locale) = Column(
    Modifier.fillMaxWidth().background(LocalPaperPalette.current.panel)
        .padding(start = 24.dp, end = 24.dp, top = 16.dp, bottom = 4.dp).semantics(mergeDescendants = true) { heading() },
    verticalArrangement = Arrangement.spacedBy(2.dp),
) {
    Text(group.title, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
    val details = listOfNotNull(feed, highlightDate(group.date, ZoneId.systemDefault(), locale)).joinToString(" · ")
    if (details.isNotEmpty()) {
        Text(details, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Null when the server's date isn't one. */
fun highlightDate(value: String, zone: ZoneId, locale: Locale): String? = try {
    val day = if (value.length == 10) LocalDate.parse(value) else Instant.parse(value).atZone(zone).toLocalDate()
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(day)
} catch (_: DateTimeParseException) {
    null
}

@Composable
private fun Footer(state: HighlightLibraryState, actions: HighlightLibraryActions) {
    val empty = state.groups.isEmpty()
    Box(
        Modifier.fillMaxWidth().heightIn(min = if (empty) 320.dp else 72.dp).padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        when {
            state.loading && (empty || state.hasMore) -> CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
            state.hasMore -> TextButton(actions.loadMore) { Text("Load more") }
            !empty -> Unit
            else -> Column(
                Modifier.widthIn(max = 360.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val color = MaterialTheme.colorScheme.onSurfaceVariant
                Icon(PaperIcons.Highlight, null, Modifier.size(28.dp), color)
                Text(
                    if (state.query.isEmpty()) "No highlights" else "No matches", style = MaterialTheme.typography.titleMedium,
                )
                val detail = state.issue
                    ?: "Select text in an article, then choose Highlight or Note.".takeIf { state.query.isEmpty() }
                detail?.let {
                    Text(it, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyMedium, color = color)
                }
                if (state.issue != null) TextButton(actions.refresh) { Text("Retry") }
            }
        }
    }
}
