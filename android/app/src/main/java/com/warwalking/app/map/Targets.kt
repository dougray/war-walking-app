package com.warwalking.app.map

import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.pow

/**
 * One logged row of a walk: where the row was geotagged when this transmitter
 * was heard. Kept on the phone only (per-walk file, see SightingStore).
 */
data class Sighting(
    val mac: String,
    val ssid: String,
    /** "2.4", "5", "6", "ble", or null when unknown. */
    val band: String?,
    val rssi: Int,
    val lat: Double,
    val lon: Double,
    val timeMs: Long,
    /** No WEP/WPA/RSN/SAE in the capabilities (always false for BLE). */
    val open: Boolean,
    /** Never logged on an earlier walk on this phone. */
    val isNew: Boolean,
    /** "phone" or "scanner". */
    val source: String,
)

/**
 * A transmitter as a "target": everything heard about it, with an estimated
 * position (RSSI-weighted centroid of its sightings: stronger sightings were
 * closer, so they pull harder). Adapted from Pocket Nomad's HeardRadios idea.
 */
data class Target(
    val mac: String,
    val ssid: String,
    val band: String?,
    val open: Boolean,
    val isNew: Boolean,
    val lat: Double,
    val lon: Double,
    val firstSeenMs: Long,
    val lastSeenMs: Long,
    val bestRssi: Int,
    val sightings: Int,
) {
    val position get() = LatLon(lat, lon)
}

enum class TargetSort(val label: String) { NEWEST("Newest"), STRONGEST("Strongest"), NEAREST("Nearest") }

data class TargetFilter(
    val query: String = "",
    /** Wire bands to show; empty = all. */
    val bands: Set<String> = emptySet(),
    val newOnly: Boolean = false,
    val openOnly: Boolean = false,
)

object Targets {
    /** Open = no encryption named in the WigleWifi capabilities string. */
    fun isOpen(capabilities: String, isBle: Boolean): Boolean {
        if (isBle) return false
        val c = capabilities.uppercase()
        return listOf("WEP", "WPA", "RSN", "SAE", "OWE", "EAP", "PSK").none { it in c }
    }

    /** Sighting weight: received amplitude relative to -100 dBm (-40 dBm counts 1000x more than -100). */
    fun weight(rssi: Int): Double = 10.0.pow((rssi.coerceIn(-110, -20) + 100) / 20.0)

    fun build(sightings: Collection<Sighting>): List<Target> {
        val groups = LinkedHashMap<String, MutableList<Sighting>>()
        for (s in sightings) groups.getOrPut(s.mac.lowercase()) { ArrayList() }.add(s)
        return groups.values.map { of(it) }
    }

    fun of(list: List<Sighting>): Target {
        var wSum = 0.0; var lat = 0.0; var lon = 0.0
        var first = Long.MAX_VALUE; var last = Long.MIN_VALUE; var best = Int.MIN_VALUE
        var ssid = ""
        for (s in list) {
            val w = weight(s.rssi)
            wSum += w; lat += s.lat * w; lon += s.lon * w
            if (s.timeMs < first) first = s.timeMs
            if (s.timeMs > last) { last = s.timeMs }
            if (s.rssi > best) best = s.rssi
            if (s.ssid.isNotBlank()) ssid = s.ssid
        }
        val head = list.first()
        return Target(
            mac = head.mac, ssid = ssid, band = list.firstNotNullOfOrNull { it.band },
            open = list.any { it.open }, isNew = list.any { it.isNew },
            lat = lat / wSum, lon = lon / wSum,
            firstSeenMs = first, lastSeenMs = last, bestRssi = best, sightings = list.size,
        )
    }

    fun filter(targets: List<Target>, f: TargetFilter): List<Target> {
        val q = f.query.trim().lowercase()
        return targets.filter { t ->
            (q.isEmpty() || t.ssid.lowercase().contains(q) || t.mac.lowercase().contains(q)) &&
                (f.bands.isEmpty() || (t.band ?: "") in f.bands) &&
                (!f.newOnly || t.isNew) && (!f.openOnly || t.open)
        }
    }

    fun sort(targets: List<Target>, by: TargetSort, here: LatLon?): List<Target> = when (by) {
        TargetSort.NEWEST -> targets.sortedByDescending { it.firstSeenMs }
        TargetSort.STRONGEST -> targets.sortedByDescending { it.bestRssi }
        TargetSort.NEAREST -> if (here == null) targets.sortedByDescending { it.bestRssi }
            else targets.sortedBy { Geo.distance(here, it.position) }
    }
}

/** One dot on the map: a target, or a cluster of nearby targets drawn as one. */
data class MapDot(
    val lat: Double,
    val lon: Double,
    val band: String?,
    val isNew: Boolean,
    /** Targets this dot stands for (1 = a single target). */
    val count: Int,
    /** The represented target's MAC (the strongest/new one for a cluster). */
    val mac: String,
)

/**
 * Keeps the map fast with thousands of targets: snaps targets to a square grid
 * of [cellMeters] (pick about 12 screen pixels' worth), one dot per cell (a new
 * target wins, then the strongest), then keeps at most [maxDots], new and
 * bigger clusters first.
 */
object DotDecimator {
    fun decimate(targets: List<Target>, cellMeters: Double, maxDots: Int = 1500): List<MapDot> {
        if (targets.isEmpty() || maxDots <= 0) return emptyList()
        val lat0 = targets.first().lat
        val ky = Geo.METERS_PER_DEG_LAT
        val kx = Geo.METERS_PER_DEG_LAT * cos(Math.toRadians(lat0)).coerceAtLeast(0.01)
        val cell = cellMeters.coerceAtLeast(0.5)
        val cells = HashMap<Long, Pair<Target, Int>>()
        for (t in targets) {
            val cx = floor(t.lon * kx / cell).toLong()
            val cy = floor(t.lat * ky / cell).toLong()
            val key = (cx shl 32) xor (cy and 0xffffffffL)
            val cur = cells[key]
            cells[key] = if (cur == null) t to 1 else {
                val (rep, n) = cur
                val better = (t.isNew && !rep.isNew) || (t.isNew == rep.isNew && t.bestRssi > rep.bestRssi)
                (if (better) t else rep) to n + 1
            }
        }
        return cells.values
            .sortedWith(compareByDescending<Pair<Target, Int>> { it.first.isNew }.thenByDescending { it.second }.thenByDescending { it.first.bestRssi })
            .take(maxDots)
            .map { (t, n) -> MapDot(t.lat, t.lon, t.band, t.isNew, n, t.mac) }
    }

    /** Meters covered by [px] screen pixels at web-mercator [zoom] and [lat] (MapLibre's 512 px tiles). */
    fun metersForPixels(px: Double, zoom: Double, lat: Double): Double =
        px * 78_271.517 * cos(Math.toRadians(lat)) / 2.0.pow(zoom)
}
