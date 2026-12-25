package io.github.cliophate.paper.data.api

import io.github.cliophate.paper.BuildConfig
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** The origin of a Paper server. It never holds credentials, a path, a query or a fragment. */
class PaperServer private constructor(val url: HttpUrl) {
    val address: String get() = url.toString()
    val host: String get() = url.host

    /** Resolves the approval page the server returned. It must stay on this origin. */
    fun authorizationUrl(relative: String): HttpUrl {
        if (!AUTHORIZE.matches(relative)) throw PaperError.InvalidResponse()
        val resolved = url.resolve(relative) ?: throw PaperError.InvalidResponse()
        if (!isSameOrigin(resolved) || resolved.encodedPath != "/authorize") throw PaperError.InvalidResponse()
        return resolved
    }

    /** [path] is already percent-encoded, so an escaped slash in an ID stays inside its segment. */
    fun endpoint(path: String, query: List<Pair<String, String>> = emptyList()): HttpUrl =
        url.newBuilder().encodedPath(path).apply {
            query.forEach { (name, value) -> addQueryParameter(name, value) }
        }.build()

    /** Feed icons can live on another host. Loopback development servers may use HTTP. */
    fun iconUrl(value: String?): HttpUrl? {
        if (value.isNullOrBlank()) return null
        val icon = url.resolve(value)?.withoutCredentials() ?: return null
        return icon.takeIf { it.isHttps || (!url.isHttps && isSameOrigin(it)) }
    }

    fun isSameOrigin(other: HttpUrl): Boolean =
        other.scheme == url.scheme && other.host == url.host && other.port == url.port

    companion object {
        private val ORIGIN = Regex("(?i)(https?)://([^/?#@\\\\\\s]+)/?")
        private val AUTHORIZE = Regex("/?authorize(\\?[^#\\s\\\\]*)?")
        private val LOOPBACK = setOf("localhost", "127.0.0.1")

        fun parse(address: String, allowLoopbackHttp: Boolean = BuildConfig.DEBUG): PaperServer {
            val match = ORIGIN.matchEntire(address.trim()) ?: throw PaperError.InvalidServer()
            val url = address.trim().toHttpUrlOrNull() ?: throw PaperError.InvalidServer()
            val secure = match.groupValues[1].equals("https", ignoreCase = true)
            if (!secure && !(allowLoopbackHttp && url.host in LOOPBACK)) throw PaperError.InvalidServer()
            return PaperServer(url)
        }
    }
}

private fun HttpUrl.withoutCredentials(): HttpUrl? = takeIf { it.username.isEmpty() && it.password.isEmpty() }

/** An HTTP or HTTPS link that carries no credentials, or null. */
fun readerLink(value: String?, base: String? = null): HttpUrl? {
    val text = value?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    val url = text.toHttpUrlOrNull() ?: base?.toHttpUrlOrNull()?.resolve(text)
    return url?.withoutCredentials()
}
