package io.github.cliophate.paper.ui.library

import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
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
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.userMessage
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.ui.common.FeedMark
import io.github.cliophate.paper.ui.common.LabelNameDialog
import io.github.cliophate.paper.ui.common.PaperIcons
import java.text.NumberFormat
import kotlinx.coroutines.launch

/** What the sidebar can do. The screen closes a modal drawer after each navigation. */
class DrawerActions(
    val open: (Stream) -> Unit,
    val openRecent: () -> Unit,
    val openOffline: () -> Unit,
    val openSettings: () -> Unit,
    val toggleFolder: (String) -> Unit,
    val createLabel: suspend (String) -> Unit,
    val renameLabel: suspend (Int, String) -> Unit,
    val deleteLabel: suspend (Int) -> Unit,
)

private sealed interface LabelDialog {
    data object Create : LabelDialog
    data class Rename(val label: PaperLabel) : LabelDialog
    data class Delete(val label: PaperLabel) : LabelDialog
}

@Composable
fun LibraryDrawer(
    status: LibraryStatus,
    filter: StoryFilter,
    openFolders: Set<String>,
    iconUrl: (Feed) -> String?,
    actions: DrawerActions,
    modifier: Modifier = Modifier,
) {
    var dialog by remember { mutableStateOf<LabelDialog?>(null) }
    val navigation = status.navigation
    val starred = filter.stream == Stream.All && filter.readFilter == ReadFilter.Starred
    fun selected(stream: Stream) = !filter.recent && !starred && filter.stream == stream

    LazyColumn(modifier.testTag("drawer"), contentPadding = PaddingValues(horizontal = 12.dp, vertical = 12.dp)) {
        item(key = "title") {
            Text(
                "Paper",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 16.dp).semantics { heading() },
            )
        }
        item(key = "all") {
            DrawerRow("All", PaperIcons.Inbox, selected(Stream.All), { actions.open(Stream.All) }, navigation?.unread)
        }
        item(key = "starred") {
            DrawerRow(
                "Starred", PaperIcons.Star, !filter.recent && starred, { actions.open(Stream.Starred) },
                navigation?.starred, countNoun = "starred",
            )
        }
        item(key = "recent") {
            DrawerRow("Recently read", PaperIcons.Clock, filter.recent, actions.openRecent)
        }

        if (navigation != null) {
            labels(navigation, ::selected, actions, canEdit = status.online) { dialog = it }
            if (navigation.savedViews.isNotEmpty()) {
                item(key = "views") { SectionTitle("Saved views") }
                items(navigation.savedViews, key = { "view:${it.id}" }) { view ->
                    val stream = Stream.View(view.id)
                    DrawerRow(view.title, PaperIcons.View, selected(stream), { actions.open(stream) })
                }
            }
            feeds(navigation, openFolders, ::selected, iconUrl, actions)
        }

        item(key = "offline") { OfflineCard(status, actions.openOffline) }
        item(key = "settings") {
            DrawerRow("Settings", PaperIcons.Settings, false, actions.openSettings)
        }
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

private fun LazyListScope.labels(
    navigation: NavigationSnapshot,
    selected: (Stream) -> Boolean,
    actions: DrawerActions,
    canEdit: Boolean,
    onDialog: (LabelDialog) -> Unit,
) {
    // A server without labels leaves the field out.
    val labels = navigation.labels ?: return
    item(key = "labels") {
        SectionTitle("Labels") {
            IconButton({ onDialog(LabelDialog.Create) }, enabled = canEdit) {
                Icon(PaperIcons.Plus, "New label", Modifier.size(18.dp))
            }
        }
    }
    items(labels, key = { "label:${it.id}" }) { label ->
        val stream = Stream.Label(label.id)
        DrawerRow(label.title, PaperIcons.Tag, selected(stream), { actions.open(stream) }, label.unreadCount) {
            LabelMenu(label, canEdit, onDialog)
        }
    }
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

private fun LazyListScope.feeds(
    navigation: NavigationSnapshot,
    openFolders: Set<String>,
    selected: (Stream) -> Boolean,
    iconUrl: (Feed) -> String?,
    actions: DrawerActions,
) {
    if (navigation.folders.isEmpty() && navigation.uncategorized.isEmpty()) return
    item(key = "feeds") { SectionTitle("Feeds") }
    for (folder in navigation.folders) {
        val stream = Stream.Category(folder.id)
        val expanded = folder.id in openFolders
        item(key = "folder:${folder.id}") {
            DrawerRow(folder.title, PaperIcons.Folder, selected(stream), { actions.open(stream) }, folder.unread) {
                IconButton(
                    { actions.toggleFolder(folder.id) },
                    Modifier.semantics { stateDescription = if (expanded) "Expanded" else "Collapsed" },
                ) {
                    Icon(
                        PaperIcons.ChevronDown, "Feeds in ${folder.title}",
                        Modifier.size(18.dp).rotate(if (expanded) 180f else 0f),
                    )
                }
            }
        }
        if (expanded) {
            // The same feed can be in two open folders, so the folder is part of the key.
            items(folder.feeds, key = { "folder:${folder.id}:${it.id}" }) { FeedRow(it, selected, iconUrl, actions, 16.dp) }
        }
    }
    items(navigation.uncategorized, key = { "feed:${it.id}" }) { FeedRow(it, selected, iconUrl, actions, 0.dp) }
}

@Composable
private fun FeedRow(
    feed: Feed, selected: (Stream) -> Boolean, iconUrl: (Feed) -> String?, actions: DrawerActions, indent: Dp,
) {
    val stream = Stream.Feed(feed.id)
    DrawerRow(
        feed.title, null, selected(stream), { actions.open(stream) }, feed.unread, indent = indent,
        mark = { FeedMark(feed.title, iconUrl(feed)) },
    )
}

@Composable
private fun DrawerRow(
    title: String,
    icon: ImageVector?,
    selected: Boolean,
    onClick: () -> Unit,
    count: Int? = null,
    countNoun: String = "unread",
    indent: Dp = 0.dp,
    mark: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) = NavigationDrawerItem(
    label = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
    selected = selected,
    onClick = onClick,
    icon = mark ?: icon?.let { { Icon(it, null, Modifier.size(20.dp)) } },
    badge = {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (count != null && count > 0) {
                val number = NumberFormat.getIntegerInstance().format(count)
                Text(
                    number,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { contentDescription = "$number $countNoun" },
                )
            }
            trailing?.invoke()
        }
    },
    colors = NavigationDrawerItemDefaults.colors(unselectedContainerColor = Color.Transparent),
    modifier = Modifier.padding(start = indent).heightIn(min = 48.dp),
)

@Composable
private fun SectionTitle(title: String, trailing: (@Composable () -> Unit)? = null) = Row(
    Modifier.fillMaxWidth().padding(start = 16.dp, top = 8.dp, end = 8.dp).heightIn(min = 48.dp),
    verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.SpaceBetween,
) {
    Text(
        title,
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.semantics { heading() },
    )
    trailing?.invoke()
}

@Composable
private fun OfflineCard(status: LibraryStatus, onOpen: () -> Unit) {
    val context = LocalContext.current
    val detail = when {
        status.supported == false -> "This server version doesn't support offline reading."
        status.syncing -> "Syncing. ${status.usage.articles} articles saved."
        !status.online -> "Offline. ${status.usage.articles} articles saved."
        else -> listOfNotNull(
            "${status.usage.articles} articles saved, ${Formatter.formatShortFileSize(context, status.usage.bytes)}.",
            status.lastSynced?.let { "Synced ${DateUtils.getRelativeTimeSpanString(it)}." },
        ).joinToString(" ")
    }
    OutlinedCard(
        colors = CardDefaults.outlinedCardColors(containerColor = Color.Transparent),
        modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp),
    ) {
        Row(
            Modifier.clickable(enabled = status.supported != false, onClick = onOpen).padding(16.dp).fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(if (status.online) PaperIcons.Download else PaperIcons.Offline, null, Modifier.size(20.dp))
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("Offline reading", style = MaterialTheme.typography.titleSmall)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (status.pendingCount > 0) {
                    Text(
                        "${status.pendingCount} change${if (status.pendingCount == 1) "" else "s"} waiting to sync",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary,
                    )
                }
                if (status.syncing) LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 4.dp))
            }
        }
    }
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
