package io.github.cliophate.paper.ui

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.cliophate.paper.AppContainer
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.ui.common.LocalFeedIcons
import io.github.cliophate.paper.ui.common.LocalThumbnails
import io.github.cliophate.paper.ui.common.openInBrowser
import io.github.cliophate.paper.ui.navigation.SessionRoot
import io.github.cliophate.paper.ui.settings.NO_LOGIN_NOTE
import io.github.cliophate.paper.ui.signin.SignInScreen
import io.github.cliophate.paper.ui.theme.LocalPaperPalette
import io.github.cliophate.paper.ui.theme.PaperTheme

/** A link another app shared with Paper. */
data class SharedLink(val url: String, val title: String?) {
    companion object {
        private val LINK = Regex("https?://\\S+", RegexOption.IGNORE_CASE)

        fun parse(text: String?, subject: String?): SharedLink? {
            val url = LINK.find(text ?: return null)?.value?.trimEnd('.', ',', ')', ']', '>', '"', '\'') ?: return null
            // Browsers send the page title as the subject. Others put it before the link.
            val title = subject?.trim()?.takeIf { it.isNotEmpty() }
                ?: text.substringBefore(url).trim().takeIf { it.isNotEmpty() && it.length <= 300 }
            return SharedLink(url, title)
        }
    }
}

@Composable
fun PaperRoot(container: AppContainer) {
    // Wait for the saved theme. Drawing earlier would flash the wrong one.
    val device = container.preferences.settings.collectAsStateWithLifecycle(null).value ?: return
    val state by container.sessions.state.collectAsStateWithLifecycle()
    val shared by container.shared.collectAsStateWithLifecycle()
    val sessions = container.sessions

    PaperTheme(device.appearance, device.dynamicColor) {
        CompositionLocalProvider(
            LocalFeedIcons provides container.icons, LocalThumbnails provides container.thumbnails,
        ) {
            when (val current = state) {
                SessionState.Restoring -> Unit
                is SessionState.SignedOut -> SignedOut(current, container)
                is SessionState.Active -> {
                    SessionRoot(
                        current.session, device, shared,
                        onSharedHandled = { container.shared.value = null },
                        onSignOut = { container.launch { sessions.signOut() } },
                    )
                    if (current.showNoLoginNote) {
                        AlertDialog(
                            onDismissRequest = sessions::dismissNoLoginNote,
                            title = { Text("No login required") },
                            text = { Text(NO_LOGIN_NOTE) },
                            confirmButton = { TextButton(sessions::dismissNoLoginNote) { Text("OK") } },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SignedOut(state: SessionState.SignedOut, container: AppContainer) {
    val context = LocalContext.current
    val palette = LocalPaperPalette.current
    val sessions = container.sessions
    var opened by rememberSaveable { mutableStateOf<String?>(null) }
    fun approve(url: String) {
        if (!context.openInBrowser(url, palette)) {
            container.launch { sessions.cancelSignIn("Install a browser to approve sign-in, or use an app token.") }
        }
    }
    LaunchedEffect(state.approvalUrl) {
        val url = state.approvalUrl
        // Rotating the device must not open a second tab.
        if (url != null && url != opened) {
            opened = url
            approve(url)
        }
    }
    SignInScreen(
        state = state,
        onConnect = { container.launch { sessions.signIn(it) } },
        onConnectWithToken = { address, token -> container.launch { sessions.signInWithToken(address, token) } },
        onOpenApproval = ::approve,
        onCancel = { container.launch { sessions.cancelSignIn() } },
        onReconnect = { container.launch { sessions.restore() } },
        onDisconnect = { container.launch { sessions.signOut() } },
    )
}
