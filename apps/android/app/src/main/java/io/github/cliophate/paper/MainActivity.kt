package io.github.cliophate.paper

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import io.github.cliophate.paper.data.auth.DeviceSignIn
import io.github.cliophate.paper.ui.PaperRoot
import io.github.cliophate.paper.ui.SharedLink

class MainActivity : ComponentActivity() {
    private val container get() = (application as PaperApplication).container

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // Android redelivers the launch intent after rotation and from Recents. Handle it once.
        val replayed = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !replayed) handle(intent)
        setContent { PaperRoot(container) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent) {
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.dataString?.takeIf(DeviceSignIn::isCallback)?.let { callback ->
                container.launch { container.sessions.handleCallback(callback) }
            }
            Intent.ACTION_SEND -> SharedLink.parse(
                intent.getStringExtra(Intent.EXTRA_TEXT), intent.getStringExtra(Intent.EXTRA_SUBJECT),
            )?.let { container.shared.value = it }
        }
    }
}
