package io.github.cliophate.paper.ui

import android.graphics.Bitmap
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertAll
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.filterToOne
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isNotSelected
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onChildren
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
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.PassageMark
import io.github.cliophate.paper.data.api.ReadFilter
import io.github.cliophate.paper.data.api.SaveDestination
import io.github.cliophate.paper.data.api.SavedView
import io.github.cliophate.paper.data.api.SidebarCounts
import io.github.cliophate.paper.data.api.StoryFilter
import io.github.cliophate.paper.data.api.Stream
import io.github.cliophate.paper.data.api.ViewCount
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.DeviceSettings
import io.github.cliophate.paper.data.local.ImageCache
import io.github.cliophate.paper.data.local.OfflineUsage
import io.github.cliophate.paper.data.sync.LibraryStatus
import io.github.cliophate.paper.data.sync.ReadingSettingsState
import io.github.cliophate.paper.ui.common.LabelNameDialog
import io.github.cliophate.paper.ui.common.LocalThumbnails
import io.github.cliophate.paper.ui.library.DrawerActions
import io.github.cliophate.paper.ui.library.DrawerSelection
import io.github.cliophate.paper.ui.library.LibraryDrawer
import io.github.cliophate.paper.ui.library.LibraryScreen
import io.github.cliophate.paper.ui.library.ListActions
import io.github.cliophate.paper.ui.library.MarkReadPrompt
import io.github.cliophate.paper.ui.library.SidebarState
import io.github.cliophate.paper.ui.library.StoryActions
import io.github.cliophate.paper.ui.library.StoryListState
import io.github.cliophate.paper.ui.library.sidebarStatus
import io.github.cliophate.paper.ui.reader.AppearanceActions
import io.github.cliophate.paper.ui.reader.AppearanceControls
import io.github.cliophate.paper.ui.reader.ReaderActions
import io.github.cliophate.paper.ui.reader.ReaderHighlights
import io.github.cliophate.paper.ui.reader.ReaderScreen
import io.github.cliophate.paper.ui.reader.ReaderServices
import io.github.cliophate.paper.ui.reader.ReaderState
import io.github.cliophate.paper.ui.settings.SettingsActions
import io.github.cliophate.paper.ui.settings.SettingsScreen
import io.github.cliophate.paper.ui.signin.SignInScreen
import io.github.cliophate.paper.ui.theme.PaperTheme
import java.io.ByteArrayOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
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
    @get:Rule val folder = TemporaryFolder()
    private val log = mutableListOf<String>()

    private val stories = StoryActions(
        { log += "open ${it.id}" }, { log += "read ${it.id}" }, { log += "star ${it.id}" }, { entry, direction -> log += "$direction ${entry.id}" },
        { log += "labels ${it.id}" }, { log += "copy ${it.id}" }, { log += "share ${it.id}" }, { log += "browse ${it.id}" },
    )
    private val list = ListActions(
        { log += "drawer" }, { log += "filter $it" }, { log += "thumbnails $it" }, { log += "unread $it" }, { log += "order $it" }, { log += "search $it" }, { log += "refresh" },
        { log += "more" }, { log += "mark all" }, { log += "confirm" }, { log += "cancel" }, { log += "retry" }, { log += "dismiss" },
    )

    private fun library(state: StoryListState = Samples.list, status: LibraryStatus = Samples.status, prompt: MarkReadPrompt? = null, thumbnails: Boolean = false) =
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryScreen(state, status, prompt, null, thumbnails, { null }, list, stories, remember { SnackbarHostState() })
            }
        }

    @Test fun `opening a folder stays at the top once its articles load`() {
        val folderFilter = StoryFilter.of(Stream.Category("coast"), readFilter = ReadFilter.Unread)
        var current by mutableStateOf(StoryListState(folderFilter, entries = emptyList(), loading = true))
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryScreen(current, Samples.status, null, null, false, { null }, list, stories, remember { SnackbarHostState() })
            }
        }
        compose.waitForIdle()
        val loaded = (1..25).map { index ->
            Samples.entries.first().copy(
                id = "story-$index",
                title = "Folder story $index",
                displayTitle = null,
                timestamp = 1_760_000_000_000L - index * 60_000L,
            )
        }
        current = StoryListState(folderFilter, entries = loaded, loading = false, confirmed = true)
        compose.waitForIdle()
        compose.onNodeWithText("Folder story 1").assertIsDisplayed()
        compose.onNodeWithText("Folder story 25").assertDoesNotExist()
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
        for (action in listOf("Mark unread", "Star", "Mark above read", "Mark below read", "Labels", "Copy link", "Share", "Open in browser")) {
            compose.onNode(hasText(action).and(hasClickAction())).assertExists()
        }
        compose.onNodeWithText("Mark above read").performClick()
        assertEquals(listOf("above 5"), log)
    }

    private fun menu(item: String) {
        compose.onNodeWithContentDescription("List options").performClick()
        compose.onNodeWithText(item).performClick()
    }

    @Test fun `filters, order and search report to the controller`() {
        library()
        compose.onNodeWithText("1,284 unread").assertIsDisplayed()
        val filters = compose.onNodeWithTag("filters").onChildren()
        filters.assertCountEquals(3)
        filters.filterToOne(hasText("Unread")).assertIsSelected()
        filters.filterToOne(hasText("Starred")).performClick()
        menu("Newest first")
        menu("Oldest first")
        menu("Refresh")
        menu("Show thumbnails")
        menu("Show read articles only")
        menu("Offline only")
        compose.onNodeWithContentDescription("Mark all read").performClick()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.onNodeWithTag("search").performTextInput("tide")
        compose.mainClock.advanceTimeBy(400)
        assertEquals(
            listOf("filter Starred", "order oldest", "refresh", "thumbnails true", "filter Read", "filter Offline", "mark all", "search tide"),
            log.filter { it != "search " },
        )
    }

    @Test fun `the list menu shows what is on and leaves out what the list can't do`() {
        val view = StoryFilter.of(Stream.View("11"), readFilter = ReadFilter.Read)
        library(Samples.list.copy(filter = view, order = null), thumbnails = true)
        compose.onNodeWithText("Long reads").assertIsDisplayed()
        compose.onNodeWithText("6 read").assertIsDisplayed()
        compose.onNodeWithTag("filters").onChildren().assertAll(isNotSelected())
        compose.onNodeWithContentDescription("List options").performClick()
        compose.onNodeWithText("Show thumbnails").assertIsOn()
        compose.onNodeWithText("Offline only").assertDoesNotExist()
        compose.onNodeWithText("Newest first").assertDoesNotExist()
        compose.onNodeWithText("Show read articles only").assertIsOn().performClick()
        assertEquals(listOf("filter All"), log)
    }

    @Test fun `thumbnails load without credentials, and only when they are on`() {
        val image = ByteArrayOutputStream().also {
            Bitmap.createBitmap(300, 200, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, it)
        }.toByteArray()
        val requests = CopyOnWriteArrayList<Request>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            requests += chain.request()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(image.toResponseBody()).build()
        }.build()
        val images = ImageCache(folder.root, targetPixels = 192, client = client)
        val entries = Samples.entries.mapIndexed { index, entry ->
            when (index) {
                0 -> entry.copy(thumbnailUrl = "https://cdn.example.org/a.png")
                1 -> entry.copy(thumbnailUrl = "http://cdn.example.org/plain.png")
                else -> entry
            }
        }
        var on by mutableStateOf(false)
        compose.setContent {
            CompositionLocalProvider(LocalThumbnails provides images) {
                PaperTheme(Appearance.Light, false) {
                    LibraryScreen(
                        Samples.list.copy(entries = entries), Samples.status, null, null, on, { null }, list, stories,
                        remember { SnackbarHostState() },
                    )
                }
            }
        }
        compose.waitForIdle()
        assertTrue("Off by default, so nothing is fetched", requests.isEmpty())
        on = true
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("thumbnail", true).fetchSemanticsNodes().size == 1 }
        assertEquals(listOf("https://cdn.example.org/a.png"), requests.map { it.url.toString() })
        assertNull(requests.single().header("Authorization"))
        assertNull(requests.single().header("Cookie"))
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

    @Test fun `a finished folder leads to the next one with unread articles`() {
        library(Samples.list.copy(filter = StoryFilter.of(Stream.Category("1"), readFilter = ReadFilter.Unread), entries = emptyList()))
        compose.onNodeWithText("Show all").assertDoesNotExist()
        compose.onNodeWithText("Next: Design, 7 unread").performClick()
        assertEquals(listOf("unread ${Stream.Category("2")}"), log)
    }

    @Test fun `a failed list offers a retry and queue problems show a banner`() {
        library(
            Samples.list.copy(entries = emptyList(), confirmed = false, issue = PaperError.Unreachable().message),
            Samples.status.copy(queueIssue = "An article change is still waiting to sync."),
        )
        compose.onNodeWithText("Couldn't load articles").assertIsDisplayed()
        compose.onNodeWithText("An article change is still waiting to sync.").assertIsDisplayed()
    }

    private var collapsed by mutableStateOf(emptySet<String>())
    private var sidebar by mutableStateOf(SidebarState())

    private fun drawer(mode: ReadFilter = ReadFilter.Unread, status: LibraryStatus = Samples.status, selection: DrawerSelection? = null) =
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryDrawer(
                    status, selection ?: DrawerSelection(StoryFilter.of(Stream.All, readFilter = mode)), mode, sidebar, collapsed, { null },
                    DrawerActions(
                        open = { log += "open $it" }, openHighlights = { log += "highlights" }, openRecent = { log += "recent" },
                        openOffline = { log += "offline" }, openSettings = { log += "settings" }, refresh = { log += "refresh" },
                        toggleFolder = { collapsed = if (it in collapsed) collapsed - it else collapsed + it },
                        toggleViews = { sidebar = sidebar.copy(viewsExpanded = !sidebar.viewsExpanded) },
                        toggleLabels = { sidebar = sidebar.copy(labelsExpanded = !sidebar.labelsExpanded) },
                        createLabel = {}, renameLabel = { _, _ -> }, deleteLabel = {},
                    ),
                )
            }
        }

    private fun scrollTo(text: String) = compose.onNodeWithTag("drawer").performScrollToNode(hasText(text))

    private fun tap(text: String) {
        scrollTo(text)
        compose.onNodeWithText(text).performClick()
    }

    @Test fun `the unread drawer opens every folder and hides sources without unread articles`() {
        sidebar = SidebarState(SidebarCounts(views = mapOf("11" to ViewCount(250, capped = true))))
        drawer()
        compose.onNodeWithTag("stream").assertIsSelected().assertTextContains("Unread")
        compose.onNodeWithContentDescription("1,284 unread").assertExists()
        compose.onNodeWithContentDescription("250+ unread").assertExists()
        scrollTo("Tidewatch")
        compose.onNodeWithText("Harbor Review").assertDoesNotExist()
        scrollTo("Coast")
        compose.onNodeWithContentDescription("Feeds in Coast").performClick()
        compose.onNodeWithText("Tidewatch").assertDoesNotExist()
        compose.onNodeWithContentDescription("Feeds in Coast").performClick()
        tap("Tidewatch")
        scrollTo("Labels")
        compose.onNodeWithText("Coastal surveys").assertDoesNotExist()
        compose.onNodeWithText("Labels").performClick()
        scrollTo("Coastal surveys")
        compose.onNodeWithContentDescription("4 unread").assertExists()
        compose.onNodeWithContentDescription("New label").assertExists()
        compose.onNodeWithContentDescription("Edit label Coastal surveys").assertExists()
        tap("Highlights")
        tap("Recently read")
        tap("Offline reading")
        assertEquals(listOf("open Feed(id=feed:Tidewatch)", "highlights", "recent", "offline"), log)
    }

    @Test fun `the starred drawer counts stars and says when there are none`() {
        sidebar = SidebarState(SidebarCounts(stars = mapOf(Stream.Feed("d") to 3, Stream.Label(2) to 2)), labelsExpanded = true)
        drawer(ReadFilter.Starred)
        compose.onNodeWithTag("stream").assertIsSelected().assertTextContains("Starred")
        compose.onNodeWithContentDescription("12 starred").assertExists()
        scrollTo("Type and Paper")
        compose.onNodeWithText("Coast").assertDoesNotExist()
        compose.onAllNodesWithContentDescription("3 starred").assertCountEquals(2)
        scrollTo("Coastal surveys")
        compose.onNodeWithContentDescription("2 starred").assertExists()
        sidebar = SidebarState(SidebarCounts(stars = emptyMap()))
        scrollTo("0 starred")
    }

    @Test fun `all and read list every source`() {
        drawer(ReadFilter.Read)
        for (title in listOf("Coast", "Type and Paper", "Harbor Review")) scrollTo(title)
        compose.onNodeWithTag("stream").assertTextContains("Read")
        compose.onNodeWithContentDescription("28 unread").assertDoesNotExist()
    }

    @Test fun `highlights and offline reading take the selection from the stream`() {
        drawer(selection = DrawerSelection(Samples.list.filter, highlights = true))
        compose.onNodeWithText("Highlights").assertIsSelected()
        compose.onNodeWithTag("stream").assertIsNotSelected()
    }

    @Test fun `the bottom bar refreshes online and explains itself offline`() {
        var status by mutableStateOf(Samples.status)
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                LibraryDrawer(
                    status, DrawerSelection(Samples.list.filter), ReadFilter.Unread, SidebarState(), emptySet(), { null },
                    DrawerActions({}, {}, {}, { log += "offline" }, { log += "settings" }, { log += "refresh" }, {}, {}, {}, {}, { _, _ -> }, {}),
                )
            }
        }
        compose.onNodeWithText("Updated 2 min ago").performClick()
        compose.onNodeWithContentDescription("Settings").performClick()
        status = status.copy(syncing = true)
        compose.onNodeWithText("Updating…").assertIsDisplayed()
        status = status.copy(networkAvailable = false, pendingCount = 2, syncing = false)
        compose.onNodeWithText("Offline · 2 changes waiting").performClick()
        compose.onNodeWithText("2 article changes are waiting. Paper sends them when it reconnects.", substring = true).assertIsDisplayed()
        compose.onNodeWithText("Read offline").performClick()
        assertEquals(listOf("refresh", "settings", "offline"), log)
    }

    @Test fun `the status line follows the age of the last sync`() {
        val now = 1_000_000_000L
        fun line(minutes: Long) = sidebarStatus(LibraryStatus(lastSynced = now - minutes * 60_000), now)
        assertEquals("Updated just now", line(0))
        assertEquals("Updated 59 min ago", line(59))
        assertEquals("Updated 1 hour ago", line(60))
        assertEquals("Updated 2 days ago", line(48 * 60))
        assertEquals("Refresh", sidebarStatus(LibraryStatus(), now))
        assertEquals("Offline", sidebarStatus(LibraryStatus(networkAvailable = false), now))
        assertEquals("Can't reach server · 1 change waiting", sidebarStatus(LibraryStatus(reachable = false, pendingCount = 1), now))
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

    private fun reader(
        services: ReaderServices, online: Boolean = true, state: ReaderState = ReaderState(Samples.article.summary, Samples.article),
        highlights: ReaderHighlights = ReaderHighlights(),
    ) = compose.setContent {
        PaperTheme(Appearance.Light, false) {
            ReaderScreen(
                state, online, hasPrevious = false, hasNext = true, ReadingSettingsState(), 19, services,
                ReaderActions(
                    back = { log += "back" }, move = { log += "move $it" }, toggleRead = { log += "read" }, toggleStar = { log += "star" },
                    showFullText = { log += "full $it" }, showFeedVersion = { log += "feed" }, dismissFullTextIssue = {},
                    setFullTextMode = { log += "mode ${it.value}" }, openAppearance = { log += "appearance" }, openLabels = { log += "labels" },
                    openHighlights = { log += "highlights $it" }, passageAction = { action, _ -> log += "passage $action" },
                    revealed = { _, _ -> }, createKirbyNote = { log += "kirby" }, discuss = { log += "discuss" },
                    retryHighlight = { log += "retry" }, discardHighlight = { log += "discard" }, dismissFolderNotice = { log += "seen" },
                    copyLink = { log += "copy" }, share = { log += "share" }, openInBrowser = { log += "browse" },
                    save = { log += "save ${it.id}" }, sendToWebhook = { log += "webhook" }, report = { log += "report" }, openLink = {},
                    scrolled = { _, _ -> }, retry = {},
                ),
                remember { SnackbarHostState() }, highlights = highlights,
            )
        }
    }

    private val mark = PassageMark(PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote("Body", "", ""), PassageAnchor.Position(0, 4)), false)

    @Test fun `highlights, Kirby and Discuss sit in the menu on a phone`() {
        reader(ReaderServices(kirby = true, discussion = true), highlights = ReaderHighlights(listOf(mark)))
        for (item in listOf("Highlights (1)", "Send to Kirby", "Discuss", "Copy link")) {
            compose.onNodeWithContentDescription("More").performClick()
            compose.onNodeWithText(item).performClick()
        }
        assertEquals(listOf("highlights null", "kirby", "discuss", "copy"), log)
    }

    @Test @Config(qualifiers = "w800dp-h900dp") fun `a wide reader shows highlights and Discuss in its bar`() {
        reader(ReaderServices(discussion = true), highlights = ReaderHighlights(listOf(mark)))
        compose.onNodeWithContentDescription("Highlights (1)", useUnmergedTree = true).assertExists()
        compose.onNodeWithContentDescription("Discuss").performClick()
        assertEquals(listOf("discuss"), log)
    }

    @Test fun `server features need a connection`() {
        reader(ReaderServices(kirby = true, discussion = true), online = false)
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Send to Kirby").assertIsNotEnabled()
        compose.onNodeWithText("Discuss").assertIsNotEnabled()
        compose.onNodeWithText("Highlights").assertIsEnabled()
    }

    @Test fun `a stuck highlight offers a retry and a way out`() {
        reader(ReaderServices(), highlights = ReaderHighlights(issue = "A highlight change is still waiting to sync.", failed = true))
        compose.onNodeWithText("Retry").performClick()
        compose.onNodeWithText("Discard").performClick()
        assertEquals(listOf("retry", "discard"), log)
    }

    @Test fun `moving into a folder names it for a moment`() {
        reader(ReaderServices(), state = ReaderState(Samples.article.summary, Samples.article, folderNotice = "Design"))
        compose.onNodeWithTag("folder-notice").assertIsDisplayed()
        compose.onNodeWithText("Design").assertIsDisplayed()
        compose.mainClock.advanceTimeBy(2_500)
        compose.waitForIdle()
        assertEquals(listOf("seen"), log)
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
        for (hidden in listOf("Save to", "Send to webhook", "Report a problem", "Send to Kirby", "Discuss")) {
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
