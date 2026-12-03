package com.warwalking.app.ui

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.training.BestEfforts
import com.warwalking.app.training.FitnessDay
import com.warwalking.app.training.FitnessModel
import com.warwalking.app.training.HeatCell
import com.warwalking.app.training.Heatmap
import com.warwalking.app.training.HrAnalysis
import com.warwalking.app.training.HrProfile
import com.warwalking.app.training.PersonalSegment
import com.warwalking.app.training.PersonalSegments
import com.warwalking.app.training.RunSummary
import com.warwalking.app.training.RunTrack
import com.warwalking.app.training.Split
import com.warwalking.app.training.Splits
import com.warwalking.app.training.Track
import com.warwalking.app.training.TrackCodec
import com.warwalking.app.training.TrackPoint
import com.warwalking.app.training.Trimp
import com.warwalking.app.training.WeekVolume
import com.warwalking.app.training.WeeklyVolume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

data class WalkAnalysis(
    val id: Long,
    val title: String,
    val startMs: Long,
    val distanceM: Double,
    val movingSeconds: Double,
    val splitsKm: List<Split>,
    val splitsMi: List<Split>,
    val hrZones: DoubleArray?,
    val avgHr: Int?,
    val load: Double,
    val loadFromHr: Boolean,
)

data class BestEffort(val label: String, val seconds: Double?, val walkId: Long?, val startMs: Long?)

data class TrainingUiState(
    val loading: Boolean = true,
    val walks: List<WalkAnalysis> = emptyList(),
    val selectedId: Long? = null,
    val fitness: List<FitnessDay> = emptyList(),
    val weeks: List<WeekVolume> = emptyList(),
    val bests: List<BestEffort> = emptyList(),
    val segments: List<PersonalSegment> = emptyList(),
    val heat: List<HeatCell> = emptyList(),
    val profile: HrProfile = HrProfile(),
    val hasTracks: Boolean = false,
) {
    val selected: WalkAnalysis? get() = walks.firstOrNull { it.id == selectedId } ?: walks.firstOrNull()
}

/** Heart-rate profile for zones and TRIMP. Plain prefs. */
object TrainingPrefs {
    private const val FILE = "training"
    fun profile(context: Context): HrProfile {
        val p = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        return HrProfile(p.getInt("max_hr", 190), p.getInt("rest_hr", 60))
    }
    fun save(context: Context, profile: HrProfile) {
        context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
            .putInt("max_hr", profile.maxHr).putInt("rest_hr", profile.restHr).apply()
    }
}

/** Everything is computed on-device from the walks in Room. */
class TrainingViewModel(context: Context) : ViewModel() {
    private val appContext = context.applicationContext
    private val _state = MutableStateFlow(TrainingUiState(profile = TrainingPrefs.profile(appContext)))
    val state: StateFlow<TrainingUiState> = _state.asStateFlow()
    private var latest: List<WalkSessionEntity> = emptyList()

    init {
        viewModelScope.launch {
            AppDatabase.get(appContext).walkSessionDao().observeAll().collectLatest { sessions ->
                latest = sessions
                recompute()
            }
        }
    }

    fun select(id: Long) = _state.update { it.copy(selectedId = id) }

    fun setProfile(profile: HrProfile) {
        TrainingPrefs.save(appContext, profile)
        _state.update { it.copy(profile = profile) }
        viewModelScope.launch { recompute() }
    }

    private suspend fun recompute() {
        val profile = _state.value.profile
        val sessions = latest.filterNot { it.simulated == true } // simulated walks aren't training
        val result = withContext(Dispatchers.Default) { analyze(sessions, profile) }
        _state.update { result.copy(selectedId = it.selectedId, profile = profile) }
    }

    private fun analyze(sessions: List<WalkSessionEntity>, profile: HrProfile): TrainingUiState {
        val zone = ZoneId.systemDefault()
        val tracks = sessions.associate { it.id to TrackCodec.decodeTrack(it.trackPoints) }
        val walks = sessions.mapNotNull { s ->
            val track = tracks[s.id].orEmpty()
            if (track.size < 2) return@mapNotNull null
            val hr = TrackCodec.decodeHr(s.hrSamples)
            val moving = s.movingSeconds ?: Track.movingSeconds(track)
            val hasHr = hr.size >= 2
            WalkAnalysis(
                id = s.id,
                title = s.title ?: java.text.SimpleDateFormat("EEE MMM d", java.util.Locale.getDefault()).format(java.util.Date(s.startTime)),
                startMs = s.startTime,
                distanceM = s.distanceM ?: Track.distance(track),
                movingSeconds = moving,
                splitsKm = Splits.compute(track),
                splitsMi = Splits.compute(track, Splits.MILE),
                hrZones = if (hasHr) HrAnalysis.timeInZones(hr, profile) else null,
                avgHr = HrAnalysis.average(hr),
                load = if (hasHr) Trimp.banister(hr, profile) else Trimp.estimate(moving),
                loadFromHr = hasHr,
            )
        }
        val today = LocalDate.now(zone)
        val loads = walks.groupBy { Instant.ofEpochMilli(it.startMs).atZone(zone).toLocalDate() }
            .mapValues { (_, w) -> w.sumOf { it.load } }
        val first = loads.keys.minOrNull()?.coerceAtMost(today.minusDays(89)) ?: today.minusDays(89)
        val fitness = FitnessModel.compute(loads, first, today).takeLast(90)

        val trackById = walks.associate { it.id to tracks[it.id].orEmpty() }
        val bests = BestEfforts.DISTANCES.map { (d, label) ->
            var best: Pair<Double, WalkAnalysis>? = null
            for (w in walks) {
                val secs = BestEfforts.fastest(trackById.getValue(w.id), d) ?: continue
                if (best == null || secs < best.first) best = secs to w
            }
            BestEffort(label, best?.first, best?.second?.id, best?.second?.startMs)
        }
        val runTracks: List<List<TrackPoint>> = walks.map { trackById.getValue(it.id) }
        return TrainingUiState(
            loading = false,
            walks = walks,
            fitness = fitness,
            weeks = WeeklyVolume.compute(walks.map { RunSummary(it.id, it.startMs, it.distanceM, it.movingSeconds) }, today, 12, zone),
            bests = bests,
            segments = PersonalSegments.find(walks.map { RunTrack(it.id, trackById.getValue(it.id)) }),
            heat = Heatmap.bins(runTracks),
            hasTracks = walks.isNotEmpty(),
        )
    }
}
