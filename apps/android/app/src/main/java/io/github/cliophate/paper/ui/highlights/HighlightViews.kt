package io.github.cliophate.paper.ui.highlights

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReaderHighlight
import io.github.cliophate.paper.data.sync.NoteTarget
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.library.ActionIcon
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import kotlinx.coroutines.launch

/** What can happen to a highlight. Null leaves an action out. */
class PassageActions(
    val open: (ReaderHighlight) -> Unit,
    val addNote: (ReaderHighlight) -> Unit,
    val editNote: (ReaderHighlight, LibraryAnnotation) -> Unit,
    val removeNote: (LibraryAnnotation) -> Unit,
    val copy: (ReaderHighlight) -> Unit,
    val remove: (ReaderHighlight) -> Unit,
    val kirby: ((ReaderHighlight) -> Unit)? = null,
    val discuss: ((ReaderHighlight) -> Unit)? = null,
    val export: ((ReaderHighlight) -> Unit)? = null,
)

/** A passage with the reader's highlight color beside it, followed by its notes. */
@Composable
fun HighlightItem(highlight: ReaderHighlight, openLabel: String, actions: PassageActions, modifier: Modifier = Modifier) {
    val palette = LocalPaperPalette.current
    var menu by remember(highlight.id) { mutableStateOf(false) }

    @Composable
    fun item(text: String, icon: ImageVector, action: () -> Unit) = DropdownMenuItem(
        text = { Text(text) },
        onClick = {
            menu = false
            action()
        },
        leadingIcon = { Icon(icon, null, Modifier.size(20.dp)) },
    )

    Column(modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Text(
                highlight.anchor.quote.exact,
                style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Serif,
                maxLines = 12, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
                    .clickable(onClickLabel = openLabel) { actions.open(highlight) }
                    .padding(vertical = 8.dp)
                    .drawBehind {
                        val width = 3.dp.toPx()
                        val x = if (layoutDirection == LayoutDirection.Rtl) size.width - width else 0f
                        drawRect(palette.highlightRule, Offset(x, 0f), Size(width, size.height))
                    }
                    .padding(start = 14.dp),
            )
            Box {
                ActionIcon(PaperIcons.More, "Highlight actions") { menu = true }
                DropdownMenu(menu, { menu = false }) {
                    item("Add note", PaperIcons.Plus) { actions.addNote(highlight) }
                    item("Copy text", PaperIcons.Copy) { actions.copy(highlight) }
                    actions.kirby?.let { item("Send to Kirby", PaperIcons.Edit) { it(highlight) } }
                    actions.discuss?.let { item("Discuss", PaperIcons.Discussion) { it(highlight) } }
                    actions.export?.let { item("Share article highlights", PaperIcons.Share) { it(highlight) } }
                    HorizontalDivider()
                    item("Remove highlight", PaperIcons.Trash) { actions.remove(highlight) }
                }
            }
        }
        highlight.notes.forEach { note ->
            Row(Modifier.padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    note.note, Modifier.weight(1f).clickable(onClickLabel = "Edit note") { actions.editNote(highlight, note) }
                        .padding(vertical = 8.dp),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                ActionIcon(PaperIcons.Edit, "Edit note") { actions.editNote(highlight, note) }
                ActionIcon(PaperIcons.Trash, "Delete note") { actions.removeNote(note) }
            }
        }
    }
}

/** The open article's highlights. [focused] is the key of the one someone tapped. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HighlightsSheet(
    highlights: List<ReaderHighlight>, focused: String?, actions: PassageActions, onShare: () -> Unit, onDismiss: () -> Unit,
) = ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = focused != null)) {
    HighlightsList(highlights, focused, actions, onShare)
}

@Composable
fun HighlightsList(
    highlights: List<ReaderHighlight>, focused: String?, actions: PassageActions, onShare: () -> Unit,
) {
    val scroll = rememberLazyListState()
    LaunchedEffect(focused) {
        val index = highlights.indexOfFirst { it.anchor.key == focused }
        if (index >= 0) scroll.scrollToItem(index)
    }
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.padding(start = 24.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Highlights", Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleLarge)
            ActionIcon(PaperIcons.Share, "Share highlights", enabled = highlights.isNotEmpty(), onClick = onShare)
        }
        if (highlights.isEmpty()) {
            Text(
                "Select text in the article, then choose Highlight or Note.",
                Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 40.dp), textAlign = TextAlign.Center,
                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        LazyColumn(
            state = scroll, contentPadding = PaddingValues(start = 24.dp, end = 12.dp, bottom = 24.dp),
            modifier = Modifier.testTag("highlights"),
        ) {
            items(highlights, key = { it.anchor.key + it.id }) { HighlightItem(it, "Show in article", actions) }
        }
    }
}

/** Adds a note or edits one. [onSave] returns false when this device couldn't store it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NoteEditor(
    target: NoteTarget, onSave: suspend (String, LibraryAnnotation?) -> Boolean, onDismiss: () -> Unit,
) = ModalBottomSheet(
    onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
) { NoteForm(target, onSave, onDismiss) }

@Composable
fun NoteForm(target: NoteTarget, onSave: suspend (String, LibraryAnnotation?) -> Boolean, onDismiss: () -> Unit) {
    // The first note is the one being edited. An empty list means a new note.
    var editing by rememberSaveable { mutableStateOf(target.notes.firstOrNull()?.id) }
    val note = target.notes.firstOrNull { it.id == editing }
    var text by rememberSaveable { mutableStateOf(note?.note.orEmpty()) }
    var failed by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val outdated = note != null && note.revision == null
    val tooLong = text.length > PassageAnchor.MAX_NOTE

    Column(
        Modifier.imePadding().padding(horizontal = 24.dp).padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(
            if (note == null) "Add note" else "Edit note", Modifier.semantics { heading() },
            style = MaterialTheme.typography.titleLarge,
        )
        SelectionContainer(Modifier.heightIn(max = 120.dp).verticalScroll(rememberScrollState())) {
            Text(target.anchor.quote.exact, style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Serif)
        }
        if (target.notes.size > 1) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                target.notes.take(3).forEach { item ->
                    FilterChip(
                        item.id == editing,
                        {
                            editing = item.id
                            text = item.note
                        },
                        enabled = text == note?.note,
                        label = { Text(item.note.take(24), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        modifier = Modifier.weight(1f, fill = false),
                    )
                }
            }
        }
        OutlinedTextField(
            text, { text = it },
            label = { Text("Note") },
            isError = tooLong || failed,
            supportingText = when {
                failed -> ({ Text("Paper couldn't save this note on your device. Try again.") })
                outdated -> ({ Text("Connect to your server before editing this saved note.") })
                tooLong -> ({ Text("Shorten the note to 32,000 characters.") })
                else -> null
            },
            minLines = 3, maxLines = 10,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("note"),
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
            TextButton(onDismiss) { Text("Cancel") }
            Button(
                { scope.launch { if (onSave(text, note)) onDismiss() else failed = true } },
                enabled = text.isNotBlank() && !tooLong && !outdated && text != note?.note,
            ) { Text("Save") }
        }
    }
}

@Composable
fun RemoveAnnotationDialog(row: LibraryAnnotation, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val note = row.parentId != null
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (note) "Delete this note?" else "Remove this highlight and its notes?") },
        text = { Text("You can't undo this.") },
        confirmButton = { TextButton(onConfirm) { Text(if (note) "Delete" else "Remove") } },
        dismissButton = { TextButton(onDismiss) { Text("Cancel") } },
    )
}
