package io.github.cliophate.paper.data.local

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import io.github.cliophate.paper.data.api.ReadFilter
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

private val Context.preferences by preferencesDataStore("paper")

enum class Appearance(val title: String) { Light("Light"), Dark("Dark"), Black("Black"), System("System") }

/** Settings that stay on this device. The server syncs the rest. */
data class DeviceSettings(
    val appearance: Appearance = Appearance.System,
    val dynamicColor: Boolean = false,
    val textSize: Int = DEFAULT_TEXT_SIZE,
    val articleCap: Int = OfflineStore.DEFAULT_CAP,
    val readFilter: ReadFilter = ReadFilter.Unread,
    /** Folders start open, so a new one is open too. */
    val collapsedFolders: Set<String> = emptySet(),
    val showThumbnails: Boolean = false,
) {
    companion object {
        const val DEFAULT_TEXT_SIZE = 19
        val TEXT_SIZES = 14..32
    }
}

class AppPreferences(private val store: DataStore<Preferences>) {
    constructor(context: Context) : this(context.preferences)

    private val data: Flow<Preferences> = store.data.catch { error ->
        if (error is IOException) emit(emptyPreferences()) else throw error
    }

    val settings: Flow<DeviceSettings> = data.map { values ->
        val defaults = DeviceSettings()
        DeviceSettings(
            appearance = values[APPEARANCE].toEnum() ?: defaults.appearance,
            dynamicColor = values[DYNAMIC_COLOR] ?: defaults.dynamicColor,
            textSize = values[TEXT_SIZE]?.coerceIn(DeviceSettings.TEXT_SIZES) ?: defaults.textSize,
            articleCap = values[ARTICLE_CAP]?.takeIf { it in OfflineStore.CAPS } ?: defaults.articleCap,
            readFilter = values[READ_FILTER].toEnum() ?: defaults.readFilter,
            collapsedFolders = values[COLLAPSED_FOLDERS] ?: defaults.collapsedFolders,
            showThumbnails = values[THUMBNAILS] ?: defaults.showThumbnails,
        )
    }

    suspend fun setAppearance(value: Appearance) = put(APPEARANCE, value.name)
    suspend fun setDynamicColor(value: Boolean) = put(DYNAMIC_COLOR, value)
    suspend fun setTextSize(value: Int) = put(TEXT_SIZE, value.coerceIn(DeviceSettings.TEXT_SIZES))
    suspend fun setArticleCap(value: Int) = put(ARTICLE_CAP, value)
    suspend fun setShowThumbnails(value: Boolean) = put(THUMBNAILS, value)
    suspend fun setReadFilter(value: ReadFilter) = put(READ_FILTER, value.name)

    suspend fun toggleFolder(id: String) {
        store.edit {
            val collapsed = it[COLLAPSED_FOLDERS].orEmpty()
            it[COLLAPSED_FOLDERS] = if (id in collapsed) collapsed - id else collapsed + id
        }
    }

    /** Identifies this installation to the shared reading settings. */
    suspend fun deviceId(): String {
        data.first()[DEVICE]?.let { return it }
        return store.edit { if (it[DEVICE] == null) it[DEVICE] = newId() }[DEVICE]!!
    }

    suspend fun cachedMarkRead(server: String): String? = data.first()[markRead(server)]
    suspend fun cacheMarkRead(server: String, value: String) = put(markRead(server), value)

    private suspend fun <T> put(key: Preferences.Key<T>, value: T) {
        store.edit { it[key] = value }
    }

    private inline fun <reified T : Enum<T>> String?.toEnum(): T? = enumValues<T>().firstOrNull { it.name == this }

    companion object {
        private val APPEARANCE = stringPreferencesKey("appearance")
        private val DYNAMIC_COLOR = booleanPreferencesKey("dynamic-color")
        private val TEXT_SIZE = intPreferencesKey("text-size")
        private val ARTICLE_CAP = intPreferencesKey("article-cap")
        private val READ_FILTER = stringPreferencesKey("read-filter")
        private val COLLAPSED_FOLDERS = stringSetPreferencesKey("collapsed-folders")
        private val THUMBNAILS = booleanPreferencesKey("show-thumbnails")
        private val DEVICE = stringPreferencesKey("device")
        private fun markRead(server: String) = stringPreferencesKey("mark-read:$server")

        fun newId(): String = UUID.randomUUID().toString().replace("-", "")
    }
}
