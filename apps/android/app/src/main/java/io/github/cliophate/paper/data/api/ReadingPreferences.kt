package io.github.cliophate.paper.data.api

import kotlinx.serialization.Serializable

enum class ReaderFont(val value: String, val title: String, val serif: Boolean, val preview: String) {
    Literata("literata", "Literata", true, "literata.ttf"),
    Newsreader("newsreader", "Newsreader", true, "newsreader.ttf"),
    SourceSerif("source-serif-4", "Source Serif 4", true, "source-serif-4.ttf"),
    Alegreya("alegreya", "Alegreya", true, "alegreya.ttf"),
    Inter("inter", "Inter", false, "inter.otf"),
    Atkinson("atkinson", "Atkinson Hyperlegible Next", false, "atkinson-hyperlegible-next.ttf"),
    SourceSans("source", "Source Sans 3", false, "source-sans-3.ttf"),
    OpenDyslexic("opendyslexic", "OpenDyslexic", false, "Accessible.otf");

    val cssFamily: String
        get() = when (this) {
            SourceSans, OpenDyslexic -> "'$title', system-ui, sans-serif"
            else -> "'$title Variable', ${if (serif) "Georgia, serif" else "system-ui, sans-serif"}"
        }

    /** These two draw small at a given size. */
    val sizeAdjustment: Int get() = if (this == Newsreader || this == Alegreya) 1 else 0

    companion object {
        fun of(value: String?) = entries.firstOrNull { it.value == value }
    }
}

enum class ReaderColumn(val value: String, val title: String, val percent: Int, val pixels: Int) {
    Small("small", "Small", 76, 600),
    Medium("medium", "Medium", 84, 680),
    Large("large", "Large", 92, 760),
    ExtraLarge("extra-large", "Extra large", 100, 880);

    companion object {
        fun of(value: String?) = entries.firstOrNull { it.value == value }
    }
}

enum class FullTextMode(val value: String, val title: String) {
    Auto("auto", "Auto"), Always("always", "Always"), Never("never", "Never automatically");

    fun shouldFetch(learned: Boolean) = this == Always || (this == Auto && learned)

    companion object {
        fun of(value: String?) = entries.firstOrNull { it.value == value }
    }
}

const val MARK_READ_AUTOMATIC = "automatic"
const val MARK_READ_MANUAL = "manual"

sealed class ReadingKey(val name: String, val legacy: String = name) {
    data object Font : ReadingKey("font")
    data object LineHeight : ReadingKey("lineHeight", "spacing")
    data object ColumnWidth : ReadingKey("columnWidth", "width")
    data object MarkRead : ReadingKey("markRead")
    data class FullText(val feedId: String) : ReadingKey("fullText:$feedId")
}

@Serializable
data class ReadingPreferences(
    val storeId: String? = null,
    val revision: Int = 0,
    val generation: Int = 0,
    val values: Map<String, Setting> = emptyMap(),
    val appliedTokens: Map<String, String>? = null,
) {
    @Serializable
    data class Setting(val value: String, val revision: Int, val token: String)

    fun setting(key: ReadingKey): Setting? = values[key.name] ?: values[key.legacy]
    fun token(key: ReadingKey): String = setting(key)?.token ?: "none"

    fun value(key: ReadingKey): String {
        val stored = setting(key)?.value
        return when (key) {
            ReadingKey.Font -> (ReaderFont.of(stored) ?: ReaderFont.Literata).value
            ReadingKey.MarkRead -> if (stored == MARK_READ_MANUAL) MARK_READ_MANUAL else MARK_READ_AUTOMATIC
            is ReadingKey.FullText -> (FullTextMode.of(stored) ?: FullTextMode.Auto).value
            ReadingKey.LineHeight -> when (stored) {
                "compact" -> "1.5"
                "spacious" -> "1.9"
                else -> LINE_HEIGHTS.map(::lineHeight).firstOrNull { it == stored } ?: "1.7"
            }
            ReadingKey.ColumnWidth -> when (stored) {
                "narrow" -> ReaderColumn.Medium.value
                "wide" -> ReaderColumn.ExtraLarge.value
                else -> (ReaderColumn.of(stored) ?: ReaderColumn.Large).value
            }
        }
    }

    companion object {
        /** Tenths, so 17 is a line height of 1.7. */
        val LINE_HEIGHTS = 12..22
        fun lineHeight(tenths: Int) = "${tenths / 10}.${tenths % 10}"
    }
}

@Serializable
data class ReadingPreferenceWrite(
    val storeId: String?,
    val knownRevision: Int,
    val generation: Int,
    val device: String,
    val writer: String,
    val sequence: Int,
    val base: Map<String, String>,
    val values: Map<String, String>,
    val action: String = "edit",
)

class ReadingPreferenceConflict(
    message: String,
    val code: String?,
    val snapshot: ReadingPreferences?,
) : Exception(message)
