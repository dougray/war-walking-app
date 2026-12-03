package com.warwalking.app.map

import android.content.Context
import java.io.BufferedWriter
import java.io.File
import java.util.Locale

/**
 * Per-walk sightings file (files/sightings/walk-<startMs>.csv), so a saved
 * walk can still draw its networks after the WigleWifi CSV is uploaded and
 * deleted. Private app storage; never uploaded or shared.
 *
 * Line: mac,band,rssi,lat,lon,timeMs,open,new,source,ssid (ssid last: it may hold commas).
 */
object SightingStore {
    fun fileFor(context: Context, walkStartMs: Long): File =
        File(File(context.applicationContext.filesDir, "sightings"), "walk-$walkStartMs.csv")

    fun encode(s: Sighting): String = buildString {
        append(s.mac).append(',').append(s.band ?: "").append(',').append(s.rssi).append(',')
        append(String.format(Locale.US, "%.6f,%.6f", s.lat, s.lon)).append(',').append(s.timeMs).append(',')
        append(if (s.open) 1 else 0).append(',').append(if (s.isNew) 1 else 0).append(',').append(s.source).append(',')
        append(s.ssid.replace('\n', ' ').replace('\r', ' '))
    }

    fun decode(line: String): Sighting? {
        val p = line.split(',', limit = 10)
        if (p.size < 10) return null
        return Sighting(
            mac = p[0], band = p[1].ifEmpty { null }, rssi = p[2].toIntOrNull() ?: return null,
            lat = p[3].toDoubleOrNull() ?: return null, lon = p[4].toDoubleOrNull() ?: return null,
            timeMs = p[5].toLongOrNull() ?: return null, open = p[6] == "1", isNew = p[7] == "1",
            source = p[8], ssid = p[9],
        )
    }

    fun load(context: Context, walkStartMs: Long): List<Sighting> {
        val f = fileFor(context, walkStartMs)
        if (!f.exists()) return emptyList()
        return runCatching { f.useLines { lines -> lines.mapNotNull(::decode).toList() } }.getOrDefault(emptyList())
    }

    /** Appends rows during a walk ([append] when a walk resumes after a service restart); [flush] about once a second, [close] at the end. */
    class Writer(file: File, append: Boolean = false) {
        private val out: BufferedWriter? = runCatching {
            file.parentFile?.mkdirs()
            java.io.FileOutputStream(file, append).bufferedWriter()
        }.getOrNull()

        fun add(s: Sighting) { runCatching { out?.apply { write(encode(s)); newLine() } } }
        fun flush() { runCatching { out?.flush() } }
        fun close() { runCatching { out?.close() } }
    }
}
