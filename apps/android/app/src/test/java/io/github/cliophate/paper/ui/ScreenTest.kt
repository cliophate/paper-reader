package io.github.cliophate.paper.ui

import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.swipeRight
import io.github.cliophate.paper.data.api.Article
import io.github.cliophate.paper.data.api.Entry
import io.github.cliophate.paper.data.api.Feed
import io.github.cliophate.paper.data.api.Folder
import io.github.cliophate.paper.data.api.NavigationSnapshot
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperLabel
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SaveDestination
import io.github.cliophate.paper.data.api.SavedView
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.data.local.OfflineUsage
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.data.sync.ReadingSettingsState
import io.github.cliophate.paper.ui.common.LabelNameDialog
import io.github.cliophate.paper.ui.library.DrawerActions
import io.github.cliophate.paper.ui.library.LibraryDrawer
import io.github.cliophate.paper.ui.library.LibraryScreen
import io.github.cliophate.paper.ui.library.ListActions
import io.github.cliophate.paper.ui.library.MarkReadPrompt
import io.github.cliophate.paper.ui.library.StoryActions
import io.github.cliophate.paper.ui.library.StoryListState
import io.github.cliophate.paper.ui.reader.AppearanceActions
import io.github.cliophate.paper.ui.reader.AppearanceControls
import io.github.cliophate.paper.ui.reader.ReaderActions
import io.github.cliophate.paper.ui.reader.ReaderScreen
import io.github.cliophate.paper.ui.reader.ReaderServices
import io.github.cliophate.paper.ui.reader.ReaderState
import io.github.cliophate.paper.ui.settings.SettingsActions
import io.github.cliophate.paper.ui.settings.SettingsScreen
import io.github.cliophate.paper.ui.signin.SignInScreen
import io.github.cliophate.paper.ui.theme.PaperTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Synthetic content shared with the screenshots taken while designing. */
object Samples {
    private const val HOUR = 3_600_000L
    private val now = System.currentTimeMillis()

    fun entry(id: String, title: String, feed: String, hours: Int, read: Boolean = false, starred: Boolean = false, position: Double? = null) = Entry(
        id, "feed:$feed", feed, "", title,
        excerpt = "The new shore map combines soundings with public records, and shows how the channel has moved since the last survey.",
        timestamp = now - hours * HOUR, read = read, starred = starred, readingMinutes = 8, kind = "article",
        url = "https://notes.example.org/$id", readingPosition = position,
    )

    val entries = listOf(
        entry("1", "A map of the harbor", "Field Notes", 0, starred = true),
        entry("2", "Tide tables for the northern channel, and why they changed this spring", "Tidewatch", 3),
        entry("3", "Reading the water", "Harbor Review", 6, read = true, position = 0.42),
        entry("4", "Six lighthouses worth the walk", "Field Notes", 26),
        entry("5", "What the buoys measure", "Tidewatch", 30, read = true),
        entry("6", "Notes from the ferry", "Harbor Review", 60),
    )

    val navigation = NavigationSnapshot(
        unread = 1284, starred = 12,
        folders = listOf(
            Folder("1", "Coast", 41, listOf(Feed("feed:Field Notes", "Field Notes", "", 28), Feed("feed:Tidewatch", "Tidewatch", "", 13))),
            Folder("2", "Design", 7, listOf(Feed("d", "Type and Paper", "", 7))),
        ),
        uncategorized = listOf(Feed("feed:Harbor Review", "Harbor Review", "", 0)),
        savedViews = listOf(SavedView("11", "Long reads", "minminutes:8")),
        labels = listOf(PaperLabel(2, "Coastal surveys", unreadCount = 4)),
    )

    val status = LibraryStatus(
        supported = true, hasLocalLists = true, navigation = navigation, usage = OfflineUsage(312, 9_400_000), lastSynced = now - 120_000,
    )

    val list = StoryListState(StoryFilter.of(Stream.All, readFilter = ReadFilter.Unread), entries, loading = false, order = "newest", confirmed = true)
    val article = Article(entries.first(), "Alex Example", "https://notes.example.org/1", "<p>Body</p>")
}

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xxhdpi")
class ScreenTest {
    @get:Rule val compose = createComposeRule()
    private val log = mutableListOf<String>()

    private val stories = StoryActions(
        { log += "open ${it.id}" }, { log += "read ${it.id}" }, { log += "star ${it.id}" }, { entry, direction -> log += "$direction ${entry.id}" },
        { log += "labels ${it.id}" }, { log += "share ${it.id}" }, { log += "browse ${it.id}" },
    )
    private val list = ListActions(
        { log += "drawer" }, { log += "filter $it" }, { log += "order $it" }, { log += "search $it" }, { log += "refresh" },
        { log += "more" }, { log += "mark all" }, { log += "confirm" }, { log += "cancel" }, { log += "retry" }, { log += "dismiss" },
    )

    private fun library(state: StoryListState = Samples.list, status: LibraryStatus = Samples.status, prompt: MarkReadPrompt? = null) =
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryScreen(state, status, prompt, null, { null }, list, stories, remember { SnackbarHostState() })
            }
        }

    @Test fun `swiping right toggles read and swiping left toggles the star`() {
        library()
        compose.onNodeWithText("Six lighthouses worth the walk").performTouchInput { swipeRight() }
        compose.waitForIdle()
        assertEquals(listOf("read 4"), log)
        compose.onNodeWithText("Six lighthouses worth the walk").assertIsDisplayed().performTouchInput { swipeLeft() }
        compose.waitForIdle()
        assertEquals(listOf("read 4", "star 4"), log)
        compose.onNodeWithText("Six lighthouses worth the walk").assertIsDisplayed()
    }

    @Test fun `long press offers every article action`() {
        library()
        compose.onNodeWithText("What the buoys measure").performTouchInput { longClick() }
        for (action in listOf("Mark unread", "Star", "Mark above read", "Mark below read", "Labels", "Share", "Open in browser")) {
            compose.onNodeWithText(action).assertExists()
        }
        compose.onNodeWithText("Mark above read").performClick()
        assertEquals(listOf("above 5"), log)
    }

    @Test fun `filters, order and search report to the controller`() {
        library()
        compose.onNodeWithText("1,284 unread").assertIsDisplayed()
        compose.onNodeWithText("Unread").assertIsSelected()
        compose.onNodeWithText("Offline").performClick()
        compose.onNodeWithContentDescription("Newest first").performScrollTo().performClick()
        compose.onNodeWithContentDescription("Mark all read").performClick()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithTag("search").performTextInput("tide")
        compose.mainClock.advanceTimeBy(400)
        assertEquals(listOf("filter Offline", "order oldest", "mark all", "search tide"), log.filter { it != "search " })
    }

    @Test fun `marking all read asks with the count`() {
        library(prompt = MarkReadPrompt(Samples.list.filter, "All", 1284, null))
        compose.onNodeWithText("This marks 1,284 articles in All as read.").assertIsDisplayed()
        compose.onNodeWithText("Mark read").performClick()
        assertEquals(listOf("confirm"), log)
    }

    @Test fun `empty lists say why`() {
        library(Samples.list.copy(entries = emptyList()))
        compose.onNodeWithText("All caught up").assertIsDisplayed()
        compose.onNodeWithText("Show all").performClick()
        assertEquals(listOf("filter All"), log)
    }

    @Test fun `a failed list offers a retry and queue problems show a banner`() {
        library(
            Samples.list.copy(entries = emptyList(), confirmed = false, issue = PaperError.Unreachable().message),
            Samples.status.copy(queueIssue = "An article change is still waiting to sync."),
        )
        compose.onNodeWithText("Couldn't load articles").assertIsDisplayed()
        compose.onNodeWithText("An article change is still waiting to sync.").assertIsDisplayed()
    }

    @Test fun `the drawer lists every kind of source`() {
        var open by mutableStateOf(emptySet<String>())
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryDrawer(
                    Samples.status, Samples.list.filter, open, { null },
                    DrawerActions(
                        { log += "open $it" }, { log += "recent" }, { log += "offline" }, { log += "settings" },
                        { open = open + it }, {}, { _, _ -> }, {},
                    ),
                )
            }
        }
        val drawer = compose.onNodeWithTag("drawer")
        compose.onNodeWithText("All").assertIsSelected()
        compose.onNodeWithContentDescription("1,284 unread").assertExists()
        for (title in listOf("Starred", "Recently read", "Coastal surveys", "Long reads", "Coast", "Harbor Review", "Offline reading", "Settings")) {
            drawer.performScrollToNode(hasText(title))
        }
        drawer.performScrollToNode(hasText("Coast"))
        compose.onNodeWithText("Tidewatch").assertDoesNotExist()
        compose.onNodeWithContentDescription("Feeds in Coast").performClick()
        compose.onNodeWithText("Tidewatch").performClick()
        assertEquals(listOf("open Feed(id=feed:Tidewatch)"), log)
        compose.onNodeWithContentDescription("New label").assertExists()
        compose.onNodeWithContentDescription("Edit label Coastal surveys").assertExists()
    }

    // Under Robolectric a focused field in any Material dialog never settles on a tall screen.
    @Test @Config(qualifiers = "w320dp-h470dp") fun `a refused label name keeps the dialog open`() {
        var closed = false
        compose.setContent {
            LabelNameDialog("New label", "", { throw PaperError.Server(409, "That label already exists.") }) { closed = true }
        }
        compose.onNodeWithText("Label name").performTextInput("Tides")
        compose.onNodeWithText("Save").performClick()
        compose.onNodeWithText("That label already exists.").assertExists()
        assertFalse(closed)
    }

    private fun reader(services: ReaderServices, online: Boolean = true, state: ReaderState = ReaderState(Samples.article.summary, Samples.article)) =
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                ReaderScreen(
                    state, online, hasPrevious = false, hasNext = true, ReadingSettingsState(), 19, services,
                    ReaderActions(
                        { log += "back" }, { log += "move $it" }, { log += "read" }, { log += "star" }, { log += "full $it" }, { log += "feed" }, {},
                        { log += "mode ${it.value}" }, { log += "appearance" }, { log += "labels" }, { log += "share" }, { log += "browse" },
                        { log += "save ${it.id}" }, { log += "webhook" }, { log += "report" }, {}, { _, _ -> }, {},
                    ),
                    remember { SnackbarHostState() },
                )
            }
        }

    @Test fun `the reader bar reaches every action`() {
        reader(ReaderServices(listOf(SaveDestination("shelf", "Shelf")), webhook = true, report = true))
        compose.onNodeWithContentDescription("Previous article").assertIsNotEnabled()
        compose.onNodeWithContentDescription("Next article").performClick()
        compose.onNodeWithContentDescription("Unstar").performClick()
        compose.onNodeWithContentDescription("Mark read").performClick()
        compose.onNodeWithContentDescription("Show full article").performClick()
        compose.onNodeWithContentDescription("Appearance").performClick()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Send to webhook").assertExists()
        compose.onNodeWithText("Report a problem").assertExists()
        compose.onNodeWithText("Save to Shelf").performClick()
        assertEquals(listOf("move 1", "star", "read", "full false", "appearance", "save shelf"), log)
    }

    @Test fun `unconfigured integrations stay hidden`() {
        reader(ReaderServices())
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Labels").assertExists()
        for (hidden in listOf("Save to", "Send to webhook", "Report a problem")) {
            compose.onNodeWithText(hidden, substring = true).assertDoesNotExist()
        }
    }

    @Test @Config(qualifiers = "w360dp-h640dp") fun `narrow phones keep read in the menu`() {
        reader(ReaderServices())
        compose.onNodeWithContentDescription("Mark read").assertDoesNotExist()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Mark read").performClick()
        assertEquals(listOf("read"), log)
    }

    @Test fun `sign-in offers an app token and shows problems`() {
        var state by mutableStateOf(SessionState.SignedOut())
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                SignInScreen(state, { log += "connect $it" }, { address, token -> log += "token $address $token" }, { log += "browser" }, { log += "cancel" }, {}, {})
            }
        }
        compose.onNodeWithText("Connect").assertIsNotEnabled()
        compose.onNodeWithTag("server-address").performTextInput("https://paper.example.org")
        compose.onNodeWithText("Connect").performClick()
        compose.onNodeWithText("Use an app token instead").performClick()
        compose.onNodeWithTag("app-token").performTextInput("synthetic")
        compose.onNodeWithText("Connect").performClick()
        assertEquals(listOf("connect https://paper.example.org", "token https://paper.example.org synthetic"), log)

        state = SessionState.SignedOut("https://paper.example.org", approvalUrl = "https://paper.example.org/authorize?x")
        compose.onNodeWithText("Open browser").performClick()
        compose.onNodeWithText("Cancel").performClick()
        state = SessionState.SignedOut("https://paper.example.org", issue = PaperError.ExpiredRequest().message)
        compose.onNodeWithText("This sign-in request expired. Start sign-in again.").assertIsDisplayed()
        assertEquals(listOf("browser", "cancel"), log.takeLast(2))
    }

    @Test fun `settings confirm before removing anything`() {
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                SettingsScreen(
                    "paper.example.org", tokenless = false, "0.2.0", DeviceSettings(), ReadingSettingsState(), Samples.status.copy(pendingCount = 2),
                    SettingsActions(
                        {}, { log += "theme $it" }, {}, { log += "auto $it" }, { log += "cap $it" }, { log += "sync" }, {}, { log += "clear" }, { log += "out" },
                    ),
                )
            }
        }
        compose.onNodeWithText("Black").performClick()
        compose.onNodeWithTag("auto-mark-read").performClick()
        compose.onNodeWithText("1,000").performScrollTo().performClick()
        compose.onNodeWithText("Sync now").performScrollTo().performClick()
        compose.onNodeWithText("Clear offline data").performScrollTo().performClick()
        compose.onNodeWithText("Clear").performClick()
        compose.onNodeWithText("Sign out").performScrollTo().performClick()
        compose.onNodeWithText("2 changes that didn't reach the server will be lost.", substring = true).assertIsDisplayed()
        assertEquals(listOf("theme Black", "auto false", "cap 1000", "sync", "clear"), log)
    }

    @Test fun `appearance controls stop at their limits`() {
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                AppearanceControls(
                    DeviceSettings(textSize = 32), ReadingSettingsState(),
                    AppearanceActions({}, { log += "dynamic $it" }, { log += "size $it" }, { log += "line $it" }, { log += "column ${it.value}" }, { log += "font ${it.value}" }),
                )
            }
        }
        compose.onNodeWithContentDescription("Increase Text size").assertIsNotEnabled()
        compose.onNodeWithText("Dynamic color").performClick()
        compose.onNodeWithText("Small").performClick()
        compose.onNodeWithContentDescription("Increase Line spacing").performClick()
        compose.onNodeWithContentDescription("Atkinson Hyperlegible Next").assertExists().performClick()
        assertEquals(listOf("dynamic true", "column small", "line 18", "font atkinson"), log)
        assertTrue(log.none { it.startsWith("size") })
    }
}
