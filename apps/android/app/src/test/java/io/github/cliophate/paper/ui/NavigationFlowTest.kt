package io.github.cliophate.paper.ui

import android.content.Intent
import android.net.Uri
import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.filterToOne
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onChildren
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.cliophate.paper.FakePaper
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.eventually
import io.github.cliophate.paper.memoryStore
import io.github.cliophate.paper.testPreferences
import io.github.cliophate.paper.ui.navigation.SessionRoot
import io.github.cliophate.paper.ui.theme.PaperTheme
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Walks the whole signed-in app against the fake server. */
@RunWith(RobolectricTestRunner::class)
class NavigationFlowTest {
    @get:Rule val folder = TemporaryFolder()
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private val paper = FakePaper()
    private lateinit var session: PaperSession
    private var shared by mutableStateOf<SharedLink?>(null)

    @Before fun open() {
        paper.add("first")
        paper.add("second")
        session = PaperSession(paper.api(), memoryStore(), testPreferences(folder.root), flowOf(true)) {}
        runBlocking {
            session.open()
            session.start()
            session.library.refreshAll()
            session.readingSettings.sync()
            session.updateStatus(session.api.status())
        }
        compose.setContent {
            PaperTheme(Appearance.Light, false) { SessionRoot(session, DeviceSettings(), shared, { shared = null }, {}) }
        }
        await(hasText("Title of second"))
    }

    @After fun close() {
        runBlocking { session.close() }
        paper.close()
    }

    private fun await(matcher: SemanticsMatcher) =
        compose.waitUntil(10_000) { compose.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty() }

    @Test @Config(qualifiers = "w411dp-h891dp") fun `a phone opens the reader and comes back`() {
        compose.onNodeWithText("Title of second").performClick()
        await(hasTestTag("article"))
        eventually { paper.stories.getValue("second").read }
        compose.onNodeWithContentDescription("Next article").performClick()
        eventually { paper.stories.getValue("first").read }
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        await(hasContentDescription("Open menu"))
        compose.onNodeWithText("Title of second").assertIsDisplayed()

        compose.onNodeWithTag("filters").onChildren().filterToOne(hasText("All")).performClick()
        compose.onNodeWithContentDescription("Open menu").performClick()
        compose.onNodeWithText("Tidewatch").performClick()
        await(hasText("No articles"))
        compose.onNodeWithContentDescription("Open menu").performClick()
        compose.onNodeWithText("Recently read").performClick()
        await(hasText("Title of first"))
    }

    @Test @Config(qualifiers = "w411dp-h891dp") fun `highlights open from the drawer and lead to their article`() {
        paper.annotations += LibraryAnnotation(
            7, "first", anchor = PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote("Body", "", ""), PassageAnchor.Position(0, 4)),
            title = "Title of first", revision = 1,
        )
        compose.onNodeWithContentDescription("Open menu").performClick()
        compose.onNodeWithText("Highlights").performClick()
        await(hasText("Body"))
        compose.onNodeWithText("Body").performClick()
        await(hasTestTag("article"))
        eventually { paper.stories.getValue("first").read }
        compose.onNodeWithContentDescription("Next article").assertIsNotEnabled()
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        await(hasTestTag("highlight-library"))
        compose.onNodeWithContentDescription("Share highlights").performClick()
        var shared: Intent? = null
        eventually {
            compose.waitForIdle()
            shared = shadowOf(compose.activity).nextStartedActivity
            shared != null
        }
        val send = shared!!.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)!!
        assertEquals("text/markdown", send.type)
        assertEquals("# Title of first\n\n> Body\n", send.getStringExtra(Intent.EXTRA_TEXT))
        assertEquals("content", send.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)!!.scheme)
        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        await(hasTestTag("stories"))
    }

    @Test @Config(qualifiers = "w1280dp-h900dp") fun `a wide window keeps the sidebar, list and reader together`() {
        compose.onNodeWithContentDescription("Open menu").assertDoesNotExist()
        compose.onNodeWithTag("drawer").assertIsDisplayed()
        compose.onNodeWithText("Choose an article").assertIsDisplayed()
        compose.onNodeWithText("Title of second").performClick()
        await(hasTestTag("article"))
        compose.onNodeWithText("Title of first").assertIsDisplayed()
        compose.onNodeWithContentDescription("Back").assertDoesNotExist()
    }

    @Test @Config(qualifiers = "w411dp-h891dp") fun `a shared Paper link opens, any other link asks`() {
        shared = SharedLink("https://example.org/story", null)
        await(hasText("Saving links needs a standalone Paper library.").or(hasText("Connect to your server to save this link.")))
        compose.onNodeWithText("Cancel").performClick()
        shared = SharedLink("${paper.address}?entry=first", null)
        await(hasTestTag("article"))
        eventually { paper.stories.getValue("first").read }
    }
}
