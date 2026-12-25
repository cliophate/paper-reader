package io.github.cliophate.paper.data.api

object LabelManagement {
    const val MAX_TITLE = 120

    /** Entry IDs can contain slashes and colons. Encode everything outside the unreserved set. */
    fun entryPathSegment(id: String): String = buildString {
        for (byte in id.toByteArray()) {
            val char = byte.toInt().toChar()
            if (byte > 0 && (char.isLetterOrDigit() || char in "-._~")) append(char)
            else append("%%%02X".format(byte.toInt() and 0xff))
        }
    }

    fun available(labels: List<PaperLabel>, assigned: List<ArticleLabel>): List<PaperLabel> {
        val ids = assigned.mapNotNull { it.id }.toSet()
        val unindexed = assigned.filter { it.id == null }.map { it.title.lowercase() }.toSet()
        return labels.filter { it.id !in ids && it.title.lowercase() !in unindexed }
    }
}
