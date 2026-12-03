package com.warwalking.app.training

import java.util.Locale

/**
 * Compact text encodings stored on WalkSessionEntity (no child tables: one
 * walk's track is read and written as a whole).
 * Track: "timeMs,lat,lon[,alt];..."   Heart rate: "timeMs,bpm;..."
 */
object TrackCodec {
    fun encodeTrack(points: List<TrackPoint>): String? = points.takeIf { it.isNotEmpty() }?.joinToString(";") { p ->
        val base = String.format(Locale.US, "%d,%.6f,%.6f", p.timeMs, p.lat, p.lon)
        if (p.alt != null) base + String.format(Locale.US, ",%.1f", p.alt) else base
    }

    fun decodeTrack(s: String?): List<TrackPoint> = s?.split(";")?.mapNotNull { item ->
        val f = item.split(",")
        val t = f.getOrNull(0)?.toLongOrNull() ?: return@mapNotNull null
        val lat = f.getOrNull(1)?.toDoubleOrNull() ?: return@mapNotNull null
        val lon = f.getOrNull(2)?.toDoubleOrNull() ?: return@mapNotNull null
        TrackPoint(t, lat, lon, f.getOrNull(3)?.toDoubleOrNull())
    } ?: emptyList()

    fun encodeHr(samples: List<HrSample>): String? =
        samples.takeIf { it.isNotEmpty() }?.joinToString(";") { "${it.timeMs},${it.bpm}" }

    fun decodeHr(s: String?): List<HrSample> = s?.split(";")?.mapNotNull { item ->
        val f = item.split(",")
        val t = f.getOrNull(0)?.toLongOrNull() ?: return@mapNotNull null
        val bpm = f.getOrNull(1)?.toIntOrNull() ?: return@mapNotNull null
        HrSample(t, bpm)
    } ?: emptyList()
}
