package io.github.cliophate.paper.ui

import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.text.LinkAnnotation
import io.github.cliophate.paper.data.api.Discussion
import io.github.cliophate.paper.data.api.HighlightGroup
import io.github.cliophate.paper.data.api.LibraryAnnotation
import io.github.cliophate.paper.data.api.LibraryAnnotationPage
import io.github.cliophate.paper.data.api.PassageAnchor
import io.github.cliophate.paper.data.api.ReaderHighlight
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.sync.NoteTarget
import io.github.cliophate.paper.ui.discussion.DiscussionActions
import io.github.cliophate.paper.ui.discussion.DiscussionState
import io.github.cliophate.paper.ui.discussion.DiscussionTarget
import io.github.cliophate.paper.ui.discussion.DiscussionView
import io.github.cliophate.paper.ui.discussion.citations
import io.github.cliophate.paper.ui.highlights.HighlightLibraryActions
import io.github.cliophate.paper.ui.highlights.HighlightLibraryScreen
import io.github.cliophate.paper.ui.highlights.HighlightLibraryState
import io.github.cliophate.paper.ui.highlights.HighlightsList
import io.github.cliophate.paper.ui.highlights.NoteForm
import io.github.cliophate.paper.ui.highlights.PassageActions
import io.github.cliophate.paper.ui.theme.PaperTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp-xxhdpi")
class HighlightViewsTest {
    @get:Rule val compose = createComposeRule()
    private val log = mutableListOf<String>()

    private val anchor = PassageAnchor(PassageAnchor.Body.feed, PassageAnchor.Quote("The tide turns at noon", "", ""), PassageAnchor.Position(0, 22))
    private val row = LibraryAnnotation(7, "a", anchor = anchor, title = "Tide tables", publishedAt = "2026-01-02", revision = 2)
    private val note = LibraryAnnotation(8, "a", parentId = 7, note = "Check the chart", title = "Tide tables", publishedAt = "2026-01-02", revision = 1)
    private val highlight = ReaderHighlight(7, anchor, listOf(note))

    private fun actions(online: Boolean = true) = PassageActions(
        { log += "open ${it.id}" }, { log += "add ${it.id}" }, { _, note -> log += "edit ${note.id}" }, { log += "delete ${it.id}" },
        { log += "copy ${it.id}" }, { log += "remove ${it.id}" },
        kirby = if (online) ({ log += "kirby ${it.id}" }) else null, discuss = if (online) ({ log += "discuss ${it.id}" }) else null,
    )

    @Test fun `the sheet reaches every highlight action`() {
        compose.setContent { PaperTheme(Appearance.Light, false) { HighlightsList(listOf(highlight), null, actions()) { log += "share" } } }
        compose.onNodeWithText("The tide turns at noon").performClick()
        compose.onNodeWithText("Check the chart").performClick()
        compose.onNodeWithContentDescription("Delete note").performClick()
        compose.onNodeWithContentDescription("Share highlights").performClick()
        for (item in listOf("Add note", "Copy text", "Send to Kirby", "Discuss", "Remove highlight")) {
            compose.onNodeWithContentDescription("Highlight actions").performClick()
            compose.onNodeWithText(item).performClick()
        }
        assertEquals(listOf("open 7", "edit 8", "delete 8", "share", "add 7", "copy 7", "kirby 7", "discuss 7", "remove 7"), log)
    }

    @Test fun `an empty sheet explains how to start`() {
        compose.setContent { PaperTheme(Appearance.Light, false) { HighlightsList(emptyList(), null, actions(false)) {} } }
        compose.onNodeWithText("Select text in the article, then choose Highlight or Note.").assertIsDisplayed()
        compose.onNodeWithContentDescription("Share highlights").assertIsNotEnabled()
    }

    // A focused field in a tall window never settles under Robolectric. See ScreenTest.
    @Test @Config(qualifiers = "w320dp-h470dp") fun `the note editor saves changes and keeps a failed one`() {
        var works = false
        var closed = false
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                NoteForm(NoteTarget(anchor, row, listOf(note)), { text, editing -> log += "$text ${editing?.id}"; works }) { closed = true }
            }
        }
        compose.onNodeWithText("Edit note").assertExists()
        compose.onNodeWithText("Save").assertIsNotEnabled()
        compose.onNodeWithTag("note").performTextReplacement("   ")
        compose.onNodeWithText("Save").assertIsNotEnabled()
        compose.onNodeWithTag("note").performTextReplacement("Checked")
        compose.onNodeWithText("Save").performClick()
        compose.onNodeWithText("Paper couldn't save this note on your device. Try again.").assertExists()
        assertFalse(closed)
        works = true
        compose.onNodeWithText("Save").performClick()
        compose.waitForIdle()
        assertTrue(closed)
        assertEquals(listOf("Checked 8", "Checked 8"), log)
    }

    private fun library(state: HighlightLibraryState, failure: String? = null) = compose.setContent {
        PaperTheme(Appearance.Light, false) {
            HighlightLibraryScreen(
                state, failure,
                HighlightLibraryActions(
                    { log += "drawer" }, { log += "search $it" }, { log += "refresh" }, { log += "more" }, { log += "export" },
                    { log += "retry" }, { log += "discard" }, { actions() },
                ),
                remember { SnackbarHostState() },
            )
        }
    }

    @Test fun `the library groups highlights under their article`() {
        library(
            HighlightLibraryState(
                groups = HighlightGroup.grouped(LibraryAnnotationPage(listOf(row, note))), feeds = mapOf("a" to "Field Notes"),
                hasMore = true, loading = false,
            ),
            failure = "Couldn't save the highlight change. No",
        )
        compose.onNodeWithText("Tide tables").assertIsDisplayed()
        compose.onNodeWithText("Field Notes · ", substring = true).assertIsDisplayed()
        compose.onNodeWithText("The tide turns at noon").performClick()
        compose.onNodeWithText("Load more").performClick()
        compose.onNodeWithContentDescription("Share highlights").performClick()
        compose.onNodeWithText("Discard").performClick()
        compose.onNodeWithTag("highlight-search").performTextInput("tide")
        assertEquals(listOf("open 7", "more", "export", "discard", "search tide"), log)
    }

    @Test fun `an empty library, a failed one and an empty search differ`() {
        var state by mutableStateOf(HighlightLibraryState(loading = false))
        compose.setContent {
            PaperTheme(Appearance.Light, false) {
                HighlightLibraryScreen(
                    state, null, HighlightLibraryActions(null, {}, { log += "refresh" }, {}, {}, {}, {}, { actions() }),
                    remember { SnackbarHostState() },
                )
            }
        }
        compose.onNodeWithText("No highlights").assertIsDisplayed()
        compose.onNodeWithContentDescription("Share highlights").assertIsNotEnabled()
        state = state.copy(issue = "Couldn't load highlights. Pull down to try again.")
        compose.onNodeWithText("Retry").performClick()
        state = HighlightLibraryState(query = "x", loading = false)
        compose.onNodeWithText("No matches").assertIsDisplayed()
        assertEquals(listOf("refresh"), log)
    }

    // Discussion

    private val source = Discussion.Source("Tide tables", "Using feed text.", "feed", listOf(Discussion.Paragraph("P1", "The tide turns at noon.")))
    private fun discussion(vararg messages: Discussion.Message) = Discussion("a", 1, source, messages.toList())
    private fun state(discussion: Discussion?, quote: String = "") = DiscussionState(
        DiscussionTarget("a", fullText = false, quote), Discussion.Provider("codex", "test-model"), discussion,
    )
    private val discussionActions = DiscussionActions(
        { log += "question $it" }, { log += "no quote" }, { log += "send" }, { log += "stop" }, { log += "delete" },
    )

    @Test fun `only paragraphs the article has become links`() {
        val opened = mutableListOf<String>()
        val text = citations("At noon [P1], not [P9] or [p1].", setOf("P1"), Color.Red) { opened += it }
        assertEquals("At noon [P1], not [P9] or [p1].", text.text)
        val link = text.getLinkAnnotations(0, text.length).single()
        assertEquals("[P1]", text.text.substring(link.start, link.end))
        (link.item as LinkAnnotation.Clickable).run { linkInteractionListener!!.onClick(this) }
        assertEquals(listOf("P1"), opened)
    }

    @Test @Config(qualifiers = "w411dp-h891dp") fun `a new discussion says what it shares and takes a question`() {
        var state by mutableStateOf(state(discussion(), quote = "at noon"))
        compose.setContent { PaperTheme(Appearance.Light, false) { DiscussionView(state, discussionActions) } }
        compose.onNodeWithText("Codex worker · test-model").assertIsDisplayed()
        compose.onNodeWithText("Sending shares the article and this conversation with your Codex worker.").assertIsDisplayed()
        compose.onNodeWithContentDescription("Remove passage").performClick()
        compose.onNodeWithContentDescription("Send").assertIsNotEnabled()
        state = state.copy(question = "When?")
        compose.onNodeWithContentDescription("Send").assertIsEnabled().performClick()
        state = state.copy(question = "x".repeat(4_001))
        compose.onNodeWithContentDescription("Send").assertIsNotEnabled()
        compose.onNodeWithText("Use up to 4,000 characters for your question and 6,000 for the passage.").assertIsDisplayed()
        assertEquals(listOf("no quote", "send"), log)
    }

    @Test fun `an answer can be stopped, and deleting asks first`() {
        val question = Discussion.Message("1", "user", "When?", "complete", quote = "tide")
        val answer = Discussion.Message("2", "assistant", "At noon", "running")
        var state by mutableStateOf(state(discussion(question, answer)))
        compose.setContent { PaperTheme(Appearance.Light, false) { DiscussionView(state, discussionActions) } }
        compose.onNodeWithText("At noon").assertIsDisplayed()
        compose.onNodeWithContentDescription("Delete discussion").assertIsNotEnabled()
        compose.onNodeWithText("Stop").performClick()
        state = state(discussion(question, answer.copy(status = "error", error = "The model didn't answer."))).copy(reconnecting = true)
        compose.onNodeWithText("The model didn't answer.").assertIsDisplayed()
        compose.onNodeWithText("Reconnecting to Paper").assertIsDisplayed()
        compose.onNodeWithContentDescription("Delete discussion").performClick()
        compose.onNodeWithText("Delete").performClick()
        assertEquals(listOf("stop", "delete"), log)
    }
}
