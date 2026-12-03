package com.warwalking.app.scanner

/**
 * What a connected scanner can do, from its `hello`. A "lite" scanner (a Pi on
 * its onboard radios: 2.4 GHz Wi-Fi + BLE, no GPS) is a normal setup, not a
 * fault: the phone geotags every row, and the missing bands are not shown as
 * problems.
 */
data class ScannerProfile(
    /** Bands the scanner scans; null when unknown (no hello yet, or a hello without `bands`). */
    val bands: Set<RadioBand>?,
    val hasGps: Boolean,
    val hasCompass: Boolean,
) {
    /** No 5 / 6 GHz, or no GPS. */
    val isLite: Boolean
        get() = (bands?.let { RadioBand.GHZ_5 !in it && RadioBand.GHZ_6 !in it } ?: false) || !hasGps

    fun scans(band: RadioBand): Boolean = bands?.contains(band) ?: true

    /** Bands worth showing: all of them unless the scanner said otherwise. */
    val visibleBands: List<RadioBand>
        get() = RadioBand.entries.filter { scans(it) }.ifEmpty { RadioBand.entries.toList() }

    /** Neutral one-liner, e.g. "Lite scanner · 2.4 GHz + BLE · phone GPS"; null when not lite. */
    val liteSummary: String?
        get() = if (!isLite) null else
            "Lite scanner · " + visibleBands.joinToString(" + ") { it.label } + if (hasGps) " · scanner GPS" else " · phone GPS"

    /** Who locates rows when the scanner has no GPS: always the phone. */
    val geotagSourceLabel: String? get() = if (hasGps) null else "Phone"

    companion object {
        /** Unknown scanner: assume everything (no lite presentation). */
        val FULL = ScannerProfile(bands = null, hasGps = true, hasCompass = true)

        fun from(hello: ScannerEvent.Hello?): ScannerProfile {
            hello ?: return FULL
            val b = hello.bands.mapNotNull { w -> RadioBand.entries.firstOrNull { it.wire == w } }.toSet()
            return ScannerProfile(bands = b.ifEmpty { null }, hasGps = hello.gps, hasCompass = hello.compass)
        }
    }
}
