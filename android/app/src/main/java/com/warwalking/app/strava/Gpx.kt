package com.warwalking.app.strava

import com.warwalking.app.data.formatCount
import com.warwalking.app.training.HrSample
import com.warwalking.app.training.TrackPoint
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * GPX 1.1 for Strava's /api/v3/uploads (data_type=gpx). Strava requires a
 * time on every trackpoint; heart rate goes in the Garmin TrackPointExtension
 * (`gpxtpx:hr`), which Strava's upload docs list as recognized.
 */
object GpxWriter {
    private val iso = DateTimeFormatter.ISO_INSTANT

    fun write(name: String, points: List<TrackPoint>, hr: List<HrSample> = emptyList()): String {
        val sortedHr = hr.sortedBy { it.timeMs }
        val sb = StringBuilder()
        sb.append("""<?xml version="1.0" encoding="UTF-8"?>""").append('\n')
        sb.append("""<gpx version="1.1" creator="WarWalker" xmlns="http://www.topografix.com/GPX/1/1" """)
        sb.append("""xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">""").append('\n')
        points.firstOrNull()?.let { sb.append("  <metadata><time>${iso.format(Instant.ofEpochMilli(it.timeMs))}</time></metadata>\n") }
        sb.append("  <trk><name>${escape(name)}</name><trkseg>\n")
        var h = 0
        for (p in points) {
            sb.append(String.format(Locale.US, "    <trkpt lat=\"%.7f\" lon=\"%.7f\">", p.lat, p.lon))
            p.alt?.let { sb.append(String.format(Locale.US, "<ele>%.1f</ele>", it)) }
            sb.append("<time>${iso.format(Instant.ofEpochMilli(p.timeMs))}</time>")
            // Nearest earlier heart-rate sample within 15 s.
            while (h + 1 < sortedHr.size && sortedHr[h + 1].timeMs <= p.timeMs) h++
            val sample = sortedHr.getOrNull(h)?.takeIf { it.timeMs <= p.timeMs && p.timeMs - it.timeMs <= 15_000 }
            if (sample != null) {
                sb.append("<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>${sample.bpm}</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>")
            }
            sb.append("</trkpt>\n")
        }
        sb.append("  </trkseg></trk>\n</gpx>\n")
        return sb.toString()
    }

    private fun escape(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
}

object StravaText {
    /** e.g. "412 networks, 38 new to WiGLE · WarWalker". Falls back to "new to me" until WiGLE has processed the upload. */
    fun description(networks: Int, newToWigle: Int?, newToMe: Int?): String {
        val nets = "${formatCount(networks)} ${if (networks == 1) "network" else "networks"}"
        val extra = when {
            newToWigle != null -> ", ${formatCount(newToWigle)} new to WiGLE"
            newToMe != null -> ", ${formatCount(newToMe)} new to me"
            else -> ""
        }
        return "$nets$extra · WarWalker"
    }

    /** Pulls the existing activity id out of Strava's "duplicate of activity 123" upload error. */
    fun duplicateActivityId(error: String?): String? =
        error?.let { Regex("duplicate of (?:activity )?(?:<a[^>]*>)?(\\d+)").find(it)?.groupValues?.get(1) }
}
