package com.warwalking.app.service

import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.Sighting
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The phone's own GPS fix. */
data class PhoneFix(
    val lat: Double,
    val lon: Double,
    val accuracyM: Double?,
    val speedMps: Double?,
    val bearing: Double?,
    val timeMs: Long,
) {
    val position get() = LatLon(lat, lon)
    /** Speed/heading are only worth showing when actually moving. */
    val moving: Boolean get() = (speedMps ?: 0.0) >= 0.5
}

/** Which device's fix the most recent logged row was geotagged with. */
enum class GeotagSource { PHONE, SCANNER }

/** Copy of the live map data, taken by the map about once a second. */
data class LiveMapSnapshot(
    val version: Long,
    val sightings: List<Sighting>,
    /** The walk's track as [TrackChooser] picks it: the scanner's on a simulated walk or when the phone has none. */
    val track: List<LatLon>,
)

/**
 * In-process live map data for the Walk screen: the phone's fix (also fed
 * between walks by the Walk screen's own location listener), this walk's
 * track and geotagged sightings. Same pattern as [LiveScanState]: in memory
 * only; the saved copy is the per-walk sightings file.
 */
object LiveMapState {
    private val _phoneFix = MutableStateFlow<PhoneFix?>(null)
    val phoneFix: StateFlow<PhoneFix?> = _phoneFix.asStateFlow()

    private val _geotag = MutableStateFlow<GeotagSource?>(null)
    val geotag: StateFlow<GeotagSource?> = _geotag.asStateFlow()

    private val lock = Any()
    private val sightings = ArrayList<Sighting>()
    private val track = ArrayList<LatLon>()
    private val scannerTrack = ArrayList<LatLon>()
    private var simulated = false
    @Volatile private var version = 0L
    private var cached: LiveMapSnapshot? = null

    /** Debug demo only: stops real location updates from replacing the demo's made-up fix. */
    @Volatile var demo: Boolean = false

    fun setPhoneFix(fix: PhoneFix, fromDemo: Boolean = false) {
        if (demo && !fromDemo) return
        _phoneFix.value = fix
    }

    fun setGeotag(source: GeotagSource) { if (_geotag.value != source) _geotag.value = source }

    fun addSighting(s: Sighting) = synchronized(lock) { sightings.add(s); version++ }

    fun addTrackPoint(p: LatLon) = synchronized(lock) { track.add(p); version++ }

    /** The Pi scanner's own GPS track (its `status` fixes) this walk. */
    fun addScannerTrackPoint(p: LatLon) = synchronized(lock) { scannerTrack.add(p); version++ }

    fun setSimulated(value: Boolean) = synchronized(lock) { if (simulated != value) { simulated = value; version++ } }

    fun clear() = synchronized(lock) {
        sightings.clear(); track.clear(); scannerTrack.clear(); simulated = false; version++
        _geotag.value = null
    }

    /** Cheap when nothing changed (same object returned). */
    fun snapshot(): LiveMapSnapshot = synchronized(lock) {
        cached?.takeIf { it.version == version } ?: LiveMapSnapshot(version, sightings.toList(), TrackChooser.choose(track, scannerTrack, simulated).toList()).also { cached = it }
    }
}
