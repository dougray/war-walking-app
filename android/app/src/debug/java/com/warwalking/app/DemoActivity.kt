package com.warwalking.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import com.warwalking.app.data.AppDatabase
import com.warwalking.app.data.STEP_SOURCE_HEALTH_CONNECT
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.encodeRoutePoints
import com.warwalking.app.scanner.RadioBand
import com.warwalking.app.service.LiveScanEntry
import com.warwalking.app.service.LiveMapState
import com.warwalking.app.service.PhoneFix
import com.warwalking.app.service.GeotagSource
import com.warwalking.app.map.Sighting
import com.warwalking.app.map.SightingStore
import com.warwalking.app.storage.RunLog
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.service.LiveScanState
import com.warwalking.app.service.StepTracking
import com.warwalking.app.service.WalkPhase
import com.warwalking.app.service.WalkSessionState
import com.warwalking.app.training.TrackCodec
import com.warwalking.app.training.TrackPoint
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.cos
import kotlin.math.sin
import kotlin.random.Random

/**
 * DEBUG BUILDS ONLY (src/debug). Fills the UI with made-up data so every tab
 * can be screenshotted on an emulator without a real walk, WiGLE account or
 * Pi scanner:
 *
 *   adb shell am start -n com.warwalking.app/.DemoActivity            # live walk + demo history
 *   adb shell am start -n com.warwalking.app/.DemoActivity --ez idle true
 *   ... --ei summary 2      # also open the end-of-walk summary for demo walk #2 (0-4)
 *   ... --ez wigle true     # made-up WiGLE account stats on Profile
 *
 * Demo walks are only inserted into an empty database. Nothing here ships in
 * release builds.
 */
class DemoActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val idle = intent.getBooleanExtra("idle", false)
        val summary = intent.getIntExtra("summary", -1)
        if (intent.getBooleanExtra("wigle", false)) com.warwalking.app.ui.ProfileViewModel.demoStats = demoStats()
        val app = applicationContext
        LiveMapState.demo = true
        scope.launch(Dispatchers.IO) {
            val dao = AppDatabase.get(app).walkSessionDao()
            if (dao.getAll().isEmpty()) demoWalks().forEach { w ->
                writeDemoFiles(w)
                dao.insert(w)
            }
            if (summary >= 0) {
                val target = dao.getAll().sortedBy { it.startTime }.reversed().getOrNull(summary)
                target?.let { WalkSessionState.showSummary(it.id) }
            }
        }
        LiveMapState.setPhoneFix(PhoneFix(BASE_LAT, BASE_LON, 4.0, 1.4, 62.0, System.currentTimeMillis()), fromDemo = true)
        feeder?.let { it.cancel() }
        if (!idle) startFeed()
        startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP))
        finish()
    }

    private fun startFeed() {
        WalkSessionState.update {
            it.copy(
                phase = WalkPhase.WALKING, startedAtMillis = System.currentTimeMillis() - 18 * 60_000,
                apCount = 212, liveSteps = 2_431, stepTracking = StepTracking.COUNTING,
                bandCounts = mapOf(RadioBand.GHZ_24 to 118, RadioBand.GHZ_5 to 61, RadioBand.GHZ_6 to 9, RadioBand.BLE to 24),
                distanceM = 1_860.0,
            )
        }
        LiveMapState.clear()
        // A made-up walk: the first 50 steps are filled in at once so the map has a track.
        val path = loop(BASE_LAT, BASE_LON, 0.0035, 3)
        val nets = demoNetworks(path, 160)
        val rndMap = Random(11)
        fun step(i: Int) {
            val (la, lo) = path[i % path.size]
            val (pla, plo) = path[(i + path.size - 1) % path.size]
            val bearing = Geo.bearing(LatLon(pla, plo), LatLon(la, lo))
            val now = System.currentTimeMillis()
            LiveMapState.addTrackPoint(LatLon(la, lo))
            LiveMapState.setPhoneFix(PhoneFix(la, lo, 4.0 + rndMap.nextInt(4), 1.4, bearing, now), fromDemo = true)
            nets.forEach { n ->
                val d = Geo.distance(n.lat, n.lon, la, lo)
                if (d < 90 && rndMap.nextDouble() < 0.5) {
                    LiveMapState.addSighting(Sighting(n.mac, n.ssid, n.band, (-35 - d * 0.6 - rndMap.nextInt(8)).toInt(), la, lo, now - (50 - i) * 3_000L, n.open, n.isNew, if (n.band == "6") "scanner" else "phone"))
                }
            }
        }
        for (i in 0 until 50) step(i)
        LiveMapState.setGeotag(GeotagSource.PHONE)
        feeder = scope.launch {
            val rnd = Random(7)
            var walkI = 50
            repeat(400) { tick ->
                if (tick % 2 == 0) step(walkI++)
                val n = SSIDS.size
                val i = tick % n
                val band = BANDS[rnd.nextInt(BANDS.size)]
                LiveScanState.addOrUpdate(
                    LiveScanEntry(
                        mac = "%02X:%02X:%02X:%02X:%02X:%02X".format(0x3C, 0x84, i * 7 % 256, i * 13 % 256, i * 29 % 256, (i * 31 + tick / n) % 256),
                        ssid = SSIDS[i], rssi = -40 - rnd.nextInt(50),
                        type = if (band == "ble") "BLE" else "WIFI",
                        lastSeenAt = System.currentTimeMillis(),
                        source = if (band == "6") "scanner" else "phone",
                        band = band,
                    )
                )
                WalkSessionState.update { s ->
                    s.copy(apCount = s.apCount + 1, liveSteps = s.liveSteps + 3, distanceM = s.distanceM + 2.4,
                        bandCounts = s.bandCounts + (RadioBand.entries.first { it.wire == band } to (s.bandCounts[RadioBand.entries.first { it.wire == band }] ?: 0) + 1))
                }
                delay(900)
            }
        }
    }

    private fun demoWalks(): List<WalkSessionEntity> {
        val day = 86_400_000L
        val now = System.currentTimeMillis()
        // A made-up park loop (no real person's route).
        return listOf(0, 1, 2, 4, 6).mapIndexed { idx, daysAgo ->
            val start = now - daysAgo * day - 3_600_000L
            val pts = loop(45.5231 + idx * 0.004, -122.6765 - idx * 0.003, 0.004 + idx * 0.0007, idx)
            val track = pts.mapIndexed { i, (la, lo) -> TrackPoint(start + i * 20_000L, la, lo, 30.0 + 6 * sin(i / 5.0)) }
            val aps = listOf(212, 148, 305, 96, 187)[idx]
            WalkSessionEntity(
                startTime = start, endTime = start + track.size * 20_000L,
                stepsCounted = listOf(4_210, 3_020, 6_880, 2_150, 3_900)[idx], apDiscovered = aps,
                title = listOf("Riverfront loop", "Lunch walk", "Saturday long walk", "Night scan", "Market streets")[idx],
                createdAt = start + track.size * 20_000L,
                routePoints = encodeRoutePoints(pts),
                stepSource = STEP_SOURCE_HEALTH_CONNECT,
                trackPoints = TrackCodec.encodeTrack(track),
                distanceM = listOf(3_120.0, 2_240.0, 5_410.0, 1_620.0, 2_960.0)[idx],
                movingSeconds = track.size * 20.0,
                wifi24Count = aps / 2, wifi5Count = aps / 4, wifi6Count = aps / 20, bleCount = aps / 6,
                newToMe = aps / 3,
                usedScanner = idx != 1,
                // Upload states for screenshots: 0 failed, 1 waiting, 2 processed, 3 uploaded (processing), 4 processed.
                wigleTransId = if (idx >= 2) "20261109-0000$idx" else null,
                newToWigle = if (idx == 2 || idx == 4) aps / 9 else null,
                csvPath = if (idx < 2) java.io.File(filesDir, "demo/walk-$idx.csv").absolutePath else null,
                syncError = if (idx == 0) "Can't reach WiGLE. Check your connection and try again." else null,
            )
        }
    }

    private data class DemoNet(val mac: String, val ssid: String, val band: String, val lat: Double, val lon: Double, val open: Boolean, val isNew: Boolean)

    private fun demoNetworks(path: List<Pair<Double, Double>>, n: Int): List<DemoNet> {
        val rnd = Random(5)
        return (0 until n).map { i ->
            val (la, lo) = path[rnd.nextInt(path.size)]
            val band = BANDS[rnd.nextInt(BANDS.size)]
            DemoNet(
                mac = "%02X:%02X:%02X:%02X:%02X:%02X".format(0x5C, 0x21, i / 256, i % 256, rnd.nextInt(256), rnd.nextInt(256)),
                ssid = SSIDS[rnd.nextInt(SSIDS.size)].let { if (it.isEmpty()) it else "$it-${i % 9}" },
                band = band,
                lat = la + rnd.nextDouble(-0.0006, 0.0006), lon = lo + rnd.nextDouble(-0.0008, 0.0008),
                open = band != "ble" && rnd.nextInt(8) == 0, isNew = rnd.nextInt(3) == 0,
            )
        }
    }

    /** Sightings file, run log and (for upload states) a placeholder scan file per demo walk. */
    private fun writeDemoFiles(w: WalkSessionEntity) {
        val app = applicationContext
        val track = TrackCodec.decodeTrack(w.trackPoints)
        val pts = track.map { it.lat to it.lon }
        val nets = demoNetworks(pts, w.apDiscovered.coerceAtMost(220))
        val rnd = Random(w.startTime)
        val writer = SightingStore.Writer(SightingStore.fileFor(app, w.startTime))
        track.forEach { p ->
            nets.forEach { n ->
                val d = Geo.distance(n.lat, n.lon, p.lat, p.lon)
                if (d < 80 && rnd.nextDouble() < 0.35) {
                    writer.add(Sighting(n.mac, n.ssid, n.band, (-35 - d * 0.6 - rnd.nextInt(8)).toInt(), p.lat, p.lon, p.timeMs, n.open, n.isNew, "phone"))
                }
            }
        }
        writer.close()
        val log = RunLog(RunLog.fileFor(app, w.startTime)) { w.startTime }
        log.note("Walk started (Wi-Fi 2.4: true, 5/6: true, BLE: true)")
        log.note("Phone GPS fix (± 5 m)")
        if (w.usedScanner == true) log.note("Pi scanner: connected")
        log.note("Heartbeat: ${w.apDiscovered / 3} networks, ${(w.distanceM ?: 0.0).toInt() / 3} m, 0 scanner rows, GPS ok")
        log.note("Walk stopped: ${w.apDiscovered} networks, ${(w.distanceM ?: 0.0).toInt()} m")
        log.note("Walk saved")
        w.wigleTransId?.let { log.note("WiGLE upload accepted (transaction $it)") }
        w.syncError?.let { log.note("WiGLE upload failed: $it") }
        w.csvPath?.let { java.io.File(it).apply { parentFile?.mkdirs(); writeText("WigleWifi-1.4 demo placeholder\n") } }
    }

    private fun demoStats() = com.warwalking.app.network.WigleUserStatsResponse(
        user = "demo_walker", rank = 48_213, monthRank = 1_906,
        statistics = com.warwalking.app.network.WigleUserStandings(
            rank = 48_213, monthRank = 1_906, userName = "demo_walker",
            discoveredWiFiGPS = 18_442, discoveredWiFi = 19_870, discoveredCellGPS = 312, discoveredCell = 340,
            discoveredBtGPS = 6_105, discoveredBt = 6_500, eventMonthCount = 2_871, eventPrevMonthCount = 2_140,
        ),
    )

    private fun loop(lat: Double, lon: Double, r: Double, seed: Int): List<Pair<Double, Double>> {
        val rnd = Random(seed)
        return (0..60).map { i ->
            val a = i / 60.0 * 2 * Math.PI
            val wob = 1 + 0.25 * sin(a * 3 + seed) + rnd.nextDouble(-0.03, 0.03)
            (lat + r * wob * sin(a)) to (lon + r * 1.4 * wob * cos(a))
        }
    }

    companion object {
        private const val BASE_LAT = 45.5231
        private const val BASE_LON = -122.6765
        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        private var feeder: kotlinx.coroutines.Job? = null
        private val BANDS = listOf("2.4", "2.4", "2.4", "5", "5", "6", "ble")
        private val SSIDS = listOf(
            "CoffeeHouse_Guest", "NETGEAR42", "", "Pixel_8133", "xfinitywifi", "Linksys-5G", "TheLibrary",
            "DIRECT-roku-551", "", "Galaxy Buds", "MeshNode-6E", "ATT9fQ2", "Bike Shop", "HP-Print-3B",
        )
    }
}
