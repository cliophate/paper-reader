package io.github.cliophate.paper.ui.settings

import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.BuildConfig
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.data.sync.ReadingSettingsState
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.library.ActionIcon
import io.github.cliophate.paper.ui.reader.DynamicColorSwitch
import io.github.cliophate.paper.ui.reader.ThemePicker
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import io.github.cliophate.paper.ui.theme.supportsDynamicColor
import java.text.NumberFormat

const val NO_LOGIN_NOTE = "This server has no login. Anyone who can reach it can read and change your library."

class SettingsActions(
    val back: () -> Unit,
    val setAppearance: (Appearance) -> Unit,
    val setDynamicColor: (Boolean) -> Unit,
    val setAutoMarkRead: (Boolean) -> Unit,
    val setCap: (Int) -> Unit,
    val syncNow: () -> Unit,
    val retryEdits: () -> Unit,
    val clearOffline: () -> Unit,
    val signOut: () -> Unit,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    host: String,
    tokenless: Boolean,
    serverVersion: String?,
    device: DeviceSettings,
    reading: ReadingSettingsState,
    status: LibraryStatus,
    actions: SettingsActions,
    pendingHighlights: Int = 0,
) {
    val scroll = TopAppBarDefaults.pinnedScrollBehavior()
    val palette = LocalPaperPalette.current
    Scaffold(
        Modifier.nestedScroll(scroll.nestedScrollConnection),
        topBar = {
            TopAppBar(
                title = { Text("Settings", Modifier.semantics { heading() }) },
                navigationIcon = { ActionIcon(PaperIcons.Back, "Back", onClick = actions.back) },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = palette.background, scrolledContainerColor = palette.soft,
                ),
                scrollBehavior = scroll,
            )
        },
    ) { padding ->
        Box(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(padding),
            contentAlignment = Alignment.TopCenter,
        ) {
            Column(
                Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                ThemePicker(device.appearance, actions.setAppearance)
                if (supportsDynamicColor) DynamicColorSwitch(device.dynamicColor, actions.setDynamicColor)
                HorizontalDivider()
                ReadingSection(reading, status.online, actions)
                HorizontalDivider()
                OfflineSection(device, status, actions)
                HorizontalDivider()
                ServerSection(host, tokenless, serverVersion, status.pendingCount + pendingHighlights, actions)
            }
        }
    }
}

@Composable
private fun SectionTitle(title: String) = Text(
    title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() },
)

@Composable
private fun Detail(text: String) = Text(
    text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
)

@Composable
private fun Problem(text: String) = Text(
    text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary,
)

@Composable
private fun Value(title: String, value: String) = Row(
    Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
    horizontalArrangement = Arrangement.spacedBy(16.dp),
) {
    Text(title, Modifier.weight(1f))
    Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun ReadingSection(reading: ReadingSettingsState, online: Boolean, actions: SettingsActions) {
    SectionTitle("Reading")
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("auto-mark-read")
            .toggleable(reading.autoMarkRead, enabled = online, role = Role.Switch, onValueChange = actions.setAutoMarkRead),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text("Mark read automatically", style = MaterialTheme.typography.bodyLarge)
            Detail(
                if (online) "Opening an article marks it read. This syncs across your devices."
                else "Connect to change shared reading settings.",
            )
        }
        Switch(reading.autoMarkRead, null, enabled = online)
    }
    reading.issue?.let { Problem(it) }
}

@Composable
private fun OfflineSection(device: DeviceSettings, status: LibraryStatus, actions: SettingsActions) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    val number = NumberFormat.getIntegerInstance()
    SectionTitle("Offline reading")
    if (status.supported == false) {
        Detail("This server version doesn't support offline reading.")
    } else {
        Value("Downloaded articles", number.format(status.usage.articles))
        Value("Article storage", Formatter.formatFileSize(LocalContext.current, status.usage.bytes))
        status.lastSynced?.let { Value("Last synced", DateUtils.getRelativeTimeSpanString(it).toString()) }
        Text("Article limit")
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            OfflineStore.CAPS.forEachIndexed { index, cap ->
                SegmentedButton(
                    selected = device.articleCap == cap,
                    onClick = { actions.setCap(cap) },
                    shape = SegmentedButtonDefaults.itemShape(index, OfflineStore.CAPS.size),
                    label = { Text(number.format(cap)) },
                )
            }
        }
        Detail("Paper downloads stars first, then the newest unread articles.")
    }
    if (status.pendingCount > 0) Value("Pending changes", number.format(status.pendingCount))
    status.queueIssue?.let {
        Problem(it)
        TextButton(actions.retryEdits) { Text("Retry pending changes") }
    }
    status.issue?.let { Problem(it) }
    if (status.syncing) LinearProgressIndicator(Modifier.fillMaxWidth())
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedButton(actions.syncNow, enabled = !status.syncing && status.networkAvailable) {
            Text(if (status.syncing) "Syncing" else "Sync now")
        }
        OutlinedButton({ confirming = true }, enabled = status.hasLocalLists || status.usage.articles > 0) {
            Text("Clear offline data")
        }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("Clear offline data?") },
            text = { Text("This removes downloaded articles and cached lists. Pending changes stay queued.") },
            confirmButton = {
                TextButton({
                    confirming = false
                    actions.clearOffline()
                }) { Text("Clear") }
            },
            dismissButton = { TextButton({ confirming = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun ServerSection(
    host: String, tokenless: Boolean, version: String?, lost: Int, actions: SettingsActions,
) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    val action = if (tokenless) "Disconnect" else "Sign out"
    SectionTitle("Server")
    Value("Address", host)
    version?.let { Value("Server version", it) }
    Value("App version", BuildConfig.VERSION_NAME)
    if (tokenless) Detail(NO_LOGIN_NOTE)
    OutlinedButton({ confirming = true }) { Text(action) }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text("$action?") },
            text = {
                Text(
                    "This removes downloaded articles from this device." +
                        if (lost > 0) " $lost change${if (lost == 1) "" else "s"} that didn't reach the server will be lost." else "",
                )
            },
            confirmButton = { TextButton(actions.signOut) { Text(action) } },
            dismissButton = { TextButton({ confirming = false }) { Text("Cancel") } },
        )
    }
}
