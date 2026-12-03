package com.warwalking.app.service

import com.warwalking.app.scanner.ScannerEvent
import com.warwalking.app.scanner.ScannerUiState
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.storage.WigleCsv

/**
 * Rules for walks recorded with a simulated scanner (the Mac stand-in's
 * "Simulate walk": hello carries `"sim": true`, networks and GPS are
 * invented). Pure Kotlin, unit tested. Mirrors iOS RunEngine.simulatedScanner.
 */
object SimulatedWalk {
    /** True when this hello comes from a simulated scanner. */
    fun isSim(hello: ScannerEvent.Hello?): Boolean = hello?.sim == true

    /** True when the connected scanner is simulated (a stale hello from an unconnected scanner doesn't count). */
    fun isSim(state: ScannerUiState): Boolean = state.link == ScannerLinkState.CONNECTED && isSim(state.hello)

    /**
     * Locally administered MAC: bit 1 of the first octet. The stand-in sets
     * it on every network it invents (real vendor MACs never have it).
     */
    fun isLocallyAdministered(mac: String): Boolean {
        val first = mac.trim().split(':', '-').firstOrNull()?.takeIf { it.length == 2 }?.toIntOrNull(16) ?: return false
        return first and 0x02 != 0
    }

    /**
     * Safety net under "simulated walks are never uploaded": a row from a
     * simulated scanner whose MAC is locally administered is an invented
     * network and never goes into the upload file at all.
     */
    fun keepInUploadFile(fromScanner: Boolean, scannerSim: Boolean, mac: String): Boolean =
        !(fromScanner && scannerSim && isLocallyAdministered(mac))

    /** Board the Mac stand-in writes into the CSV pre-header (`board=mac-standin`). */
    const val STANDIN_BOARD = "mac-standin"

    /**
     * Repair for walks saved before simulated detection existed (simulated is
     * null): true when the CSV [preHeader] names the Mac stand-in as the board
     * AND more than half of the rows have locally administered MACs. Only Wi-Fi
     * rows are counted (phones randomize BLE addresses); all rows when there
     * are no Wi-Fi rows. No rows: false.
     */
    fun looksSimulated(preHeader: String, rows: List<WigleCsv.ParsedRow>): Boolean {
        val standin = preHeader.split(',').any { it.trim().equals("board=$STANDIN_BOARD", ignoreCase = true) }
        if (!standin) return false
        val wifi = rows.filter { it.type.equals("WIFI", ignoreCase = true) }
        val counted = wifi.ifEmpty { rows }
        if (counted.isEmpty()) return false
        return counted.count { isLocallyAdministered(it.mac) } * 2 > counted.size
    }

    /** [looksSimulated] on a whole WigleWifi CSV (line 1 is the pre-header). */
    fun csvLooksSimulated(csv: String): Boolean =
        looksSimulated(csv.substringBefore('\n').trimEnd('\r'), WigleCsv.parseRows(csv))
}

/**
 * Which track (and so which distance) a walk uses. Like iOS
 * RunEngine.chooseTrack: the scanner's own GPS track (from its `status`
 * fixes) when the walk is simulated (the phone isn't on the simulated walk)
 * or when the phone has no usable track of its own; otherwise the phone's.
 */
object TrackChooser {
    /** Fewer points than this is no track (no distance, nothing to draw). */
    const val MIN_POINTS = 2

    fun usesScanner(phoneSize: Int, scannerSize: Int, simulated: Boolean): Boolean {
        if (scannerSize < MIN_POINTS) return false
        return simulated || phoneSize < MIN_POINTS
    }

    fun <T> choose(phone: List<T>, scanner: List<T>, simulated: Boolean): List<T> =
        if (usesScanner(phone.size, scanner.size, simulated)) scanner else phone
}

/** The fix the live map centres on, and whose it is (labels the puck). */
data class LiveFix(val fix: PhoneFix, val source: GeotagSource)

/**
 * The live map follows whichever fix is placing rows: the scanner's when it
 * is geotagging (phone indoors with no fix, or the scanner preferred), the
 * phone's otherwise. Pure rule, unit tested.
 */
object LiveFixChooser {
    /** A scanner fix older than this (no `status` since) isn't followed. */
    const val SCANNER_FRESH_MS = 30_000L

    fun choose(
        phone: PhoneFix?,
        scanner: PhoneFix?,
        geotag: GeotagSource?,
        preferPhone: Boolean,
        simulated: Boolean,
        nowMs: Long,
    ): LiveFix? {
        val s = scanner?.takeIf { nowMs - it.timeMs <= SCANNER_FRESH_MS }
        if (s == null) return phone?.let { LiveFix(it, GeotagSource.PHONE) }
        // The phone isn't on a simulated walk: follow the scanner.
        if (simulated) return LiveFix(s, GeotagSource.SCANNER)
        val phoneFresh = phone?.takeIf { nowMs - it.timeMs <= PhoneFixChooser.GPS_HOLD_MS }
        return when {
            phoneFresh == null -> LiveFix(s, GeotagSource.SCANNER)
            // The walk's latest row says who is geotagging.
            geotag == GeotagSource.SCANNER -> LiveFix(s, GeotagSource.SCANNER)
            geotag == GeotagSource.PHONE -> LiveFix(phoneFresh, GeotagSource.PHONE)
            // Between walks (or before the first row): who would geotag.
            preferPhone -> LiveFix(phoneFresh, GeotagSource.PHONE)
            else -> LiveFix(s, GeotagSource.SCANNER)
        }
    }

    /** The scanner's latest `status` fix as a [PhoneFix], if it is connected and has a 2D/3D fix. */
    fun scannerFix(state: ScannerUiState): PhoneFix? {
        if (state.link != ScannerLinkState.CONNECTED) return null
        val gps = state.status?.gps ?: return null
        if (gps.fix < 2) return null
        val p = gps.position ?: return null
        return PhoneFix(
            lat = p.lat, lon = p.lon,
            accuracyM = p.acc ?: gps.hdop?.let { it * 5 },
            speedMps = gps.speed,
            bearing = gps.course ?: state.status.heading,
            // Receipt time: the phone's clock, so freshness never depends on the scanner's.
            timeMs = state.statusAtMillis,
        )
    }
}
