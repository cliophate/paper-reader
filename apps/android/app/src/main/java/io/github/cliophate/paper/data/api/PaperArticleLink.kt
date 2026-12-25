package io.github.cliophate.paper.data.api

/** A link to an article on this Paper server, in any of the reader's URL forms. */
sealed interface PaperArticleLink {
    data class ById(val id: String) : PaperArticleLink
    data class ByNumber(val number: Long) : PaperArticleLink

    companion object {
        fun parse(value: String, server: PaperServer): PaperArticleLink? {
            val link = readerLink(value) ?: return null
            if (!server.isSameOrigin(link)) return null
            if (link.encodedPath == "/") {
                return link.queryParameter("entry")?.takeIf { it.isNotEmpty() }?.let(::ById)
            }
            val parts = link.pathSegments.filter { it.isNotEmpty() }
            if (parts.size < 2 || parts[parts.size - 2] != "a") return null
            val number = parts.last().toLongOrNull()?.takeIf { it > 0 } ?: return null
            val valid = when (parts.first()) {
                "a" -> parts.size == 2
                "starred", "recent", "offline" -> parts.size == 3
                "collection", "view", "label" -> parts.size == 4
                "feed", "folder" -> parts.size == 4 || parts.size == 5
                else -> false
            }
            return if (valid) ByNumber(number) else null
        }
    }
}
