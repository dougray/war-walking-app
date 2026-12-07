package com.warwalking.app.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import androidx.core.content.ContextCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.routes.Completion
import com.warwalking.app.routes.Coverage
import com.warwalking.app.routes.Freshness
import com.warwalking.app.routes.OsmArea
import com.warwalking.app.routes.PlannedRoute
import com.warwalking.app.routes.RouteFinder
import com.warwalking.app.routes.RouteMode
import com.warwalking.app.routes.RoutesRepository
import com.warwalking.app.routes.SegmentCoverage
import com.warwalking.app.routes.StreetNetwork
import com.warwalking.app.scanner.ScannerCommand
import com.warwalking.app.scanner.StreetsBudget
import com.warwalking.app.scanner.ScannerLink
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.LocalDate
import kotlin.random.Random

data class StreetsView(val network: StreetNetwork, val coverage: List<SegmentCoverage>, val completion: Completion)

data class RoutesUiState(
    val busy: String? = null,
    val error: String? = null,
    val note: String? = null,
    val start: LatLon? = null,
    val targetKm: Float = 5f,
    val mode: RouteMode = RouteMode.FRESH_FOR_ME,
    val area: StreetsView? = null,
    val route: PlannedRoute? = null,
    val sentToScanner: Boolean = false,
    val cities: List<OsmArea> = emptyList(),
    val city: OsmArea? = null,
    val cityView: StreetsView? = null,
    val showCity: Boolean = false,
)

class RoutesViewModel(context: Context) : ViewModel() {
    private val appContext = context.applicationContext
    private val repo = RoutesRepository(appContext)
    private val _state = MutableStateFlow(RoutesUiState(start = lastKnownLocation()))
    val state: StateFlow<RoutesUiState> = _state.asStateFlow()
    private var job: Job? = null

    @SuppressLint("MissingPermission")
    private fun lastKnownLocation(): LatLon? {
        val granted = ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!granted) return null
        val lm = appContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER)
            .mapNotNull { runCatching { lm.getLastKnownLocation(it) }.getOrNull() }
            .maxByOrNull { it.time }?.let { LatLon(it.latitude, it.longitude) }
    }

    fun useMyLocation() {
        val here = lastKnownLocation()
        if (here == null) _state.update { it.copy(error = "No location yet. Long-press the map to set a start.") }
        else _state.update { it.copy(start = here, error = null) }
    }

    /** One-tap loop from here: [km], fresh streets for me, start at my location. */
    fun quickPick(km: Float) {
        _state.update { it.copy(targetKm = km, mode = RouteMode.FRESH_FOR_ME, showCity = false) }
        if (_state.value.start == null) useMyLocation()
        findRoute() // says "Set a start point first." if there is still no start
    }

    fun setStart(p: LatLon) = _state.update { it.copy(start = p, route = null, error = null) }
    fun setTarget(km: Float) = _state.update { it.copy(targetKm = km) }
    fun setMode(mode: RouteMode) = _state.update { it.copy(mode = mode) }
    fun showCity(show: Boolean) = _state.update { it.copy(showCity = show) }
    fun clearRoute() = _state.update { it.copy(route = null, sentToScanner = false) }
    fun dismissError() = _state.update { it.copy(error = null) }

    private fun launchTask(label: String, block: suspend () -> Unit) {
        job?.cancel()
        job = viewModelScope.launch {
            _state.update { it.copy(busy = label, error = null) }
            try {
                block()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Something went wrong.") }
            } finally {
                _state.update { it.copy(busy = null) }
            }
        }
    }

    /** Loads streets around the start, computes your coverage, and plans a loop. */
    fun findRoute() {
        val s = _state.value
        val start = s.start ?: run { _state.update { it.copy(error = "Set a start point first.") }; return }
        val target = s.targetKm * 1000.0
        launchTask("Loading OpenStreetMap streets...") {
            val network = repo.networkAround(start, target / 2 + 400) { msg -> _state.update { it.copy(busy = msg) } }
            if (network.segments.isEmpty()) throw IllegalStateException("No walkable streets found here in OpenStreetMap.")
            _state.update { it.copy(busy = "Checking which streets you've scanned...") }
            val coverage = withContext(Dispatchers.Default) { Coverage.compute(network, repo.scannedTracks()) }
            val completion = Coverage.completion(network, coverage)
            _state.update { it.copy(area = StreetsView(network, coverage, completion)) }

            var note: String? = null
            val wigle = if (s.mode == RouteMode.FRESH_FOR_ME) emptyMap() else {
                _state.update { it.copy(busy = "Looking up WiGLE density...") }
                repo.wigleCells(network, start).also { note = it.second }.first
            }
            _state.update { it.copy(busy = "Planning a ${"%.1f".format(s.targetKm)} km loop...") }
            val route = withContext(Dispatchers.Default) {
                val fresh = Freshness.scores(network, coverage, s.mode, wigle, LocalDate.now().toEpochDay())
                RouteFinder(network, fresh).find(start, target, random = Random(System.nanoTime()))
            } ?: throw IllegalStateException("Couldn't build a loop from here. Try another start point or distance.")
            _state.update { it.copy(route = route, note = note, sentToScanner = false) }
            sendToScanner()
        }
    }

    /** Sends the route (map + turns) and nearby scanned/fresh streets to the Pi's e-ink. */
    fun sendToScanner() {
        val s = _state.value
        val route = s.route ?: return
        val area = s.area ?: return
        val name = "${s.mode.label} ${"%.1f".format(route.lengthM / 1000)} km"
        val pts = thin(route.points, 400)
        ScannerLink.send(ScannerCommand.Route(name, pts.map { it.lat to it.lon }, route.turns))
        val start = s.start ?: route.points.first()
        // Nearest first, so StreetsBudget drops the farthest if the line is too big.
        val near = area.network.segments.indices
            .map { i -> i to Geo.distance(start, area.network.segments[i].points.first()) }
            .filter { it.second < route.lengthM / 2 + 300 }
            .sortedBy { it.second }
            .map { it.first }
        fun lines(covered: Boolean) = near.filter { area.coverage[it].covered == covered }
            .take(250).map { i -> thin(area.network.segments[i].points, 6).map { it.lat to it.lon } }
        ScannerLink.send(StreetsBudget.fit(scanned = lines(true), fresh = lines(false)))
        _state.update { it.copy(sentToScanner = true) }
    }

    private fun thin(points: List<LatLon>, max: Int): List<LatLon> {
        if (points.size <= max) return points
        val step = points.size.toDouble() / (max - 1)
        return (0 until max - 1).map { points[(it * step).toInt()] } + points.last()
    }

    fun findCitiesHere() {
        val p = _state.value.start ?: lastKnownLocation() ?: run {
            _state.update { it.copy(error = "Set a start point (long-press the map) to find your city.") }; return
        }
        launchTask("Finding the city here...") {
            val cities = repo.citiesAt(p)
            _state.update { it.copy(cities = cities, error = if (cities.isEmpty()) "No city boundary found here in OpenStreetMap." else null) }
        }
    }

    fun searchCities(name: String) {
        if (name.isBlank()) return
        launchTask("Searching OpenStreetMap for \"$name\"...") {
            val cities = repo.citiesNamed(name.trim())
            _state.update { it.copy(cities = cities, error = if (cities.isEmpty()) "No city called \"$name\" found." else null) }
        }
    }

    fun selectCity(area: OsmArea) {
        launchTask("Loading every street in ${area.name} (big cities take a minute)...") {
            val network = repo.cityNetwork(area)
            _state.update { it.copy(busy = "Checking which streets you've scanned...") }
            val coverage = withContext(Dispatchers.Default) { Coverage.compute(network, repo.scannedTracks()) }
            _state.update {
                it.copy(city = area, cityView = StreetsView(network, coverage, Coverage.completion(network, coverage)), showCity = true, cities = emptyList())
            }
        }
    }
}
