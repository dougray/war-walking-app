package com.warwalking.app.scanner

/**
 * Rules for merging the Pi scanner's rows with the phone's own Wi-Fi/BLE
 * scans into one WigleWifi CSV. Pure Kotlin, unit tested.
 */
enum class RadioBand(val wire: String, val label: String) {
    GHZ_24("2.4", "2.4 GHz"),
    GHZ_5("5", "5 GHz"),
    GHZ_6("6", "6 GHz"),
    BLE("ble", "BLE");

    companion object {
        fun forFrequency(freqMhz: Int): RadioBand? = when (freqMhz) {
            in 2400..2500 -> GHZ_24
            in 4900..5924 -> GHZ_5
            in 5925..7125 -> GHZ_6
            else -> null
        }
    }
}

/**
 * WiGLE channel number for a frequency (WiGLE's `Network.channelForWiFiFrequencyMhz`,
 * docs/protocol/wigle-csv.md); 0 when unknown.
 */
fun channelForFrequency(freqMhz: Int): Int = when {
    freqMhz <= 0 -> 0
    freqMhz == 2484 -> 14
    freqMhz < 2484 -> ((freqMhz - 2407) / 5).coerceAtLeast(0)
    freqMhz in 4910..4980 -> (freqMhz - 4000) / 5
    freqMhz < 5925 -> (freqMhz - 5000) / 5
    freqMhz == 5935 -> 2
    freqMhz <= 7125 -> (freqMhz - 5950) / 5
    else -> 0
}

/** A fix with the time it was taken (epoch ms). */
data class TimedFix(val fix: GeoFix, val timeMs: Long)

/**
 * Picks the position for a scanner row. The scanner's own fix wins unless it
 * is missing, or the phone's fix is fresh and more accurate. Returns null when
 * neither side has a usable position: that row is dropped, never uploaded.
 */
object FixResolver {
    const val MAX_PHONE_FIX_AGE_MS = 30_000L

    /**
     * [preferPhone] (Settings > GPS > "Phone"): a fresh phone fix wins
     * whenever there is one; the scanner's fix is the fallback. Off by
     * default, which keeps the rule above.
     */
    fun resolve(
        scanner: GeoFix?, phone: TimedFix?, nowMs: Long, maxAgeMs: Long = MAX_PHONE_FIX_AGE_MS,
        preferPhone: Boolean = false,
    ): GeoFix? {
        val phoneFresh = phone?.takeIf { kotlin.math.abs(nowMs - it.timeMs) <= maxAgeMs }?.fix
        if (scanner == null) return phoneFresh
        if (preferPhone && phoneFresh != null) return phoneFresh
        if (phoneFresh != null) {
            val sAcc = scanner.acc
            val pAcc = phoneFresh.acc
            if (sAcc != null && pAcc != null && pAcc < sAcc) return phoneFresh
        }
        return scanner
    }
}

/**
 * Drops duplicate rows when both the phone and the scanner (or the scanner's
 * two adapters) see the same transmitter. Wi-Fi: at most one row per BSSID per
 * [wifiWindowMs] (WiGLE still gets repeated sightings along the walk for
 * trilateration). BLE: one row per MAC per walk, the phone's existing rule.
 */
class RowDeduper(
    private val wifiWindowMs: Long = 5_000L,
    private val bleWindowMs: Long = Long.MAX_VALUE,
) {
    private val lastLogged = HashMap<String, Long>()

    fun shouldLog(mac: String, isBle: Boolean, tsMs: Long): Boolean {
        val key = (if (isBle) "b:" else "w:") + mac.lowercase()
        val last = lastLogged[key]
        val window = if (isBle) bleWindowMs else wifiWindowMs
        // abs: replayed scanner rows are older than the phone's latest sighting.
        if (last != null && (window == Long.MAX_VALUE || kotlin.math.abs(tsMs - last) < window)) return false
        // Keep the newest time, so an old replayed row doesn't reopen the window for live rows.
        lastLogged[key] = if (last == null) tsMs else maxOf(last, tsMs)
        return true
    }

    fun clear() = lastLogged.clear()
}

/** Unique transmitters seen this walk, per band (phone and scanner merged). */
class BandCounter {
    private val perBand = RadioBand.entries.associateWith { HashSet<String>() }
    private val all = HashSet<String>()

    /** Returns true if [mac] is new to this walk. */
    fun add(mac: String, band: RadioBand?): Boolean {
        val key = mac.lowercase()
        band?.let { perBand.getValue(it).add(key) }
        return all.add(key)
    }

    fun count(band: RadioBand): Int = perBand.getValue(band).size
    val total: Int get() = all.size
    fun counts(): Map<RadioBand, Int> = RadioBand.entries.associateWith { count(it) }
    fun macs(): Set<String> = all.toSet()
    fun clear() { perBand.values.forEach { it.clear() }; all.clear() }
}
