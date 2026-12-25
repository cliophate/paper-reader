package io.github.cliophate.paper.ui.common

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.ui.graphics.toArgb
import androidx.core.net.toUri
import io.github.cliophate.paper.ui.theme.PaperPalette

/** Opens a page in a Custom Tab, or in any browser when none supports them. */
fun Context.openInBrowser(url: String, palette: PaperPalette): Boolean {
    val uri = url.toUri()
    return try {
        if (CustomTabsClient.getPackageName(this, null) == null) {
            startActivity(Intent(Intent.ACTION_VIEW, uri))
        } else {
            CustomTabsIntent.Builder()
                .setShowTitle(true)
                .setColorScheme(
                    if (palette.dark) CustomTabsIntent.COLOR_SCHEME_DARK else CustomTabsIntent.COLOR_SCHEME_LIGHT,
                )
                .setDefaultColorSchemeParams(
                    CustomTabColorSchemeParams.Builder().setToolbarColor(palette.panel.toArgb()).build(),
                )
                .build()
                .launchUrl(this, uri)
        }
        true
    } catch (_: ActivityNotFoundException) {
        false
    }
}

fun Context.composeEmail(link: String): Boolean = try {
    startActivity(Intent(Intent.ACTION_SENDTO, link.toUri()))
    true
} catch (_: ActivityNotFoundException) {
    false
}

fun Context.shareLink(url: String, title: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, url)
        .putExtra(Intent.EXTRA_SUBJECT, title)
        .putExtra(Intent.EXTRA_TITLE, title)
    startActivity(Intent.createChooser(send, null))
}
