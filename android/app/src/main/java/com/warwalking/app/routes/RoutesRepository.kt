package com.warwalking.app.routes

import android.content.Context
import com.warwalking.app.BuildConfig
import com.warwalking.app.WigleCredentialStore
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.WigleCellEntity
import com.warwalking.app.data.decodeRoutePoints
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import com.warwalking.app.network.WigleHttpException
import com.warwalking.app.network.WigleRepository
import com.warwalking.app.training.TrackCodec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.FormBody
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.util.concurrent.TimeUnit
import kotlin.math.floor

class OverpassException(message: String) : IOException(message)

/**
 * Overpass API (OpenStreetMap, keyless). Usage policy: identify the app with
 * a real User-Agent, one request at a time, and cache results - street data
 * is cached on disk for 30 days in 0.05-degree tiles (~5 km), so
 * re-planning around the same area never re-downloads.
 */
class OverpassClient(private val endpoint: String = "https://overpass-api.de/api/interpreter") {
    private val http = OkHttpClient.Builder()
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(200, TimeUnit.SECONDS)
        .build()

    suspend fun query(ql: String): String = withContext(Dispatchers.IO) {
        lock.withLock {
            val req = Request.Builder().url(endpoint)
                .header("User-Agent", USER_AGENT)
                .post(FormBody.Builder().add("data", ql).build())
                .build()
            http.newCall(req).execute().use { r ->
                when {
                    r.isSuccessful -> r.body?.string() ?: throw OverpassException("Empty reply from OpenStreetMap.")
                    r.code == 429 -> throw OverpassException("OpenStreetMap's Overpass server is busy (rate limit). Try again in a minute.")
                    r.code == 504 -> throw OverpassException("OpenStreetMap's Overpass server timed out. Try a smaller area.")
                    else -> throw OverpassException("OpenStreetMap download failed (HTTP ${r.code}).")
                }
            }
        }
    }

    companion object {
        private val lock = Mutex()
        val USER_AGENT = "WarWalker-Android/${BuildConfig.VERSION_NAME} (open-source war-walking app; OSM data via Overpass)"
    }
}

/** Street networks (Overpass, disk-cached), the user's scanned tracks, and the WiGLE density cache. */
class RoutesRepository(context: Context, private val overpass: OverpassClient = OverpassClient()) {
    private val appContext = context.applicationContext
    private val cacheDir = File(appContext.filesDir, "osm").apply { mkdirs() }

    companion object {
        const val TILE_DEG = 0.05
        private const val MAX_AGE_MS = 30L * 24 * 60 * 60 * 1000
        private const val WIGLE_DAILY_BUDGET = 25
        private const val PREFS = "routes_prefs"
    }

    private fun fresh(f: File) = f.exists() && System.currentTimeMillis() - f.lastModified() < MAX_AGE_MS

    private suspend fun cached(name: String, ql: () -> String): String {
        val f = File(cacheDir, name)
        if (fresh(f)) return withContext(Dispatchers.IO) { f.readText() }
        val json = overpass.query(ql())
        if (OverpassParser.runtimeError(json) != null) {
            throw OverpassException("OpenStreetMap's Overpass server couldn't finish that request. Try again in a minute.")
        }
        if (OverpassParser.cacheable(json)) withContext(Dispatchers.IO) { f.writeText(json) }
        return json
    }

    /** Walkable network covering a circle around [center]. */
    suspend fun networkAround(center: LatLon, radiusM: Double, onProgress: (String) -> Unit = {}): StreetNetwork {
        val box = BBox.around(center, radiusM)
        val tiles = ArrayList<Pair<Long, Long>>()
        for (ty in floor(box.south / TILE_DEG).toLong()..floor(box.north / TILE_DEG).toLong())
            for (tx in floor(box.west / TILE_DEG).toLong()..floor(box.east / TILE_DEG).toLong()) tiles += ty to tx
        val ways = ArrayList<OsmWay>()
        tiles.forEachIndexed { i, (ty, tx) ->
            onProgress("Loading OpenStreetMap streets (${i + 1}/${tiles.size})...")
            val tileBox = BBox(ty * TILE_DEG, tx * TILE_DEG, (ty + 1) * TILE_DEG, (tx + 1) * TILE_DEG)
            val json = cached("tile_${ty}_$tx.json") { OverpassQueries.walkableWays(tileBox) }
            ways += withContext(Dispatchers.Default) { OverpassParser.parseWays(json) }
        }
        return withContext(Dispatchers.Default) { StreetNetwork.build(ways) }
    }

    suspend fun cityNetwork(area: OsmArea): StreetNetwork {
        val json = cached("city_${area.areaId}.json") { OverpassQueries.walkableWaysInArea(area.areaId) }
        return withContext(Dispatchers.Default) { StreetNetwork.build(OverpassParser.parseWays(json)) }
    }

    suspend fun citiesAt(p: LatLon): List<OsmArea> = OverpassParser.parseAreas(overpass.query(OverpassQueries.areasAt(p)))

    suspend fun citiesNamed(name: String): List<OsmArea> = OverpassParser.parseAreas(overpass.query(OverpassQueries.areasNamed(name)))

    /** Every walk's track (scanning was on for the whole walk). Older walks without timestamps use their route sketch. */
    suspend fun scannedTracks(): List<List<TrackSample>> = withContext(Dispatchers.IO) {
        // Simulated walks (invented GPS) never count as covered streets.
        AppDatabase.get(appContext).walkSessionDao().getAll().filterNot { it.simulated == true }.mapNotNull { s ->
            val track = TrackCodec.decodeTrack(s.trackPoints)
            val samples = if (track.isNotEmpty()) {
                track.map { TrackSample(it.lat, it.lon, it.timeMs) }
            } else {
                s.decodeRoutePoints().map { TrackSample(it.first, it.second, s.endTime) }
            }
            samples.takeIf { it.isNotEmpty() && s.apDiscovered > 0 }
        }
    }

    // --- WiGLE density (user's own key, free tier, cached) ---------------------

    private val prefs get() = appContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun budgetLeft(): Int {
        val today = LocalDate.now().toString()
        if (prefs.getString("wigle_day", null) != today) prefs.edit().putString("wigle_day", today).putInt("wigle_used", 0).apply()
        return WIGLE_DAILY_BUDGET - prefs.getInt("wigle_used", 0)
    }

    private fun spend(all: Boolean = false) {
        prefs.edit().putInt("wigle_used", if (all) WIGLE_DAILY_BUDGET else prefs.getInt("wigle_used", 0) + 1).apply()
    }

    /**
     * Cached WiGLE cells for [network]'s area; fetches up to the daily budget
     * of missing cells nearest [center]. Returns (cells, note for the user).
     */
    suspend fun wigleCells(network: StreetNetwork, center: LatLon): Pair<Map<String, WigleCell>, String?> {
        val keys = network.segments.map { WigleGrid.key(com.warwalking.app.geo.Geo.pointAlong(it.points, it.lengthM / 2)) }.distinct()
        val dao = AppDatabase.get(appContext).wigleCellDao()
        val have = withContext(Dispatchers.IO) { keys.chunked(500).flatMap { dao.get(it) } }.associateBy { it.key }
        val name = WigleCredentialStore.getApiName(appContext)
        val token = WigleCredentialStore.getApiToken(appContext)
        var note: String? = null
        val missing = keys.filter { it !in have }.sortedBy { k ->
            val (sw, ne) = WigleGrid.bounds(k)
            com.warwalking.app.geo.Geo.distance(center, LatLon((sw.lat + ne.lat) / 2, (sw.lon + ne.lon) / 2))
        }
        val fetched = HashMap<String, WigleCellEntity>()
        if (missing.isNotEmpty()) {
            if (name.isNullOrBlank() || token.isNullOrBlank()) {
                note = "Add your WiGLE API key in Settings to use WiGLE density."
            } else {
                val repo = WigleRepository()
                for (k in missing) {
                    if (budgetLeft() <= 0) { note = "WiGLE lookups for today are used up; the map fills in more tomorrow."; break }
                    val (sw, ne) = WigleGrid.bounds(k)
                    val result = repo.searchArea(name, token, sw.lat, sw.lon, ne.lat, ne.lon)
                    spend()
                    val body = result.getOrElse { e ->
                        if (e is WigleHttpException && e.code == 429) { spend(all = true); note = "WiGLE's daily search limit was reached." }
                        null
                    } ?: break
                    val days = body.results.orEmpty().mapNotNull { parseDay(it.lastupdt ?: it.lasttime) }.sorted()
                    val cell = WigleCellEntity(k, body.totalResults, days.getOrNull(days.size / 2), System.currentTimeMillis())
                    withContext(Dispatchers.IO) { dao.upsert(cell) }
                    fetched[k] = cell
                }
            }
            val known = have.size + fetched.size
            if (note == null && known < keys.size) note = "WiGLE density known for $known of ${keys.size} areas."
        }
        val all = (have + fetched).mapValues { (_, c) -> WigleCell(c.key, c.total, c.medianLastSeenEpochDay) }
        return all to note
    }

    private fun parseDay(s: String?): Long? = s?.takeIf { it.length >= 10 }?.substring(0, 10)
        ?.let { runCatching { LocalDate.parse(it).toEpochDay() }.getOrNull() }

}
