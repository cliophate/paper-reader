package io.github.cliophate.paper.ui.discussion

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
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
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleStartEffect
import io.github.cliophate.paper.data.api.Discussion
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.library.ActionIcon

class DiscussionActions(
    val setQuestion: (String) -> Unit,
    val removeQuote: () -> Unit,
    val send: () -> Unit,
    val stop: () -> Unit,
    val delete: () -> Unit,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DiscussionSheet(state: DiscussionState, controller: DiscussionController) {
    LifecycleStartEffect(state.target) {
        controller.connect()
        onStopOrDispose { controller.disconnect() }
    }
    ModalBottomSheet(controller::close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        DiscussionView(
            state,
            DiscussionActions(controller::setQuestion, controller::removeQuote, controller::send, controller::stop, controller::delete),
            Modifier.fillMaxHeight(),
        )
    }
}

private val citation = Regex("\\[(P[0-9]+)]")

/** Turns [P1] into a link when the article has that paragraph. Anything else stays text. */
fun citations(text: String, paragraphs: Set<String>, color: Color, onOpen: (String) -> Unit): AnnotatedString = buildAnnotatedString {
    var start = 0
    for (match in citation.findAll(text)) {
        val id = match.groupValues[1]
        if (id !in paragraphs) continue
        append(text.substring(start, match.range.first))
        withLink(LinkAnnotation.Clickable(id, TextLinkStyles(SpanStyle(color, fontWeight = FontWeight.SemiBold))) { onOpen(id) }) {
            append(match.value)
        }
        start = match.range.last + 1
    }
    append(text.substring(start))
}

@Composable
fun DiscussionView(state: DiscussionState, actions: DiscussionActions, modifier: Modifier = Modifier) {
    var deleting by rememberSaveable { mutableStateOf(false) }
    var source by rememberSaveable { mutableStateOf<String?>(null) }
    val discussion = state.discussion

    Column(modifier.fillMaxWidth().imePadding()) {
        Row(Modifier.padding(start = 24.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Discuss", Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleLarge)
            ActionIcon(
                PaperIcons.Trash, "Delete discussion", enabled = discussion != null && !discussion.busy && !state.sending,
            ) { deleting = true }
        }
        if (discussion != null) {
            Conversation(state, discussion, { source = it }, Modifier.weight(1f))
        } else {
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                if (state.issue == null) {
                    CircularProgressIndicator(
                        Modifier.size(28.dp).semantics { contentDescription = "Opening discussion" }, strokeWidth = 2.dp,
                    )
                }
            }
        }
        state.issue?.let {
            Text(
                it, Modifier.padding(horizontal = 24.dp, vertical = 8.dp).semantics { liveRegion = LiveRegionMode.Polite },
                color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodyMedium,
            )
        }
        if (state.reconnecting) {
            Text(
                "Reconnecting to Paper", Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
                color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium,
            )
        }
        if (discussion != null) {
            HorizontalDivider()
            Composer(state, discussion.busy, actions)
        }
    }

    if (deleting) {
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text("Delete this discussion?") },
            text = { Text("This also deletes the copy of the article it was based on. The article itself stays.") },
            confirmButton = {
                TextButton({
                    deleting = false
                    actions.delete()
                }) { Text("Delete") }
            },
            dismissButton = { TextButton({ deleting = false }) { Text("Cancel") } },
        )
    }
    discussion?.source?.paragraphs?.firstOrNull { it.id == source }?.let { paragraph ->
        AlertDialog(
            onDismissRequest = { source = null },
            title = { Text("Source paragraph ${paragraph.id}") },
            text = {
                SelectionContainer(Modifier.verticalScroll(rememberScrollState())) {
                    Text(paragraph.text, style = MaterialTheme.typography.bodyLarge, fontFamily = FontFamily.Serif)
                }
            },
            confirmButton = { TextButton({ source = null }) { Text("Close") } },
        )
    }
}

@Composable
private fun Conversation(state: DiscussionState, discussion: Discussion, onSource: (String) -> Unit, modifier: Modifier) {
    val scroll = rememberLazyListState()
    val paragraphs = remember(discussion.source) { discussion.source.paragraphs.map { it.id }.toSet() }
    val atEnd by remember { derivedStateOf { !scroll.canScrollForward } }
    var follow by remember { mutableStateOf(true) }
    // New text also moves the end, so only a scroll by hand stops the list from following it.
    LaunchedEffect(scroll.isScrollInProgress) { if (!scroll.isScrollInProgress) follow = atEnd }
    LaunchedEffect(discussion.revision, discussion.messages.size) {
        if (follow) scroll.scrollToItem(discussion.messages.size + 1)
    }

    LazyColumn(
        modifier.fillMaxWidth().testTag("conversation"), scroll,
        PaddingValues(horizontal = 24.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(20.dp),
    ) {
        item(key = "source") { SourceHeader(state, discussion) }
        items(discussion.messages, key = { it.id }) { Message(it, paragraphs, onSource) }
        // Scrolling here shows the last line of a long reply, not its first.
        item(key = "end") { Box(Modifier.size(1.dp)) }
    }
}

@Composable
private fun SourceHeader(state: DiscussionState, discussion: Discussion) = Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val small = MaterialTheme.typography.bodySmall
    Text(discussion.source.title, style = MaterialTheme.typography.titleMedium, fontFamily = FontFamily.Serif)
    state.provider?.let { Text("${it.name} · ${it.model}", style = MaterialTheme.typography.labelMedium, color = muted) }
    if (discussion.source.warning.isNotEmpty()) Text(discussion.source.warning, style = small, color = muted)
    if (state.differentVersion) {
        Text("This discussion uses a different version of the article. Delete it to use the current one.", style = small)
    }
    if (discussion.messages.isEmpty()) {
        Text(
            "Sending shares the article and this conversation with your ${state.provider?.name ?: "AI provider"}.",
            style = small, color = muted,
        )
    }
}

@Composable
private fun Message(message: Discussion.Message, paragraphs: Set<String>, onSource: (String) -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val content = @Composable {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(if (message.role == "user") "You" else "Paper", style = MaterialTheme.typography.labelLarge)
            message.quote?.takeIf { it.isNotEmpty() }?.let {
                Text(it, style = MaterialTheme.typography.bodyMedium, fontFamily = FontFamily.Serif, color = scheme.onSurfaceVariant)
            }
            if (message.text.isNotEmpty()) {
                val text = remember(message.text, paragraphs, scheme) { citations(message.text, paragraphs, scheme.primary, onSource) }
                SelectionContainer { Text(text, style = MaterialTheme.typography.bodyLarge) }
            }
            if (message.running) {
                CircularProgressIndicator(
                    Modifier.size(16.dp).semantics { contentDescription = "Paper is answering" }, strokeWidth = 2.dp,
                )
            }
            message.error?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = scheme.primary) }
        }
    }
    if (message.role != "user") return content()
    Surface(Modifier.fillMaxWidth(), MaterialTheme.shapes.medium, scheme.surfaceContainer, scheme.onSurface) {
        Box(Modifier.padding(16.dp)) { content() }
    }
}

@Composable
private fun Composer(state: DiscussionState, busy: Boolean, actions: DiscussionActions) = Column(
    Modifier.padding(start = 24.dp, end = 16.dp, top = 12.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
) {
    // The field owns its text, so a fast typist never waits for the controller.
    var draft by rememberSaveable { mutableStateOf(state.question) }
    LaunchedEffect(state.question) { if (state.question.isEmpty()) draft = "" }
    if (state.quote.isNotEmpty()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                state.quote, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, fontFamily = FontFamily.Serif,
                maxLines = 3, overflow = TextOverflow.Ellipsis,
            )
            ActionIcon(PaperIcons.Close, "Remove passage", enabled = !state.sending, onClick = actions.removeQuote)
        }
    }
    Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(
            draft,
            {
                draft = it
                actions.setQuestion(it)
            },
            enabled = !state.sending, isError = state.tooLong, maxLines = 5,
            placeholder = { Text("Ask about this article") },
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            modifier = Modifier.weight(1f).heightIn(min = 56.dp).testTag("question"),
        )
        if (busy) {
            TextButton(actions.stop, Modifier.heightIn(min = 56.dp)) { Text("Stop") }
        } else {
            FilledIconButton(actions.send, Modifier.size(56.dp), enabled = state.canSend) {
                Icon(PaperIcons.Send, "Send", Modifier.size(20.dp))
            }
        }
    }
    if (state.tooLong) {
        Text(
            "Use up to 4,000 characters for your question and 6,000 for the passage.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary,
        )
    }
}
