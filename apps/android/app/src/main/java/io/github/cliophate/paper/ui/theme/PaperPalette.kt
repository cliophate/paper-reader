package io.github.cliophate.paper.ui.theme

import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb

/** Paper's colors, shared with the web and iPad readers. */
@Immutable
data class PaperPalette(
    val background: Color,
    val panel: Color,
    val panelStrong: Color,
    val soft: Color,
    val hover: Color,
    val selected: Color,
    val ink: Color,
    val muted: Color,
    val faint: Color,
    val line: Color,
    val signal: Color,
    val accent: Color,
    val accentInk: Color,
    val readerBackground: Color,
    val dark: Boolean,
) {
    /** True black, where a highlight needs an underline to stand out. */
    val black: Boolean get() = readerBackground == Color.Black
    val highlightFill: Color get() = Color(if (black) 0xFF5C4116 else if (dark) 0xFF4A3717 else 0xFFEDD182)
    val highlightInk: Color get() = Color(if (black) 0xFFFFF3D6 else if (dark) 0xFFF5EBD1 else 0xFF232019)
    val highlightRule: Color get() = if (black) Color(0xFFB88435) else highlightFill

    val scheme: ColorScheme
        get() = (if (dark) darkColorScheme() else lightColorScheme()).copy(
            primary = signal,
            onPrimary = if (dark) accentInk else panelStrong,
            primaryContainer = if (dark) Color(0xFF4A3717) else Color(0xFFFFDCC4),
            onPrimaryContainer = ink,
            inversePrimary = accent,
            secondary = muted,
            onSecondary = background,
            secondaryContainer = selected,
            onSecondaryContainer = ink,
            tertiary = READ,
            onTertiary = Color.White,
            tertiaryContainer = if (dark) Color(0xFF24382D) else Color(0xFFD3E6DB),
            onTertiaryContainer = ink,
            background = background,
            onBackground = ink,
            surface = panel,
            onSurface = ink,
            surfaceVariant = soft,
            onSurfaceVariant = muted,
            surfaceTint = Color.Transparent,
            surfaceBright = panelStrong,
            surfaceDim = background,
            surfaceContainerLowest = panel,
            surfaceContainerLow = panelStrong,
            surfaceContainer = if (dark) panelStrong else soft,
            surfaceContainerHigh = if (dark) hover else soft,
            surfaceContainerHighest = selected,
            inverseSurface = ink,
            inverseOnSurface = background,
            outline = faint,
            outlineVariant = line,
        )

    companion object {
        private val ACCENT = Color(0xFFFE852E)
        private val ACCENT_INK = Color(0xFF2D2D2D)
        private val READ = Color(0xFF3F6F55)

        val Light = PaperPalette(
            background = Color(0xFFF5F0EB), panel = Color(0xFFFAF5F0), panelStrong = Color(0xFFFFFAF5),
            soft = Color(0xFFF0EBE6), hover = Color(0xFFEEE8E2), selected = Color(0xFFEBE5DF),
            ink = Color(0xFF2D2D2D), muted = Color(0xFF616161), faint = Color(0xFF787878), line = Color(0xFFE1DCD7),
            signal = Color(0xFF9E4709), accent = ACCENT, accentInk = ACCENT_INK,
            readerBackground = Color(0xFFFFFAF5), dark = false,
        )

        val Dark = PaperPalette(
            background = Color(0xFF1C1C1C), panel = Color(0xFF181818), panelStrong = Color(0xFF202020),
            soft = Color(0xFF262626), hover = Color(0xFF282828), selected = Color(0xFF2A2A2A),
            ink = Color(0xFFF0F0EB), muted = Color(0xFFAAAAAA), faint = Color(0xFF858585), line = Color(0xFF262626),
            signal = ACCENT, accent = ACCENT, accentInk = ACCENT_INK,
            readerBackground = Color(0xFF202020), dark = true,
        )

        /** True black behind articles and lists, so OLED pixels stay off. */
        val Black = PaperPalette(
            background = Color.Black, panel = Color.Black, panelStrong = Color(0xFF161616),
            soft = Color(0xFF0E0E0E), hover = Color(0xFF191919), selected = Color(0xFF1A1A1A),
            ink = Color(0xFFF0F0EB), muted = Color(0xFFAAAAAA), faint = Color(0xFF858585), line = Color(0xFF1F1F1F),
            signal = ACCENT, accent = ACCENT, accentInk = ACCENT_INK,
            readerBackground = Color.Black, dark = true,
        )

        /** The reader follows Material You too, so an article never sits on another palette. */
        fun from(scheme: ColorScheme, dark: Boolean, black: Boolean) = PaperPalette(
            background = if (black) Color.Black else scheme.background,
            panel = if (black) Color.Black else scheme.surface,
            panelStrong = if (black) Color(0xFF161616) else scheme.surfaceContainerLow,
            soft = scheme.surfaceContainer, hover = scheme.surfaceContainerHigh, selected = scheme.secondaryContainer,
            ink = scheme.onSurface, muted = scheme.onSurfaceVariant, faint = scheme.outline,
            line = scheme.outlineVariant, signal = scheme.primary, accent = scheme.primary, accentInk = scheme.onPrimary,
            readerBackground = if (black) Color.Black else scheme.surface, dark = dark,
        )
    }
}

val Color.hex: String get() = "#%06x".format(toArgb() and 0xFFFFFF)

val LocalPaperPalette = staticCompositionLocalOf { PaperPalette.Light }
