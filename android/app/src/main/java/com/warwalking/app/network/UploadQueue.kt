package com.warwalking.app.network

import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.isSimulated
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** Where one walk's WiGLE upload stands. */
enum class UploadState {
    /** Recorded with a simulated scanner: test data, never uploaded. */
    SIMULATED,
    /** No networks were found: nothing to upload. */
    NOTHING,
    /** Older walk whose scan data wasn't kept. */
    NOT_KEPT,
    /** Scan data waits on the phone, but there's no WiGLE key yet. */
    NEEDS_KEY,
    /** Waiting to upload (e.g. Wi-Fi-only uploads and no Wi-Fi yet). */
    WAITING,
    UPLOADING,
    /** The last attempt failed; scan data is kept for a retry. */
    FAILED,
    /** WiGLE accepted the file (transaction id); results not processed yet. */
    UPLOADED,
    /** WiGLE processed it: "new to WiGLE" is known. */
    PROCESSED,
}

/** Pure rules for the upload queue (History "Uploads" card, end-of-walk WiGLE section). Unit tested. */
object UploadQueue {
    fun state(session: WalkSessionEntity, uploading: Boolean, hasKey: Boolean): UploadState = when {
        session.isSimulated -> UploadState.SIMULATED
        session.wigleTransId != null -> if (session.newToWigle != null) UploadState.PROCESSED else UploadState.UPLOADED
        uploading -> UploadState.UPLOADING
        session.csvPath != null -> when {
            session.syncError != null -> UploadState.FAILED
            !hasKey -> UploadState.NEEDS_KEY
            else -> UploadState.WAITING
        }
        session.apDiscovered == 0 -> UploadState.NOTHING
        else -> UploadState.NOT_KEPT
    }

    data class Summary(val waiting: Int, val failed: Int, val uploading: Int, val needsKey: Int, val simulated: Int = 0) {
        val pending: Int get() = waiting + failed + needsKey
        val isEmpty: Boolean get() = pending == 0 && uploading == 0
    }

    fun summary(sessions: List<WalkSessionEntity>, uploadingIds: Set<Long>, hasKey: Boolean): Summary {
        var waiting = 0; var failed = 0; var uploading = 0; var needsKey = 0; var simulated = 0
        for (s in sessions) when (state(s, s.id in uploadingIds, hasKey)) {
            UploadState.WAITING -> waiting++
            UploadState.FAILED -> failed++
            UploadState.UPLOADING -> uploading++
            UploadState.NEEDS_KEY -> needsKey++
            UploadState.SIMULATED -> simulated++
            else -> Unit
        }
        return Summary(waiting, failed, uploading, needsKey, simulated)
    }

    /** Walks "Upload all now" sends, oldest first. */
    fun uploadable(sessions: List<WalkSessionEntity>, uploadingIds: Set<Long>): List<WalkSessionEntity> =
        sessions.filter { it.csvPath != null && it.wigleTransId == null && it.id !in uploadingIds && !it.isSimulated }
            .sortedBy { it.startTime }

    /** Walks that go up on their own at app start: only waiting (not failed), never simulated. */
    fun autoUploadable(sessions: List<WalkSessionEntity>): List<WalkSessionEntity> =
        sessions.filter { it.csvPath != null && it.wigleTransId == null && it.syncError == null && !it.isSimulated }
            .sortedBy { it.startTime }
}

/** Session ids with a WiGLE upload in flight, shared by the service, History and the walk summary. */
object UploadTracker {
    private val _uploading = MutableStateFlow<Set<Long>>(emptySet())
    val uploading: StateFlow<Set<Long>> = _uploading.asStateFlow()

    /** False if [id] is already uploading. */
    fun begin(id: Long): Boolean {
        var started = false
        _uploading.update { if (id in it) it else { started = true; it + id } }
        return started
    }

    fun end(id: Long) = _uploading.update { it - id }
}
