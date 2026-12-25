package io.github.cliophate.paper.ui.reader

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.ReportIssue

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReportSheet(article: Article, onSubmit: (ReportIssue, String) -> Unit, onDismiss: () -> Unit) {
    var issue by rememberSaveable { mutableStateOf(ReportIssue.defaultFor(article.summary.kind)) }
    var note by rememberSaveable { mutableStateOf("") }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).imePadding().padding(horizontal = 24.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Report a problem", style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
            Text(article.summary.headline, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Column(Modifier.selectableGroup()) {
                ReportIssue.entries.forEach { choice ->
                    Row(
                        Modifier.fillMaxWidth().selectable(choice == issue, role = Role.RadioButton) { issue = choice }
                            .heightIn(min = 48.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        RadioButton(choice == issue, null)
                        Text(choice.title)
                    }
                }
            }
            OutlinedTextField(
                note, { note = it.take(MAX_NOTE) }, label = { Text("Note") }, minLines = 3, modifier = Modifier.fillMaxWidth(),
            )
            Button(
                {
                    onSubmit(issue, note)
                    onDismiss()
                },
                Modifier.align(Alignment.End),
            ) { Text("Submit") }
        }
    }
}

private const val MAX_NOTE = 4_000
