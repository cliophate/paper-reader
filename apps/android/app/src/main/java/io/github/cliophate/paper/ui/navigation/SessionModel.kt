package io.github.cliophate.paper.ui.navigation

import androidx.lifecycle.ViewModel
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.MARK_READ_AUTOMATIC
import io.github.cliophate.paper.data.api.MARK_READ_MANUAL
import io.github.cliophate.paper.data.api.ReadingKey
import io.github.cliophate.paper.data.api.ReadingPreferences
import io.github.cliophate.paper.data.local.Appearance
import io.github.cliophate.paper.data.local.AppPreferences
import io.github.cliophate.paper.ui.library.LibraryController
import io.github.cliophate.paper.ui.reader.AppearanceActions
import io.github.cliophate.paper.ui.reader.ReaderController

/** Keeps the list and the reader alive across rotation. Their work runs in the session's scope. */
class SessionModel(val session: PaperSession) : ViewModel() {
    val list = LibraryController(session)
    val reader = ReaderController(session, list)
    private val preferences: AppPreferences get() = session.preferences

    val appearance = AppearanceActions(
        setAppearance = ::setAppearance,
        setDynamicColor = ::setDynamicColor,
        setTextSize = { size -> session.launchSafely { preferences.setTextSize(size) } },
        setLineHeight = { set(ReadingKey.LineHeight, ReadingPreferences.lineHeight(it)) },
        setColumn = { set(ReadingKey.ColumnWidth, it.value) },
        setFont = { set(ReadingKey.Font, it.value) },
    )

    fun setAppearance(value: Appearance) {
        session.launchSafely { preferences.setAppearance(value) }
    }

    fun setDynamicColor(value: Boolean) {
        session.launchSafely { preferences.setDynamicColor(value) }
    }

    fun setAutoMarkRead(value: Boolean) = set(ReadingKey.MarkRead, if (value) MARK_READ_AUTOMATIC else MARK_READ_MANUAL)

    private fun set(key: ReadingKey, value: String) {
        session.launchSafely { session.readingSettings.set(key, value) }
    }

    fun setCap(cap: Int) {
        session.launchSafely {
            preferences.setArticleCap(cap)
            session.library.setCap(cap)
        }
    }

    fun toggleFolder(id: String) {
        session.launchSafely { preferences.toggleFolder(id) }
    }

    fun syncNow() {
        session.launchSafely { session.library.refreshAll() }
    }

    fun clearOffline() {
        session.launchSafely { session.library.clear() }
    }

    fun dismissNotice() {
        session.launchSafely { session.library.dismissNotice() }
    }
}
