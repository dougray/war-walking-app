package com.warwalking.app.service

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

enum class WalkPhase { IDLE, WALKING, SAVING }

/** Why the live step card shows (or doesn't show) a number. */
enum class StepTracking {
    /** No walk running yet, so nothing has been checked. */
    UNKNOWN,
    COUNTING,
    /** Android 10+ needs the Physical activity permission for the step counter. */
    NO_PERMISSION,
    /** The phone has no hardware step counter. */
    NO_SENSOR,
}

data class WalkStatus(
    val phase: WalkPhase = WalkPhase.IDLE,
    val startedAtMillis: Long? = null,
    val apCount: Int = 0,
    val liveSteps: Int = 0,
    val stepTracking: StepTracking = StepTracking.UNKNOWN,
    /** Unique transmitters per band this walk, phone and Pi scanner merged. */
    val bandCounts: Map<com.warwalking.app.scanner.RadioBand, Int> = emptyMap(),
    val distanceM: Double = 0.0,
    /** Rows logged from the Pi scanner this walk. */
    val scannerRows: Int = 0,
    /** A simulated scanner (hello "sim": true) was connected: this walk is test data. */
    val simulated: Boolean = false,
)

/** The outcome of saving one walk, shown once by whichever screen is visible. */
data class WalkResult(val id: Long, val message: String)

/**
 * The single source of truth for "is a walk running, and how far along is it".
 * Owned and written by [WarWalkingService]; the UI only reads it. Because it
 * lives in the process rather than in the Activity, it survives rotation and
 * Activity recreation - the dashboard simply re-collects it - and the service
 * keeps the process alive for as long as a walk is running.
 */
object WalkSessionState {
    private val _status = MutableStateFlow(WalkStatus())
    val status: StateFlow<WalkStatus> = _status.asStateFlow()

    private val _result = MutableStateFlow<WalkResult?>(null)
    val result: StateFlow<WalkResult?> = _result.asStateFlow()

    private val _summary = MutableStateFlow<Long?>(null)
    /** Id of the walk just saved, so the Walk screen can open its end-of-walk summary. */
    val summary: StateFlow<Long?> = _summary.asStateFlow()

    internal fun showSummary(sessionId: Long) { _summary.value = sessionId }

    /** Called once the summary has been opened (or dismissed). */
    fun consumeSummary() { _summary.value = null }

    /** Number of started (visible) MainActivity instances; 0 means nobody would see a snackbar. */
    @Volatile var visibleScreens: Int = 0

    internal fun update(transform: (WalkStatus) -> WalkStatus) = _status.update(transform)

    internal fun publishResult(message: String) {
        _result.value = WalkResult(System.nanoTime(), message)
    }

    /** Called by the UI once it has shown [result], so it isn't shown twice. */
    fun consumeResult(id: Long) {
        _result.update { if (it?.id == id) null else it }
    }
}
