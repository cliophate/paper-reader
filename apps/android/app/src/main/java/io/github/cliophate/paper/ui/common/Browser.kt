package io.github.cliophate.paper.ui.common

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.ui.graphics.toArgb
import androidx.core.content.FileProvider
import androidx.core.net.toUri
import io.github.cliophate.paper.ui.theme.PaperPalette
import java.io.File
import java.io.IOException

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

fun Context.copyLink(url: String) {
    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Link", url))
}

fun Context.copyText(text: String) {
    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Passage", text))
}

private fun exports(context: Context) = File(context.cacheDir, "exports")

/** Shares highlights as a Markdown file. Text goes along for apps that don't take files. */
fun Context.shareMarkdown(text: String): Boolean {
    val file = File(exports(this).apply { mkdirs() }, "paper-highlights.md")
    try {
        file.writeText(text)
    } catch (_: IOException) {
        return false
    }
    val uri = FileProvider.getUriForFile(this, "$packageName.exports", file)
    val send = Intent(Intent.ACTION_SEND).setType("text/markdown")
        .putExtra(Intent.EXTRA_STREAM, uri)
        .putExtra(Intent.EXTRA_TITLE, file.name)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri(file.name, uri)
    // Android refuses an intent of about a megabyte.
    if (text.length <= 100_000) send.putExtra(Intent.EXTRA_TEXT, text)
    startActivity(Intent.createChooser(send, null))
    return true
}

fun clearExports(context: Context) {
    exports(context).listFiles()?.forEach { it.delete() }
}
