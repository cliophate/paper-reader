package io.github.cliophate.paper.ui.common

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.local.ImageCache
import io.github.cliophate.paper.ui.theme.LocalPaperPalette

/** Null in previews and tests, which then show monograms. */
val LocalFeedIcons = staticCompositionLocalOf<ImageCache?> { null }

/** Images for the article list, apart from the icons so they can't push those out. */
val LocalThumbnails = staticCompositionLocalOf<ImageCache?> { null }

fun monogram(title: String): String {
    val name = title.trim().removePrefix("@")
    if (name.isEmpty()) return "•"
    return name.substring(0, name.offsetByCodePoints(0, 1)).uppercase()
}

/** A feed's icon, or its first letter while there isn't one. The name beside it says the rest. */
@Composable
fun FeedMark(title: String, iconUrl: String?, modifier: Modifier = Modifier, size: Dp = 20.dp) {
    val icons = LocalFeedIcons.current
    val image by produceState<Bitmap?>(iconUrl?.let { icons?.cached(it) }, iconUrl, icons) {
        value = iconUrl?.let { icons?.load(it) }
    }
    val palette = LocalPaperPalette.current
    val shape = RoundedCornerShape(size * 0.28f)
    Box(
        modifier.size(size).clip(shape).background(palette.soft).border(1.dp, palette.line, shape).clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        image?.let { Image(it.asImageBitmap(), null, Modifier.size(size).padding(size * 0.14f)) } ?: Text(
            monogram(title),
            color = palette.muted,
            fontWeight = FontWeight.Bold,
            // The box doesn't grow with the system font size, so neither does the letter.
            fontSize = with(LocalDensity.current) { (size * 0.52f).toSp() },
            lineHeight = with(LocalDensity.current) { size.toSp() },
        )
    }
}
