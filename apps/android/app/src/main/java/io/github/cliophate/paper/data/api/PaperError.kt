package io.github.cliophate.paper.data.api

sealed class PaperError(message: String) : Exception(message) {
    class InvalidServer : PaperError("Enter the full HTTPS address of your Paper server.")
    class InvalidResponse :
        PaperError("The server returned a response Paper could not read. Check the server address and version.")
    class InvalidCallback : PaperError("Paper could not verify the sign-in response. Start sign-in again.")
    class ExpiredRequest : PaperError("This sign-in request expired. Start sign-in again.")
    class IncompatibleServer :
        PaperError("This server needs Paper mobile API version 1 and device sign-in support if login is enabled.")
    class ExpiredSignIn : PaperError("Sign in to your Paper server to continue.")
    class Unreachable :
        PaperError("Paper could not reach your server. Check your connection and any VPN or tailnet you use.")
    class ConnectionNotTrusted : PaperError("Paper could not verify the server's HTTPS connection.")
    class Redirect : PaperError("The server redirected an API request. Check the server address and proxy settings.")
    class InvalidToken : PaperError("Paste the whole app token, without spaces.")
    class RejectedToken : PaperError("The server didn't accept this token. Create a Paper app token in Settings > Access.")
    class Storage : PaperError("Paper could not access secure storage. Unlock your device and try again.")
    class Server(val status: Int, val detail: String? = null) :
        PaperError(detail?.takeIf { it.isNotBlank() } ?: "The server returned HTTP $status.")

    /** The server refused the change itself. Sending it again won't help. */
    val isRejection: Boolean
        get() = this is Server && status in 400..499 && status !in listOf(408, 425, 429)
}

val Throwable.userMessage: String
    get() = message?.takeIf { it.isNotBlank() } ?: "Something went wrong."
