package com.warwalking.app.ui

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.warwalking.app.WigleCredentialStore
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.network.UploadOutcome
import com.warwalking.app.network.WalkUploader
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** Reads straight from the on-device Room database; the network is only used for "Upload to WiGLE". */
class HistoryViewModel(context: Context) : ViewModel() {
    private val appContext = context.applicationContext
    private val dao = AppDatabase.get(appContext).walkSessionDao()
    private val uploader = WalkUploader(appContext)

    val sessions: StateFlow<List<WalkSessionEntity>> = dao.observeAll()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    val signedIn: StateFlow<Boolean?> = WigleCredentialStore.signedIn(appContext)

    /** Session ids with an upload in flight (service or here), so buttons can show progress. */
    val uploading: StateFlow<Set<Long>> = com.warwalking.app.network.UploadTracker.uploading

    private val _checking = MutableStateFlow(false)
    /** True while WiGLE's transaction log is being checked for processed results. */
    val checking: StateFlow<Boolean> = _checking.asStateFlow()

    val stravaConnected: StateFlow<Boolean> = com.warwalking.app.strava.StravaStore.state(appContext)
        .let { flow -> kotlinx.coroutines.flow.MutableStateFlow(flow.value.connected).also { out ->
            viewModelScope.launch { flow.collect { out.value = it.connected } }
        } }

    private val _stravaBusy = MutableStateFlow<Set<Long>>(emptySet())
    val stravaBusy: StateFlow<Set<Long>> = _stravaBusy.asStateFlow()

    init {
        // Picks up "new to WiGLE" counts for recent uploads (and updates Strava descriptions).
        viewModelScope.launch { runCatching { com.warwalking.app.network.WigleFollowUp.run(appContext) } }
    }

    fun sendToStrava(session: WalkSessionEntity) {
        if (session.id in _stravaBusy.value) return
        _stravaBusy.update { it + session.id }
        viewModelScope.launch {
            try {
                val current = dao.getById(session.id) ?: return@launch
                com.warwalking.app.strava.StravaUploader(appContext).upload(current)
            } finally {
                _stravaBusy.update { it - session.id }
            }
        }
    }

    fun renameSession(session: WalkSessionEntity, newTitle: String?) {
        viewModelScope.launch {
            dao.update(session.copy(title = newTitle))
        }
    }

    /** Deletes the walk's row and its local files (see WalkDeleter); [onDone] runs on the main thread. */
    fun deleteWalk(session: WalkSessionEntity, onDone: () -> Unit = {}) {
        viewModelScope.launch {
            com.warwalking.app.storage.WalkDeleter.delete(appContext, session)
            onDone()
        }
    }

    fun upload(session: WalkSessionEntity) {
        if (session.id in uploading.value) return
        viewModelScope.launch { uploadNow(session.id, userAsked = true) }
    }

    private suspend fun uploadNow(id: Long, userAsked: Boolean) {
        // Re-read so a rename made meanwhile isn't overwritten.
        val current = dao.getById(id) ?: return
        when (uploader.upload(current, userAsked)) {
            UploadOutcome.NoScanFile ->
                dao.update(current.copy(csvPath = null, syncError = "This walk's scan file is no longer on the phone."))
            else -> Unit // Uploaded / Failed / NoCredentials / WaitingForWifi are recorded or shown by the card
        }
    }

    private var uploadAllRunning = false

    /** History "Uploads" card: sends every walk still waiting or failed, oldest first, one at a time. */
    fun uploadAll() {
        if (uploadAllRunning) return
        uploadAllRunning = true
        viewModelScope.launch {
            try {
                for (s in com.warwalking.app.network.UploadQueue.uploadable(dao.getAll(), uploading.value)) uploadNow(s.id, userAsked = true)
            } finally {
                uploadAllRunning = false
            }
        }
    }

    /**
     * App start: walks that were only waiting (Wi-Fi-only, or saved before the
     * key was added) go up on their own when allowed. Failed ones wait for Retry.
     */
    fun autoUploadWaiting() {
        if (!WigleCredentialStore.hasCredentials(appContext)) return
        viewModelScope.launch {
            com.warwalking.app.network.UploadQueue.autoUploadable(dao.getAll())
                .forEach { uploadNow(it.id, userAsked = false) }
        }
    }

    /** Asks WiGLE's transaction log whether recent uploads have been processed. */
    fun checkWigle() {
        if (_checking.value) return
        _checking.value = true
        viewModelScope.launch {
            try { runCatching { com.warwalking.app.network.WigleFollowUp.run(appContext) } } finally { _checking.value = false }
        }
    }
}
