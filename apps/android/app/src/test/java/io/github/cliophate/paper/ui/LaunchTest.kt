package io.github.cliophate.paper.ui

import android.content.Intent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.core.app.ActivityScenario
import io.github.cliophate.paper.MainActivity
import io.github.cliophate.paper.PaperApplication
import io.github.cliophate.paper.context
import io.github.cliophate.paper.data.auth.DeviceSignIn
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Starts the real application and activity from the merged manifest. */
@RunWith(RobolectricTestRunner::class)
@Config(application = PaperApplication::class, qualifiers = "w411dp-h891dp")
class LaunchTest {
    @get:Rule val compose = createEmptyComposeRule()

    private fun waitForSignIn() = compose.waitUntil(10_000) {
        compose.onAllNodes(hasText("Server address")).fetchSemanticsNodes().isNotEmpty()
    }

    @Test fun `a first launch asks for a server`() {
        ActivityScenario.launch(MainActivity::class.java).use {
            waitForSignIn()
            compose.onNodeWithText("Connect").assertIsDisplayed()
        }
    }

    @Test fun `the manifest routes the callback and shared text to the activity`() {
        fun handler(intent: Intent) = context.packageManager.queryIntentActivities(intent.setPackage(context.packageName), 0)
            .map { it.activityInfo.name }
        val main = listOf(MainActivity::class.java.name)
        fun view(uri: String) = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(uri)).addCategory(Intent.CATEGORY_BROWSABLE)
        assertEquals(main, handler(view("${DeviceSignIn.REDIRECT_URI}?code=a&state=b")))
        assertEquals(emptyList<String>(), handler(view("${DeviceSignIn.SCHEME}://other/callback")))
        assertEquals(main, handler(Intent(Intent.ACTION_SEND).setType("text/plain")))
    }

    @Test fun `a shared link waits through sign-in`() {
        val send = Intent(context, MainActivity::class.java).setAction(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "https://example.org/story")
        ActivityScenario.launch<MainActivity>(send).use {
            waitForSignIn()
            assertEquals("https://example.org/story", (context as PaperApplication).container.shared.value?.url)
        }
    }
}
