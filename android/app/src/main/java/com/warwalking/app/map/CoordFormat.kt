package com.warwalking.app.map

import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToLong

/** How coordinates are shown (Settings > GPS). Pure Kotlin, unit tested. */
enum class CoordStyle { DMM, DECIMAL }

object CoordFormat {
    /**
     * Degrees and decimal minutes, e.g. "N 30°16.742' W097°44.318'".
     * Latitude degrees are padded to 2 digits ("N 30"), longitude to 3 with no
     * space after the hemisphere ("W097", as on the iPhone), minutes to 2.
     */
    fun dmm(lat: Double, lon: Double): String =
        "${part(lat, 'N', 'S', 2, " ")} ${part(lon, 'E', 'W', 3, "")}"

    /** Decimal degrees, 5 places (about 1 m), e.g. "30.27903, -97.73863". */
    fun decimal(lat: Double, lon: Double): String =
        String.format(Locale.US, "%.5f, %.5f", lat, lon)

    fun format(lat: Double, lon: Double, style: CoordStyle): String =
        if (style == CoordStyle.DMM) dmm(lat, lon) else decimal(lat, lon)

    private fun part(value: Double, pos: Char, neg: Char, degDigits: Int, gap: String): String {
        // Round in thousandths of a minute first, so 59.9996' carries into the next degree.
        val thousandths = (abs(value) * 60_000).roundToLong()
        val deg = thousandths / 60_000
        val min = (thousandths % 60_000) / 1000.0
        val hemi = if (value < 0) neg else pos
        return String.format(Locale.US, "%c%s%0${degDigits}d°%06.3f'", hemi, gap, deg, min)
    }

    /** "± 4 m" (or "± 13 ft"). */
    fun accuracy(meters: Double?, miles: Boolean = false): String = when {
        meters == null -> "± ?"
        miles -> "± ${(meters * 3.28084).roundToLong()} ft"
        else -> "± ${meters.roundToLong()} m"
    }

    /** Compass point for a bearing in degrees, 8 points: N, NE, E... */
    fun compass(bearing: Double): String {
        val points = arrayOf("N", "NE", "E", "SE", "S", "SW", "W", "NW")
        val i = (((bearing % 360 + 360) % 360) / 45.0).roundToLong().toInt() % 8
        return points[i]
    }

    /** "1.4 m/s" style walking speed: km/h or mph. */
    fun speed(mps: Double, miles: Boolean): String =
        if (miles) String.format(Locale.US, "%.1f mph", mps * 2.236936)
        else String.format(Locale.US, "%.1f km/h", mps * 3.6)
}
