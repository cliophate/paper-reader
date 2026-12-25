package io.github.cliophate.paper.ui.library

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.Feed
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SidebarCounts
import io.github.cliophate.paper.data.api.SidebarSources
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.ui.common.FeedMark
import io.github.cliophate.paper.ui.common.LabelNameDialog
import io.github.cliophate.paper.ui.common.PaperIcons
import java.text.NumberFormat
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** What the sidebar can do. The screen closes a modal drawer after each navigation. */
class DrawerActions(
    val open: (Stream) -> Unit,
    val openHighlights: () -> Unit,
    val openRecent: () -> Unit,
    val openOffline: () -> Unit,
    val openSettings: () -> Unit,
    val refresh: () -> Unit,
    val toggleFolder: (String) -> Unit,
    val toggleViews: () -> Unit,
    val toggleLabels: () -> Unit,
    val createLabel: suspend (String) -> Unit,
    val renameLabel: suspend (Int, String) -> Unit,
    val deleteLabel: suspend (Int) -> Unit,
)

/** What the drawer marks as open. */
data class DrawerSelection(val filter: StoryFilter, val highlights: Boolean = false) {
    val offline: Boolean
        get() = !highlights && filter.stream == Stream.All && filter.readFilter == ReadFilter.Offline
    val recent: Boolean get() = !highlights && filter.recent

    fun shows(stream: Stream) = !highlights && !recent && !offline && filter.stream == stream
}

private sealed interface LabelDialog {
    data object Create : LabelDialog
    data class Rename(val label: PaperLabel) : LabelDialog
    data class Delete(val label: PaperLabel) : LabelDialog
}

/** [mode] is Unread, Starred, All or Read. It decides which sources show and what they count. */
@Composable
fun LibraryDrawer(
    status: LibraryStatus,
    selection: DrawerSelection,
    mode: ReadFilter,
    sidebar: SidebarState,
    collapsedFolders: Set<String>,
    iconUrl: (Feed) -> String?,
    actions: DrawerActions,
    modifier: Modifier = Modifier,
) {
    var dialog by remember { mutableStateOf<LabelDialog?>(null) }
    val navigation = status.navigation
    val sources = remember(navigation, mode, sidebar.counts.stars) {
        navigation?.let { SidebarSources(it, mode, sidebar.counts.stars) }
    }

    Column(modifier.fillMaxHeight()) {
        LazyColumn(
            Modifier.weight(1f).testTag("drawer"), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 12.dp),
        ) {
            item(key = "title") {
                Text(
                    "Paper",
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 16.dp).semantics { heading() },
                )
            }
            item(key = "stream") {
                val count = when (mode) {
                    ReadFilter.Unread -> navigation?.unread
                    ReadFilter.Starred -> navigation?.starred
                    else -> null
                }
                DrawerRow(
                    mode.title, streamIcon(mode), selection.shows(Stream.All), { actions.open(Stream.All) }, count,
                    noun = mode.noun, tag = "stream",
                )
            }
            item(key = "highlights") {
                DrawerRow("Highlights", PaperIcons.Highlight, selection.highlights, actions.openHighlights)
            }
            item(key = "recent") {
                DrawerRow("Recently read", PaperIcons.Clock, selection.recent, actions.openRecent)
            }
            if (status.supported != false) {
                item(key = "offline") {
                    DrawerRow(
                        "Offline reading", PaperIcons.Download, selection.offline, actions.openOffline,
                        status.usage.articles, noun = "downloaded",
                    )
                }
            }

            if (navigation != null && sources != null) {
                views(navigation, sidebar, mode, selection, actions)
                sources(sources, mode, collapsedFolders, selection, iconUrl, actions)
                labels(navigation, sidebar, mode, selection, actions, canEdit = status.online) { dialog = it }
            }
        }
        HorizontalDivider()
        SidebarBar(status, actions)
    }

    when (val current = dialog) {
        LabelDialog.Create -> LabelNameDialog("New label", "", actions.createLabel) { dialog = null }
        is LabelDialog.Rename -> LabelNameDialog(
            "Rename label", current.label.title, { actions.renameLabel(current.label.id, it) },
        ) { dialog = null }
        is LabelDialog.Delete -> DeleteLabelDialog(current.label, actions.deleteLabel) { dialog = null }
        null -> Unit
    }
}

private fun streamIcon(mode: ReadFilter) = when (mode) {
    ReadFilter.Unread -> PaperIcons.Unread
    ReadFilter.Starred -> PaperIcons.Star
    ReadFilter.Read -> PaperIcons.CheckCircle
    ReadFilter.All, ReadFilter.Offline -> PaperIcons.Inbox
}

private val ReadFilter.noun: String get() = if (this == ReadFilter.All) "articles" else title.lowercase()

private fun LazyListScope.views(
    navigation: NavigationSnapshot, sidebar: SidebarState, mode: ReadFilter, selection: DrawerSelection, actions: DrawerActions,
) {
    if (navigation.savedViews.isEmpty()) return
    item(key = "views") { SectionTitle("Saved views", sidebar.viewsExpanded, actions.toggleViews) }
    if (!sidebar.viewsExpanded) return
    items(navigation.savedViews, key = { "view:${it.id}" }) { view ->
        val stream = Stream.View(view.id)
        val count = sidebar.counts.views[view.id]
        DrawerRow(
            view.title, PaperIcons.View, selection.shows(stream), { actions.open(stream) }, count?.count,
            capped = count?.capped == true, noun = mode.noun,
        )
    }
}

private fun LazyListScope.labels(
    navigation: NavigationSnapshot,
    sidebar: SidebarState,
    mode: ReadFilter,
    selection: DrawerSelection,
    actions: DrawerActions,
    canEdit: Boolean,
    onDialog: (LabelDialog) -> Unit,
) {
    // A server without labels leaves the field out.
    val labels = navigation.labels ?: return
    if (labels.isEmpty() && !canEdit) return
    item(key = "labels") {
        SectionTitle("Labels", sidebar.labelsExpanded, actions.toggleLabels) {
            IconButton({ onDialog(LabelDialog.Create) }, enabled = canEdit) {
                Icon(PaperIcons.Plus, "New label", Modifier.size(18.dp))
            }
        }
    }
    if (!sidebar.labelsExpanded) return
    items(labels, key = { "label:${it.id}" }) { label ->
        val stream = Stream.Label(label.id)
        DrawerRow(
            label.title, PaperIcons.Tag, selection.shows(stream), { actions.open(stream) },
            labelCount(label, mode, sidebar.counts), noun = mode.noun,
        ) { LabelMenu(label, canEdit, onDialog) }
    }
}

/** Null while the count isn't known. */
fun labelCount(label: PaperLabel, mode: ReadFilter, counts: SidebarCounts): Int? = when (mode) {
    ReadFilter.Unread -> label.unreadCount
    ReadFilter.Starred -> counts.stars?.let { it[Stream.Label(label.id)] ?: 0 }
    ReadFilter.All, ReadFilter.Offline -> label.count
    ReadFilter.Read -> if (label.count == null || label.unreadCount == null) null else maxOf(0, label.count - label.unreadCount)
}

@Composable
private fun LabelMenu(label: PaperLabel, enabled: Boolean, onDialog: (LabelDialog) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }, enabled = enabled) {
            Icon(PaperIcons.More, "Edit label ${label.title}", Modifier.size(18.dp))
        }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text("Rename") }, {
                open = false
                onDialog(LabelDialog.Rename(label))
            }, leadingIcon = { Icon(PaperIcons.Edit, null, Modifier.size(18.dp)) })
            DropdownMenuItem({ Text("Delete") }, {
                open = false
                onDialog(LabelDialog.Delete(label))
            }, leadingIcon = { Icon(PaperIcons.Trash, null, Modifier.size(18.dp)) })
        }
    }
}

private fun LazyListScope.sources(
    sources: SidebarSources,
    mode: ReadFilter,
    collapsed: Set<String>,
    selection: DrawerSelection,
    iconUrl: (Feed) -> String?,
    actions: DrawerActions,
) {
    val filtered = mode == ReadFilter.Unread || mode == ReadFilter.Starred
    if (sources.isEmpty && !filtered) return
    item(key = "sources") { SectionTitle("Sources") }
    if (sources.isEmpty) {
        item(key = "no-sources") {
            Text(
                "0 ${mode.noun}", Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        return
    }
    @Composable
    fun Source(feed: Feed, indent: Dp) {
        val stream = Stream.Feed(feed.id)
        DrawerRow(
            feed.title, null, selection.shows(stream), { actions.open(stream) }, sources.counts[stream],
            noun = mode.noun, indent = indent, mark = { FeedMark(feed.title, iconUrl(feed)) },
        )
    }
    for (folder in sources.folders) {
        val stream = Stream.Category(folder.id)
        val expanded = folder.id !in collapsed
        item(key = "folder:${folder.id}") {
            DrawerRow(
                folder.title, PaperIcons.Folder, selection.shows(stream), { actions.open(stream) }, sources.counts[stream],
                noun = mode.noun,
            ) {
                if (folder.feeds.isNotEmpty()) {
                    IconButton(
                        { actions.toggleFolder(folder.id) },
                        Modifier.semantics { stateDescription = expansion(expanded) },
                    ) { Chevron(expanded, "Feeds in ${folder.title}") }
                }
            }
        }
        if (expanded) items(folder.feeds, key = { "feed:${it.id}" }) { Source(it, 16.dp) }
    }
    items(sources.feeds, key = { "feed:${it.id}" }) { Source(it, 0.dp) }
}

private fun expansion(expanded: Boolean) = if (expanded) "Expanded" else "Collapsed"

@Composable
private fun Chevron(expanded: Boolean, description: String?) {
    val angle by animateFloatAsState(if (expanded) 180f else 0f, label = "chevron")
    Icon(PaperIcons.ChevronDown, description, Modifier.size(18.dp).rotate(angle))
}

@Composable
private fun DrawerRow(
    title: String,
    icon: ImageVector?,
    selected: Boolean,
    onClick: () -> Unit,
    count: Int? = null,
    capped: Boolean = false,
    noun: String = "unread",
    indent: Dp = 0.dp,
    tag: String = "source",
    mark: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) = NavigationDrawerItem(
    label = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
    selected = selected,
    onClick = onClick,
    icon = mark ?: icon?.let { { Icon(it, null, Modifier.size(20.dp)) } },
    badge = {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (count != null && (count > 0 || capped)) {
                val number = NumberFormat.getIntegerInstance().format(count) + if (capped) "+" else ""
                Text(
                    number,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { contentDescription = "$number $noun" },
                )
            }
            trailing?.invoke()
        }
    },
    colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
    modifier = Modifier.testTag(tag).padding(start = indent).heightIn(min = 48.dp),
)

/** With [onToggle] the whole title opens and closes its section. */
@Composable
private fun SectionTitle(
    title: String, expanded: Boolean = true, onToggle: (() -> Unit)? = null, trailing: (@Composable () -> Unit)? = null,
) = Row(
    Modifier.fillMaxWidth().padding(top = 8.dp, end = 8.dp).heightIn(min = 48.dp),
    verticalAlignment = Alignment.CenterVertically,
) {
    val toggle = if (onToggle == null) Modifier else Modifier.clip(MaterialTheme.shapes.small)
        .clickable(onClickLabel = if (expanded) "Collapse" else "Expand", role = Role.Button, onClick = onToggle)
        .semantics { stateDescription = expansion(expanded) }
    Row(
        toggle.weight(1f).heightIn(min = 48.dp).padding(start = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            title,
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.semantics { heading() },
        )
        if (onToggle != null) Chevron(expanded, null)
    }
    trailing?.invoke()
}

/** What the bottom of the sidebar says about the connection. */
fun sidebarStatus(status: LibraryStatus, now: Long): String {
    if (!status.online) {
        val pending = status.pendingCount
        val changes = if (pending == 0) "" else " · $pending change${if (pending == 1) "" else "s"} waiting"
        return offlineTitle(status) + changes
    }
    if (status.syncing) return "Updating…"
    val minutes = (now - (status.lastSynced ?: return "Refresh")) / 60_000
    fun ago(count: Long, unit: String) = "Updated $count $unit${if (count == 1L) "" else "s"} ago"
    return when {
        minutes < 1 -> "Updated just now"
        minutes < 60 -> "Updated $minutes min ago"
        minutes < 24 * 60 -> ago(minutes / 60, "hour")
        else -> ago(minutes / (24 * 60), "day")
    }
}

/** A device can have a network and still not reach a server on another one. */
private fun offlineTitle(status: LibraryStatus) = if (status.networkAvailable) "Can't reach server" else "Offline"

@Composable
private fun SidebarBar(status: LibraryStatus, actions: DrawerActions) {
    var explaining by rememberSaveable { mutableStateOf(false) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(status.lastSynced) {
        while (true) {
            now = System.currentTimeMillis()
            delay(30_000)
        }
    }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp).testTag("sidebar-bar"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(actions.openSettings) { Icon(PaperIcons.Settings, "Settings", Modifier.size(20.dp)) }
        Row(
            Modifier.weight(1f).heightIn(min = 48.dp).clip(MaterialTheme.shapes.small)
                .clickable(onClickLabel = if (status.online) "Refresh" else "Show offline status", role = Role.Button) {
                    if (status.online) actions.refresh() else explaining = true
                }
                .padding(horizontal = 8.dp).testTag("sidebar-status"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (!status.online) Icon(PaperIcons.Offline, null, Modifier.size(16.dp), MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                sidebarStatus(status, now),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
    if (explaining) OfflineDialog(status, actions) { explaining = false }
}

@Composable
private fun OfflineDialog(status: LibraryStatus, actions: DrawerActions, onDismiss: () -> Unit) {
    val pending = status.pendingCount
    val saved = status.usage.articles
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(offlineTitle(status)) },
        text = {
            Text(
                listOfNotNull(
                    if (status.networkAvailable) {
                        "Your device has a network connection, but Paper couldn't reach your server. Check any VPN or tailnet you use."
                    } else {
                        "Connect to a network to sync with your server."
                    },
                    when (pending) {
                        0 -> null
                        1 -> "1 article change is waiting. Paper sends it when it reconnects."
                        else -> "$pending article changes are waiting. Paper sends them when it reconnects."
                    },
                    "$saved article${if (saved == 1) "" else "s"} saved on this device.".takeIf { status.supported != false },
                ).joinToString("\n\n"),
            )
        },
        confirmButton = {
            if (status.networkAvailable) {
                TextButton({
                    onDismiss()
                    actions.refresh()
                }) { Text("Try again") }
            } else {
                TextButton(onDismiss) { Text("OK") }
            }
        },
        dismissButton = {
            if (status.supported != false) {
                TextButton({
                    onDismiss()
                    actions.openOffline()
                }) { Text("Read offline") }
            }
        },
    )
}

@Composable
private fun DeleteLabelDialog(label: PaperLabel, onDelete: suspend (Int) -> Unit, onDismiss: () -> Unit) {
    var issue by rememberSaveable { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("Delete \"${label.title}\"?") },
        text = { Text(issue ?: "Paper removes this label from every article. The articles stay.") },
        confirmButton = {
            TextButton({
                busy = true
                scope.launch {
                    try {
                        onDelete(label.id)
                        onDismiss()
                    } catch (error: PaperError) {
                        issue = error.userMessage
                    } finally {
                        busy = false
                    }
                }
            }, enabled = !busy) { Text("Delete") }
        },
        dismissButton = { TextButton(onDismiss, enabled = !busy) { Text("Cancel") } },
    )
}
