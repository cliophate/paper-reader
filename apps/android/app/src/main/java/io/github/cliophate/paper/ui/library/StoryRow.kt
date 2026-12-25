package io.github.cliophate.paper.ui.library

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.RelativeDirection
import io.github.cliophate.paper.ui.common.FeedMark
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import kotlin.math.roundToInt
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

class StoryActions(
    val open: (Entry) -> Unit,
    val toggleRead: (Entry) -> Unit,
    val toggleStar: (Entry) -> Unit,
    val markRelative: (Entry, RelativeDirection) -> Unit,
    val editLabels: (Entry) -> Unit,
    val share: (Entry) -> Unit,
    val openInBrowser: (Entry) -> Unit,
)

/** Swipe right to toggle read, swipe left to toggle the star. The row always springs back. */
@Composable
fun StoryRow(
    entry: Entry,
    age: String,
    iconUrl: String?,
    selected: Boolean,
    canMarkRelative: Boolean,
    actions: StoryActions,
    modifier: Modifier = Modifier,
) {
    val swipe = rememberSwipeToDismissBoxState()
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    LaunchedEffect(swipe) {
        snapshotFlow { swipe.targetValue }.drop(1).collect {
            haptics.performHapticFeedback(
                if (it == SwipeToDismissBoxValue.Settled) HapticFeedbackType.SegmentTick
                else HapticFeedbackType.GestureThresholdActivate,
            )
        }
    }

    SwipeToDismissBox(
        state = swipe,
        modifier = modifier,
        onDismiss = { value ->
            if (value == SwipeToDismissBoxValue.StartToEnd) actions.toggleRead(entry)
            else if (value == SwipeToDismissBoxValue.EndToStart) actions.toggleStar(entry)
            scope.launch { swipe.reset() }
        },
        backgroundContent = {
            SwipeBackground(swipe.dismissDirection, swipe.targetValue != SwipeToDismissBoxValue.Settled, entry)
        },
    ) {
        StoryContent(entry, age, iconUrl, selected, canMarkRelative, actions)
    }
}

@Composable
private fun SwipeBackground(direction: SwipeToDismissBoxValue, armed: Boolean, entry: Entry) {
    if (direction == SwipeToDismissBoxValue.Settled) return
    val palette = LocalPaperPalette.current
    val scheme = MaterialTheme.colorScheme
    val read = direction == SwipeToDismissBoxValue.StartToEnd
    val color by animateColorAsState(
        if (!armed) palette.soft else if (read) scheme.tertiary else palette.accent, label = "swipe",
    )
    val tint = if (!armed) palette.muted else if (read) scheme.onTertiary else palette.accentInk
    val icon = when {
        read && entry.read -> PaperIcons.Unread
        read -> PaperIcons.Check
        entry.starred -> PaperIcons.Star
        else -> PaperIcons.StarFilled
    }
    Box(
        Modifier.fillMaxSize().background(color).padding(horizontal = 24.dp),
        contentAlignment = if (read) Alignment.CenterStart else Alignment.CenterEnd,
    ) { Icon(icon, null, Modifier.size(22.dp), tint) }
}

@Composable
private fun StoryContent(
    entry: Entry, age: String, iconUrl: String?, selected: Boolean, canMarkRelative: Boolean, actions: StoryActions,
) {
    var menu by remember { mutableStateOf(false) }
    val haptics = LocalHapticFeedback.current
    val scheme = MaterialTheme.colorScheme
    val palette = LocalPaperPalette.current
    val readLabel = if (entry.read) "Mark unread" else "Mark read"
    val starLabel = if (entry.starred) "Unstar" else "Star"

    Box(
        Modifier
            .fillMaxWidth()
            .background(if (selected) palette.selected else palette.panel)
            .combinedClickable(
                onClickLabel = "Open article",
                onLongClickLabel = "Article actions",
                onLongClick = {
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                    menu = true
                },
                onClick = { actions.open(entry) },
            )
            .semantics {
                stateDescription = if (entry.read) "Read" else "Unread"
                customActions = listOf(
                    CustomAccessibilityAction(readLabel) { actions.toggleRead(entry); true },
                    CustomAccessibilityAction(starLabel) { actions.toggleStar(entry); true },
                )
            },
    ) {
        Row(Modifier.padding(start = 8.dp, end = 16.dp, top = 12.dp, bottom = 12.dp)) {
            Box(Modifier.size(width = 16.dp, height = 20.dp), contentAlignment = Alignment.Center) {
                if (!entry.read) Box(Modifier.size(7.dp).background(palette.accent, CircleShape))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FeedMark(entry.feedTitle, iconUrl, size = 18.dp)
                    Text(
                        entry.feedTitle, Modifier.weight(1f), style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    if (entry.starred) {
                        Icon(PaperIcons.StarFilled, "Starred", Modifier.size(14.dp), palette.accent)
                    }
                    Text(age, style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
                }
                Text(
                    entry.headline,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = if (entry.read) FontWeight.Normal else FontWeight.SemiBold,
                    color = if (entry.read) scheme.onSurfaceVariant else scheme.onSurface,
                    maxLines = 3, overflow = TextOverflow.Ellipsis,
                )
                if (entry.excerpt.isNotBlank()) {
                    Text(
                        entry.excerpt, style = MaterialTheme.typography.bodyMedium, color = scheme.onSurfaceVariant,
                        maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    details(entry), style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        }

        DropdownMenu(menu, { menu = false }) {
            @Composable
            fun item(text: String, icon: ImageVector, enabled: Boolean = true, action: () -> Unit) = DropdownMenuItem(
                text = { Text(text) },
                onClick = {
                    menu = false
                    action()
                },
                enabled = enabled,
                leadingIcon = { Icon(icon, null, Modifier.size(20.dp)) },
            )
            item(readLabel, if (entry.read) PaperIcons.Unread else PaperIcons.Check) { actions.toggleRead(entry) }
            item(starLabel, if (entry.starred) PaperIcons.StarFilled else PaperIcons.Star) { actions.toggleStar(entry) }
            HorizontalDivider()
            item("Mark above read", PaperIcons.SortUp, canMarkRelative) {
                actions.markRelative(entry, RelativeDirection.above)
            }
            item("Mark below read", PaperIcons.SortDown, canMarkRelative) {
                actions.markRelative(entry, RelativeDirection.below)
            }
            HorizontalDivider()
            item("Labels", PaperIcons.Tag) { actions.editLabels(entry) }
            if (entry.originalUrl != null) {
                item("Share", PaperIcons.Share) { actions.share(entry) }
                item("Open in browser", PaperIcons.External) { actions.openInBrowser(entry) }
            }
        }
    }
}

private fun details(entry: Entry): String {
    val progress = entry.readingPosition?.takeIf { it in 0.02..0.97 }?.let { "${(it * 100).roundToInt()}% read" }
    return (listOfNotNull("${entry.readingMinutes} min", progress) + entry.labels.orEmpty().map { it.title })
        .joinToString(" · ")
}
