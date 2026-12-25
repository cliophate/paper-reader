package io.github.cliophate.paper.ui.theme

import android.os.Build
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.LocalActivity
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import io.github.cliophate.paper.data.local.Appearance

val supportsDynamicColor: Boolean get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

@Composable
fun PaperTheme(appearance: Appearance, dynamicColor: Boolean, content: @Composable () -> Unit) {
    val dark = when (appearance) {
        Appearance.System -> isSystemInDarkTheme()
        Appearance.Light -> false
        Appearance.Dark, Appearance.Black -> true
    }
    val black = appearance == Appearance.Black
    val context = LocalContext.current
    val (palette, scheme) = remember(dark, black, dynamicColor, context) {
        if (dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val base = if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
            val scheme = if (black) base.copy(background = Color.Black, surface = Color.Black) else base
            PaperPalette.from(scheme, dark, black) to scheme
        } else {
            val palette = if (black) PaperPalette.Black else if (dark) PaperPalette.Dark else PaperPalette.Light
            palette to palette.scheme
        }
    }

    // Paper's own theme can differ from the system's, so the bar icons follow Paper.
    val activity = LocalActivity.current as? ComponentActivity
    DisposableEffect(activity, dark) {
        val clear = Color.Transparent.toArgb()
        val style = SystemBarStyle.auto(clear, clear) { dark }
        activity?.enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
        onDispose {}
    }

    CompositionLocalProvider(LocalPaperPalette provides palette) {
        MaterialTheme(colorScheme = scheme, content = content)
    }
}
