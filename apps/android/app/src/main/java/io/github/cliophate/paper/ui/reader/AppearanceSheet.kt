package io.github.cliophate.paper.ui.reader

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.api.ReaderColumn
import io.github.cliophate.paper.data.api.ReaderFont
import io.github.cliophate.paper.data.api.ReadingPreferences
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.data.sync.ReadingSettingsState
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import io.github.cliophate.paper.ui.theme.PaperPalette
import io.github.cliophate.paper.ui.theme.supportsDynamicColor

class AppearanceActions(
    val setAppearance: (Appearance) -> Unit,
    val setDynamicColor: (Boolean) -> Unit,
    val setTextSize: (Int) -> Unit,
    val setLineHeight: (Int) -> Unit,
    val setColumn: (ReaderColumn) -> Unit,
    val setFont: (ReaderFont) -> Unit,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppearanceSheet(
    device: DeviceSettings, reading: ReadingSettingsState, actions: AppearanceActions, onDismiss: () -> Unit,
) = ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState()) {
    AppearanceControls(
        device, reading, actions,
        Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 24.dp),
    )
}

@Composable
fun AppearanceControls(
    device: DeviceSettings, reading: ReadingSettingsState, actions: AppearanceActions, modifier: Modifier = Modifier,
) = Column(modifier, verticalArrangement = Arrangement.spacedBy(16.dp)) {
    ThemePicker(device.appearance, actions.setAppearance)
    if (supportsDynamicColor) DynamicColorSwitch(device.dynamicColor, actions.setDynamicColor)
    HorizontalDivider()

    Heading("Column width")
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        ReaderColumn.entries.forEachIndexed { index, column ->
            SegmentedButton(
                selected = reading.column == column,
                onClick = { actions.setColumn(column) },
                shape = SegmentedButtonDefaults.itemShape(index, ReaderColumn.entries.size),
                icon = {},
                label = { Text(if (column == ReaderColumn.ExtraLarge) "XL" else column.title, maxLines = 1) },
                modifier = if (column == ReaderColumn.ExtraLarge) Modifier.semantics { contentDescription = column.title } else Modifier,
            )
        }
    }
    Column {
        Stepper("Text size", device.textSize.toString(), device.textSize, DeviceSettings.TEXT_SIZES, actions.setTextSize)
        Stepper(
            "Line spacing", ReadingPreferences.lineHeight(reading.lineHeight), reading.lineHeight,
            ReadingPreferences.LINE_HEIGHTS, actions.setLineHeight,
        )
    }

    Row(Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        FontColumn("Serif", ReaderFont.entries.filter { it.serif }, reading.font, actions.setFont, Modifier.weight(1f))
        FontColumn("Sans serif", ReaderFont.entries.filter { !it.serif }, reading.font, actions.setFont, Modifier.weight(1f))
    }

    Text(
        "Theme and size stay on this device. Other settings sync.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    reading.issue?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodySmall) }
}

@Composable
private fun Heading(text: String) = Text(
    text, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
    modifier = Modifier.semantics { heading() },
)

@Composable
fun ThemePicker(current: Appearance, onSelect: (Appearance) -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
    val palette = LocalPaperPalette.current
    val systemDark = isSystemInDarkTheme()
    Heading("Theme")
    Row(Modifier.fillMaxWidth().selectableGroup()) {
        Appearance.entries.forEach { choice ->
            val selected = choice == current
            val swatch = when (choice) {
                Appearance.Light -> PaperPalette.Light
                Appearance.Dark -> PaperPalette.Dark
                Appearance.Black -> PaperPalette.Black
                Appearance.System -> if (systemDark) PaperPalette.Dark else PaperPalette.Light
            }
            Column(
                Modifier.weight(1f).clip(MaterialTheme.shapes.medium)
                    .selectable(selected, role = Role.RadioButton) { onSelect(choice) }.padding(vertical = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                val ring = if (selected) BorderStroke(2.dp, palette.accent) else BorderStroke(1.dp, palette.line)
                Box(Modifier.size(48.dp).border(ring, CircleShape).padding(5.dp).clip(CircleShape)) {
                    Row(Modifier.background(swatch.readerBackground)) {
                        Box(Modifier.weight(1f).fillMaxHeight())
                        if (choice == Appearance.System) {
                            val other = if (systemDark) PaperPalette.Light else PaperPalette.Dark
                            Box(Modifier.weight(1f).fillMaxHeight().background(other.readerBackground))
                        }
                    }
                }
                Text(
                    choice.title, style = MaterialTheme.typography.labelMedium,
                    color = if (selected) palette.ink else palette.muted,
                )
            }
        }
    }
}

@Composable
fun DynamicColorSwitch(checked: Boolean, onChange: (Boolean) -> Unit) = Row(
    Modifier.fillMaxWidth().toggleable(checked, role = Role.Switch, onValueChange = onChange).heightIn(min = 56.dp),
    verticalAlignment = Alignment.CenterVertically,
    horizontalArrangement = Arrangement.spacedBy(16.dp),
) {
    Column(Modifier.weight(1f)) {
        Text("Dynamic color", style = MaterialTheme.typography.bodyLarge)
        Text(
            "Use colors from your wallpaper", style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    Switch(checked, null)
}

@Composable
private fun Stepper(title: String, value: String, current: Int, range: IntRange, onChange: (Int) -> Unit) = Row(
    Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
) {
    Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
    IconButton({ onChange(current - 1) }, enabled = current > range.first) {
        Text("−", style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { contentDescription = "Decrease $title" })
    }
    Text(value, style = MaterialTheme.typography.bodyLarge)
    IconButton({ onChange(current + 1) }, enabled = current < range.last) {
        Icon(PaperIcons.Plus, "Increase $title", Modifier.size(20.dp))
    }
}

@Composable
private fun FontColumn(
    title: String, fonts: List<ReaderFont>, current: ReaderFont, onSelect: (ReaderFont) -> Unit, modifier: Modifier,
) = Column(modifier) {
    Heading(title)
    val assets = LocalContext.current.assets
    fonts.forEach { font ->
        // Each preview file holds only the letters of its own name.
        val family = remember(font) { FontFamily(Font("previews/PaperFontPreview-${font.preview}", assets)) }
        val name = if (font == ReaderFont.Atkinson) "Atkinson" else font.title
        Box(
            Modifier.fillMaxWidth().clip(MaterialTheme.shapes.small)
                .selectable(font == current, role = Role.RadioButton) { onSelect(font) }
                .heightIn(min = 48.dp).padding(vertical = 8.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            Text(
                name, fontFamily = family, maxLines = 1, overflow = TextOverflow.Ellipsis,
                color = if (font == current) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.clearAndSetSemantics { contentDescription = font.title },
            )
        }
    }
}
