package com.warwalking.app.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.map.Targets
import com.warwalking.app.routes.Coverage
import com.warwalking.app.routes.PlannedRoute
import com.warwalking.app.routes.RoutesRepository
import com.warwalking.app.service.LiveMapState
import com.warwalking.app.service.PhoneFix
import com.warwalking.app.service.LiveFixChooser
import com.warwalking.app.service.SimulatedWalk
import com.warwalking.app.service.WalkPhase
import com.warwalking.app.service.WalkSessionState
import com.warwalking.app.scanner.ScannerLink
import com.warwalking.app.map.FixPreference
import com.warwalking.app.map.MapPrefs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Nearby OSM streets split into scanned (by any earlier walk) and fresh. */
data class NearbyStreetLines(val center: LatLon, val scanned: List<List<LatLon>>, val fresh: List<List<LatLon>>)

/**
 * Loads walkable OSM streets around the walker (Overpass, keyless, disk-cached
 * 30 days per tile by [RoutesRepository]) and marks which ones earlier walks
 * covered. Reloads only after moving ~500 m; one load at a time; on failure
 * waits 2 minutes before trying again, so Overpass is never hammered.
 */
object NearbyStreets {
    private const val RADIUS_M = 700.0
    private const val RELOAD_AFTER_M = 500.0
    private const val RETRY_MS = 120_000L
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _lines = MutableStateFlow<NearbyStreetLines?>(null)
    val lines: StateFlow<NearbyStreetLines?> = _lines.asStateFlow()
    @Volatile private var loading = false
    @Volatile private var lastFailMs = 0L

    fun ensure(context: Context, here: LatLon) {
        val cur = _lines.value
        if (loading || (cur != null && Geo.distance(cur.center, here) < RELOAD_AFTER_M)) return
        if (System.currentTimeMillis() - lastFailMs < RETRY_MS) return
        loading = true
        val app = context.applicationContext
        scope.launch {
            try {
                val repo = RoutesRepository(app)
                val network = repo.networkAround(here, RADIUS_M)
                val coverage = withContext(Dispatchers.Default) { Coverage.compute(network, repo.scannedTracks()) }
                val scanned = ArrayList<List<LatLon>>()
                val fresh = ArrayList<List<LatLon>>()
                network.segments.forEachIndexed { i, seg ->
                    if (coverage[i].covered) scanned += seg.points else fresh += seg.points
                }
                _lines.value = NearbyStreetLines(here, scanned, fresh)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                lastFailMs = System.currentTimeMillis()
            } finally {
                loading = false
            }
        }
    }
}

fun hasFineLocation(context: Context) =
    ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

fun hasAnyLocation(context: Context) = hasFineLocation(context) ||
    ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

fun Location.toPhoneFix() = PhoneFix(
    latitude, longitude,
    if (hasAccuracy()) accuracy.toDouble() else null,
    if (hasSpeed()) speed.toDouble() else null,
    if (hasBearing()) bearing.toDouble() else null,
    time,
)

/**
 * Between walks the service isn't running, so the Walk screen listens for
 * the phone's fix itself while it is visible (stops when it leaves).
 */
@SuppressLint("MissingPermission")
@Composable
fun IdleLocationFeed(enabled: Boolean, permissionKey: Any?) {
    val context = LocalContext.current
    DisposableEffect(enabled, permissionKey) {
        if (!enabled || !hasAnyLocation(context)) return@DisposableEffect onDispose { }
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val listener = LocationListener { LiveMapState.setPhoneFix(it.toPhoneFix()) }
        val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).filter { runCatching { lm.isProviderEnabled(it) }.getOrDefault(false) }
        if (LiveMapState.phoneFix.value == null) {
            providers.mapNotNull { runCatching { lm.getLastKnownLocation(it) }.getOrNull() }.maxByOrNull { it.time }
                ?.let { LiveMapState.setPhoneFix(it.toPhoneFix()) }
        }
        providers.forEach { runCatching { lm.requestLocationUpdates(it, 2_000L, 0f, listener, Looper.getMainLooper()) } }
        onDispose { runCatching { lm.removeUpdates(listener) } }
    }
}

/**
 * The live walk's map frame, rebuilt at most once a second (targets are
 * re-estimated off the main thread only when new rows arrived).
 */
@Composable
fun rememberLiveFrame(route: PlannedRoute?, streets: Boolean): State<MapFrame> {
    val context = LocalContext.current
    val nearby by NearbyStreets.lines.collectAsState()
    return produceState(MapFrame(), route, streets, nearby) {
        var lastVersion = -1L
        var targets = emptyList<com.warwalking.app.map.Target>()
        while (isActive) {
            val snap = LiveMapState.snapshot()
            if (snap.version != lastVersion) {
                lastVersion = snap.version
                targets = withContext(Dispatchers.Default) { Targets.build(snap.sightings) }
            }
            // Follow whichever fix is geotagging rows: the Pi scanner's when the
            // phone has none (indoors) or the scanner is preferred, else the phone's.
            val scanner = ScannerLink.state.value
            val walking = WalkSessionState.status.value
            val live = LiveFixChooser.choose(
                phone = LiveMapState.phoneFix.value,
                scanner = LiveFixChooser.scannerFix(scanner),
                geotag = LiveMapState.geotag.value.takeIf { walking.phase == WalkPhase.WALKING },
                preferPhone = MapPrefs.settings(context).value.fixPreference == FixPreference.PHONE,
                simulated = walking.simulated || SimulatedWalk.isSim(scanner),
                nowMs = System.currentTimeMillis(),
            )
            val me = live?.fix
            if (streets && me != null) NearbyStreets.ensure(context, me.position)
            value = MapFrame(
                me = me,
                meSource = live?.source,
                track = snap.track,
                targets = targets,
                sightings = snap.sightings,
                scanned = if (streets) nearby?.scanned.orEmpty() else emptyList(),
                fresh = if (streets) nearby?.fresh.orEmpty() else emptyList(),
                route = route?.points.orEmpty(),
            )
            delay(1_000L)
        }
    }
}
