package io.github.cliophate.paper.data.auth

import io.github.cliophate.paper.data.api.PaperError
import java.net.URI
import java.net.URISyntaxException
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/** PKCE for Paper's browser approval flow. */
object DeviceSignIn {
    const val SCHEME = "io.github.cliophate.paper"
    const val REDIRECT_URI = "$SCHEME://signin/callback"

    private val CODE = Regex("[A-Za-z0-9_-]{43}")
    private val random = SecureRandom()

    fun randomString(): String = base64Url(ByteArray(32).also(random::nextBytes))

    fun challenge(verifier: String): String =
        base64Url(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))

    /** Any app can open this link, so everything about it has to match the request Paper started. */
    fun code(callback: String, state: String): String {
        val uri = try {
            URI(callback)
        } catch (_: URISyntaxException) {
            throw PaperError.InvalidCallback()
        }
        if (uri.scheme != SCHEME || uri.rawAuthority != "signin" || uri.rawPath != "/callback" || uri.rawFragment != null) {
            throw PaperError.InvalidCallback()
        }
        val items = uri.rawQuery?.split('&').orEmpty().map { item ->
            decode(item.substringBefore('=')) to decode(item.substringAfter('=', ""))
        }
        val states = items.filter { it.first == "state" }
        val codes = items.filter { it.first == "code" }
        val code = codes.singleOrNull()?.second
        if (states.singleOrNull()?.second?.let { sameText(it, state) } != true || code == null || !CODE.matches(code)) {
            throw PaperError.InvalidCallback()
        }
        return code
    }

    fun isCallback(uri: String?): Boolean = uri?.startsWith("$SCHEME:") == true

    private fun sameText(a: String, b: String) = MessageDigest.isEqual(a.toByteArray(), b.toByteArray())

    private fun decode(value: String): String = try {
        URLDecoder.decode(value, "UTF-8")
    } catch (_: IllegalArgumentException) {
        throw PaperError.InvalidCallback()
    }

    private fun base64Url(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
}
