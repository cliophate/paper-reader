package io.github.cliophate.paper

import android.app.Application
import android.content.Context
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.room.Room
import io.github.cliophate.paper.data.PaperSession
import io.github.cliophate.paper.data.api.PaperApi
import io.github.cliophate.paper.data.auth.FileCredentialVault
import io.github.cliophate.paper.data.auth.SessionFactory
import io.github.cliophate.paper.data.auth.SessionManager
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.data.local.AppPreferences
import io.github.cliophate.paper.data.local.ImageCache
import io.github.cliophate.paper.data.local.OfflineStore
import io.github.cliophate.paper.data.local.PaperDatabase
import io.github.cliophate.paper.data.sync.SyncWorker
import io.github.cliophate.paper.data.sync.networkAvailability
import io.github.cliophate.paper.ui.SharedLink
import io.github.cliophate.paper.ui.common.clearExports
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChangedBy
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class PaperApplication : Application() {
    val container: AppContainer by lazy { AppContainer(this) }

    override fun onCreate() {
        super.onCreate()
        container.start()
    }
}

/** The few objects that outlive a session. */
class AppContainer(private val context: Context) : SessionFactory {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val preferences = AppPreferences(context)
    val icons = ImageCache(File(context.cacheDir, "feed-icons"))
    val thumbnails = ImageCache(
        File(context.cacheDir, "thumbnails"), targetPixels = 192, maxBytes = 8L * 1024 * 1024, maxFiles = 400,
        memory = 24 * 1024 * 1024,
    )
    val sessions = SessionManager(FileCredentialVault(context), this, scope)

    /** Waits here through sign-in until a library can take it. */
    val shared = MutableStateFlow<SharedLink?>(null)

    fun start() {
        scope.launch { sessions.restore() }
        scope.launch {
            ProcessLifecycleOwner.get().lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                sessions.state.filterIsInstance<SessionState.Active>()
                    .distinctUntilChangedBy { it.session }
                    .collectLatest { active ->
                        launch { sessions.recheck() }
                        active.session.refresh()
                    }
            }
        }
    }

    /** Sign-in must finish even if the activity goes away. */
    fun launch(block: suspend () -> Unit) {
        scope.launch { block() }
    }

    override suspend fun create(api: PaperApi, onExpired: (PaperSession) -> Unit): PaperSession {
        val database = Room.databaseBuilder(context, PaperDatabase::class.java, DATABASE).build()
        return PaperSession(api, OfflineStore(database), preferences, networkAvailability(context), onExpired = onExpired)
    }

    override suspend fun wipe() = withContext(Dispatchers.IO) {
        context.deleteDatabase(DATABASE)
        icons.clear()
        thumbnails.clear()
        clearExports(context)
    }

    override fun scheduleBackgroundSync() = SyncWorker.schedule(context)
    override fun cancelBackgroundSync() = SyncWorker.cancel(context)

    private companion object {
        const val DATABASE = "library.db"
    }
}
