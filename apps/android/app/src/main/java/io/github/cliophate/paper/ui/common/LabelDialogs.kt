package io.github.cliophate.paper.ui.common

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.ArticleLabel
import io.github.cliophate.paper.data.api.LabelManagement
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.userMessage
import kotlinx.coroutines.launch

/** Creates or renames a label. It stays open with the reason when the server refuses. */
@Composable
fun LabelNameDialog(title: String, initial: String, onSave: suspend (String) -> Unit, onDismiss: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(initial) }
    var issue by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val save = {
        if (!busy && name.isNotBlank()) {
            busy = true
            issue = null
            scope.launch {
                try {
                    onSave(name)
                    onDismiss()
                } catch (error: PaperError) {
                    issue = error.userMessage
                } finally {
                    busy = false
                }
            }
        }
    }
    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(title) },
        text = {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it.take(LabelManagement.MAX_TITLE) },
                enabled = !busy,
                singleLine = true,
                label = { Text("Label name") },
                isError = issue != null,
                supportingText = issue?.let { { Text(it) } },
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { save() }),
            )
        },
        confirmButton = { TextButton({ save() }, enabled = !busy && name.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onDismiss, enabled = !busy) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ArticleLabelsSheet(
    assigned: List<ArticleLabel>,
    labels: List<PaperLabel>,
    onEdit: suspend (suspend PaperApi.() -> List<ArticleLabel>) -> Unit,
    entryId: String,
    onDismiss: () -> Unit,
) {
    var name by rememberSaveable { mutableStateOf("") }
    var issue by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun edit(change: suspend PaperApi.() -> List<ArticleLabel>) {
        if (busy) return
        busy = true
        issue = null
        scope.launch {
            try {
                onEdit(change)
                name = ""
            } catch (error: PaperError) {
                issue = error.userMessage
            } finally {
                busy = false
            }
        }
    }
    val add = {
        val title = name.trim()
        if (title.isNotEmpty()) edit { attachNewLabel(entryId, title) }
    }

    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).imePadding().padding(horizontal = 24.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Labels", style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
                if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                assigned.forEach { label ->
                    FilterChip(
                        selected = true,
                        // Older servers omit the ID, and a label without one can't be removed.
                        enabled = !busy && label.id != null,
                        onClick = { label.id?.let { id -> edit { detachLabel(entryId, id) } } },
                        label = { Text(label.title) },
                        leadingIcon = { Icon(PaperIcons.Check, null, Modifier.size(16.dp)) },
                    )
                }
                LabelManagement.available(labels, assigned).forEach { label ->
                    FilterChip(
                        selected = false, enabled = !busy,
                        onClick = { edit { attachLabel(entryId, label.id) } },
                        label = { Text(label.title) },
                    )
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(LabelManagement.MAX_TITLE) },
                    enabled = !busy,
                    singleLine = true,
                    label = { Text("New label") },
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { add() }),
                    modifier = Modifier.weight(1f),
                )
                TextButton({ add() }, enabled = !busy && name.isNotBlank()) { Text("Add") }
            }
            issue?.let { Text(it, color = MaterialTheme.colorScheme.primary, modifier = Modifier.fillMaxWidth()) }
        }
    }
}
