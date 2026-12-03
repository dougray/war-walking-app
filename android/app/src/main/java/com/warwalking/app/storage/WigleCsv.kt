package com.warwalking.app.storage

import com.warwalking.app.scanner.channelForFrequency
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * WigleWifi-1.6, exactly as docs/protocol/wigle-csv.md (shared with the iPhone
 * app and the Pi). Pure Kotlin, unit tested against the doc's example bytes.
 */
object WigleCsv {
    const val COLUMNS = "MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude," +
        "AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type"
    /** AuthMode for BLE rows (WiGLE's docs; a passive scan can't learn the device class). */
    const val BLE_AUTH = "Misc [LE]"

    private val FIRST_SEEN: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(ZoneOffset.UTC)

    /** Line 1 (pre-header) and line 2 (columns), each ending in '\n'. */
    fun header(
        appRelease: String, model: String, release: String, device: String,
        display: String, board: String, brand: String,
    ): String {
        fun v(s: String) = s.replace(',', ' ').replace('\n', ' ').replace('\r', ' ')
        return "WigleWifi-1.6,appRelease=${v(appRelease)},model=${v(model)},release=${v(release)},device=${v(device)}," +
            "display=${v(display)},board=${v(board)},brand=${v(brand)},star=Sol,body=3,subBody=0\n" +
            COLUMNS + "\n"
    }

    /**
     * One row. Wi-Fi: [freqMhz] fills Frequency (the only way to tell 6 GHz
     * channel 1 from 2.4 GHz channel 1); [channel] falls back to the frequency's.
     * BLE: AuthMode `Misc [LE]`, empty Channel/Frequency, [mfgrId] if known.
     */
    fun row(
        mac: String, ssid: String, auth: String, timeMs: Long, channel: Int?, freqMhz: Int?, rssi: Int,
        lat: Double, lon: Double, alt: Double, acc: Double, isBle: Boolean, mfgrId: Int? = null,
    ): String {
        val ch = if (isBle) null else (channel?.takeIf { it > 0 } ?: freqMhz?.let(::channelForFrequency)?.takeIf { it > 0 })
        val freq = if (isBle) null else freqMhz?.takeIf { it > 0 }
        return listOf(
            mac.lowercase(),
            field(ssid),
            field(if (isBle) BLE_AUTH else auth),
            FIRST_SEEN.format(Instant.ofEpochMilli(timeMs)),
            ch?.toString() ?: "",
            freq?.toString() ?: "",
            rssi.toString(),
            number(lat), number(lon), number(alt), number(acc),
            "",
            if (isBle) mfgrId?.toString() ?: "" else "",
            if (isBle) "BLE" else "WIFI",
        ).joinToString(",") + "\n"
    }

    /** Quotes a field holding `,`, `"`, CR or LF; inner quotes doubled. */
    fun field(s: String): String =
        if (s.any { it == ',' || it == '"' || it == '\n' || it == '\r' }) "\"" + s.replace("\"", "\"\"") + "\"" else s

    /** Shortest decimal that round-trips, at least one decimal place, never exponent form. */
    fun number(d: Double): String {
        if (d.isNaN() || d.isInfinite()) return "0.0"
        var s = d.toString()
        if ('E' in s || 'e' in s) s = BigDecimal(s).stripTrailingZeros().toPlainString()
        if ('.' !in s) s += ".0"
        return s
    }

    /** A row read back (resume after a service restart), by column name: reads 1.4 and 1.6. */
    data class ParsedRow(val mac: String, val type: String, val freqMhz: Int?, val channel: Int?, val timeMs: Long?)

    fun parseRows(text: String): List<ParsedRow> {
        val records = records(text)
        val headerIdx = records.indexOfFirst { it.firstOrNull() == "MAC" }
        if (headerIdx < 0) return emptyList()
        val cols = records[headerIdx]
        fun col(name: String) = cols.indexOf(name)
        val iMac = col("MAC"); val iType = col("Type"); val iFreq = col("Frequency"); val iCh = col("Channel"); val iSeen = col("FirstSeen")
        return records.drop(headerIdx + 1).mapNotNull { r ->
            val mac = r.getOrNull(iMac)?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val seen = r.getOrNull(iSeen)?.let { runCatching { java.time.LocalDateTime.parse(it, FIRST_SEEN).toInstant(ZoneOffset.UTC).toEpochMilli() }.getOrNull() }
            ParsedRow(mac, r.getOrNull(iType) ?: "WIFI", r.getOrNull(iFreq)?.toIntOrNull(), r.getOrNull(iCh)?.toIntOrNull(), seen)
        }
    }

    /** RFC 4180-ish split (quoted fields may hold commas, quotes and newlines). */
    private fun records(text: String): List<List<String>> {
        val out = ArrayList<List<String>>()
        var row = ArrayList<String>()
        val f = StringBuilder()
        var quoted = false
        var i = 0
        while (i < text.length) {
            val c = text[i]
            if (quoted) {
                if (c == '"') {
                    if (i + 1 < text.length && text[i + 1] == '"') { f.append('"'); i++ } else quoted = false
                } else f.append(c)
            } else when (c) {
                '"' -> quoted = true
                ',' -> { row += f.toString(); f.clear() }
                '\n' -> { row += f.toString(); f.clear(); out += row; row = ArrayList() }
                '\r' -> Unit
                else -> f.append(c)
            }
            i++
        }
        if (f.isNotEmpty() || row.isNotEmpty()) { row += f.toString(); out += row }
        return out
    }
}
