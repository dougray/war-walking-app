package com.warwalking.app.scanner

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import java.io.ByteArrayOutputStream
import java.util.UUID

/**
 * Scanner <-> phone Bluetooth protocol v1 (see
 * docs/protocol/ble-v1.md). Pure Kotlin:
 * no Android types, so every rule here is covered by plain JVM unit tests.
 *
 * Wire format: UTF-8 JSON, one object per message, each terminated by '\n'.
 * A message may arrive split across several notifications (or be written in
 * several chunks); the receiver appends bytes and splits on '\n'.
 */
object ScannerUuids {
    private const val SUFFIX = "-5c4e-4d2b-9a8f-3b2a1c0d9e01"
    val SERVICE: UUID = UUID.fromString("7a1e0001$SUFFIX")
    val EVENTS: UUID = UUID.fromString("7a1e0002$SUFFIX")   // notify, scanner -> phone
    val COMMANDS: UUID = UUID.fromString("7a1e0003$SUFFIX") // write / write-without-response
    val INFO: UUID = UUID.fromString("7a1e0004$SUFFIX")     // read: the hello object
    /** Standard Client Characteristic Configuration descriptor, to enable notifications. */
    val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    const val PROTOCOL_VERSION = 1
}

/**
 * Reassembles newline-terminated messages from arbitrary byte chunks. Works on
 * bytes (not chars), so a multi-byte UTF-8 character split across two
 * notifications still decodes correctly.
 */
class LineFramer(private val maxBuffer: Int = 64 * 1024) {
    private val buffer = ByteArrayOutputStream()
    /** True while discarding the rest of a line that went over [maxBuffer]. */
    private var overflow = false

    /**
     * Appends [chunk]; returns every message completed by it (blank lines
     * skipped). A line longer than [maxBuffer] bytes (65,536: NOTES.md) is
     * dropped whole, up to its '\n', and the next line comes through.
     */
    fun feed(chunk: ByteArray): List<String> {
        val lines = mutableListOf<String>()
        for (b in chunk) {
            if (b == '\n'.code.toByte()) {
                if (!overflow) {
                    val line = buffer.toByteArray().toString(Charsets.UTF_8).trimEnd('\r')
                    if (line.isNotBlank()) lines += line
                }
                buffer.reset()
                overflow = false
            } else if (!overflow) {
                buffer.write(b.toInt())
                // A sender that never sends '\n' must not grow memory forever.
                if (buffer.size() > maxBuffer) { buffer.reset(); overflow = true }
            }
        }
        return lines
    }

    fun reset() { buffer.reset(); overflow = false }

    val pendingBytes: Int get() = buffer.size()
}

/** Splits one encoded message (plus its '\n') into chunks of at most [maxPayload] bytes. */
fun chunkMessage(json: String, maxPayload: Int): List<ByteArray> {
    require(maxPayload > 0)
    val bytes = (json + "\n").toByteArray(Charsets.UTF_8)
    return (bytes.indices step maxPayload).map { bytes.copyOfRange(it, minOf(bytes.size, it + maxPayload)) }
}

/** Largest write payload for a negotiated ATT MTU (ATT header is 3 bytes; Pi caps at 509). */
fun payloadForMtu(mtu: Int): Int = (mtu - 3).coerceIn(20, 509)

/** A position as reported by the scanner (or the phone). */
data class GeoFix(
    val lat: Double,
    val lon: Double,
    val alt: Double? = null,
    val acc: Double? = null,
)

data class ScannerGps(
    val fix: Int,
    val sats: Int,
    val position: GeoFix?,
    val hdop: Double?,
    val speed: Double?,
    val course: Double?,
)

sealed class ScannerEvent {
    abstract val seq: Int

    data class Hello(
        override val seq: Int,
        val proto: Int,
        val fw: String,
        val model: String,
        val bands: List<String>,
        val gps: Boolean,
        val compass: Boolean,
        val session: String?,
        /**
         * Optional `"sim": true`: a stand-in scanner (the Mac's "Simulate walk")
         * inventing networks and GPS. A walk that sees it is marked simulated:
         * never uploaded, never counted in stats.
         */
        val sim: Boolean = false,
    ) : ScannerEvent()

    data class Wifi(
        override val seq: Int,
        val ts: Long,
        val bssid: String,
        val ssid: String,
        val auth: String,
        val freq: Int,
        val ch: Int,
        val rssi: Int,
        val fix: GeoFix?,
    ) : ScannerEvent()

    data class Ble(
        override val seq: Int,
        val ts: Long,
        val mac: String,
        val name: String,
        val rssi: Int,
        val mfr: Int?,
        val fix: GeoFix?,
    ) : ScannerEvent()

    data class Status(
        override val seq: Int,
        val ts: Long,
        val battery: Int?,
        val charging: Boolean,
        val gps: ScannerGps?,
        val heading: Double?,
        val radios: Map<String, Int>,
        val adapter: Boolean,
        val rows: Int,
        val session: String?,
        val page: String?,
    ) : ScannerEvent()

    data class Mark(override val seq: Int, val ts: Long, val position: GeoFix?) : ScannerEvent()

    data class Ended(override val seq: Int, val session: String?, val rows: Int, val file: String?) : ScannerEvent()

    /** A well-formed message with a type this app doesn't know (newer firmware). Ignored. */
    data class Unknown(override val seq: Int, val type: String) : ScannerEvent()
}

/** Decodes events; returns null for anything that isn't a JSON object with a "t". */
object ScannerEventDecoder {

    fun decode(line: String): ScannerEvent? {
        val obj = runCatching { JsonParser.parseString(line) }.getOrNull()
            ?.takeIf { it.isJsonObject }?.asJsonObject ?: return null
        val type = obj.str("t") ?: return null
        val seq = obj.int("seq") ?: 0
        return runCatching {
            when (type) {
                "hello" -> ScannerEvent.Hello(
                    seq = seq,
                    proto = obj.int("proto") ?: 1,
                    fw = obj.str("fw") ?: "",
                    model = obj.str("model") ?: "",
                    bands = obj.arr("bands")?.mapNotNull { e -> e.takeIf { it.isJsonPrimitive }?.asString } ?: emptyList(),
                    gps = obj.bool("gps") ?: false,
                    compass = obj.bool("compass") ?: false,
                    session = obj.str("session"),
                    sim = obj.bool("sim") == true,
                )
                "wifi" -> ScannerEvent.Wifi(
                    seq = seq,
                    ts = obj.long("ts") ?: 0L,
                    bssid = obj.str("bssid") ?: return null,
                    ssid = obj.str("ssid") ?: "",
                    auth = obj.str("auth") ?: "",
                    freq = obj.int("freq") ?: 0,
                    ch = obj.int("ch") ?: 0,
                    rssi = obj.int("rssi") ?: 0,
                    fix = obj.fix(),
                )
                "ble" -> ScannerEvent.Ble(
                    seq = seq,
                    ts = obj.long("ts") ?: 0L,
                    mac = obj.str("mac") ?: return null,
                    name = obj.str("name") ?: "",
                    rssi = obj.int("rssi") ?: 0,
                    mfr = obj.int("mfr"),
                    fix = obj.fix(),
                )
                "status" -> {
                    val g = obj.get("gps")?.takeIf { it.isJsonObject }?.asJsonObject
                    ScannerEvent.Status(
                        seq = seq,
                        ts = obj.long("ts") ?: 0L,
                        battery = obj.int("bat"),
                        charging = obj.bool("charging") ?: false,
                        gps = g?.let {
                            ScannerGps(
                                fix = it.int("fix") ?: 0,
                                sats = it.int("sats") ?: 0,
                                position = it.fix(),
                                hdop = it.dbl("hdop"),
                                speed = it.dbl("speed"),
                                course = it.dbl("course"),
                            )
                        },
                        heading = obj.dbl("heading"),
                        radios = obj.get("radios")?.takeIf { it.isJsonObject }?.asJsonObject?.entrySet()
                            ?.mapNotNull { (k, v) -> v.numberOrNull()?.toInt()?.let { k to it } }?.toMap()
                            ?: emptyMap(),
                        adapter = obj.bool("adapter") ?: false,
                        rows = obj.int("rows") ?: 0,
                        session = obj.str("session"),
                        page = obj.str("page"),
                    )
                }
                "mark" -> ScannerEvent.Mark(seq, obj.long("ts") ?: 0L, obj.fix())
                "ended" -> ScannerEvent.Ended(seq, obj.str("session"), obj.int("rows") ?: 0, obj.str("file"))
                else -> ScannerEvent.Unknown(seq, type)
            }
        }.getOrNull()
    }

    private fun JsonElement.numberOrNull(): Number? =
        takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asNumber

    private fun JsonObject.prim(key: String) = get(key)?.takeIf { it.isJsonPrimitive }?.asJsonPrimitive
    private fun JsonObject.str(key: String): String? = prim(key)?.asString
    private fun JsonObject.int(key: String): Int? = prim(key)?.takeIf { it.isNumber }?.asNumber?.toDouble()?.toInt()
    private fun JsonObject.long(key: String): Long? = prim(key)?.takeIf { it.isNumber }?.asNumber?.toDouble()?.toLong()
    private fun JsonObject.dbl(key: String): Double? = prim(key)?.takeIf { it.isNumber }?.asDouble
    private fun JsonObject.bool(key: String): Boolean? = prim(key)?.takeIf { it.isBoolean }?.asBoolean
    private fun JsonObject.arr(key: String): JsonArray? = get(key)?.takeIf { it.isJsonArray }?.asJsonArray

    /** lat/lon (null when the scanner has no fix) plus optional alt/acc. */
    private fun JsonObject.fix(): GeoFix? {
        val lat = dbl("lat") ?: return null
        val lon = dbl("lon") ?: return null
        if (lat !in -90.0..90.0 || lon !in -180.0..180.0) return null
        return GeoFix(lat, lon, dbl("alt"), dbl("acc"))
    }
}

/** A turn for the scanner's Map page and the turn list. */
data class RouteTurn(val lat: Double, val lon: Double, val dir: String, val street: String)

/** Commands, phone -> scanner. Key order matches the spec examples. */
sealed class ScannerCommand {
    abstract fun toJson(): String

    data class Start(val session: String) : ScannerCommand() {
        override fun toJson() = obj("start") { addProperty("session", session) }
    }

    data object Stop : ScannerCommand() {
        override fun toJson() = obj("stop") {}
    }

    data class Replay(val from: Int) : ScannerCommand() {
        override fun toJson() = obj("replay") { addProperty("from", from) }
    }

    data class Route(val name: String, val points: List<Pair<Double, Double>>, val turns: List<RouteTurn>) : ScannerCommand() {
        override fun toJson() = obj("route") {
            addProperty("name", name)
            add("points", pointArray(points))
            add("turns", JsonArray().apply {
                turns.forEach { t ->
                    add(JsonObject().apply {
                        addProperty("lat", round5(t.lat))
                        addProperty("lon", round5(t.lon))
                        addProperty("dir", t.dir)
                        addProperty("street", t.street)
                    })
                }
            })
        }
    }

    data class Streets(
        val scanned: List<List<Pair<Double, Double>>>,
        val fresh: List<List<Pair<Double, Double>>>,
    ) : ScannerCommand() {
        override fun toJson() = obj("streets") {
            add("scanned", JsonArray().apply { scanned.forEach { add(pointArray(it)) } })
            add("fresh", JsonArray().apply { fresh.forEach { add(pointArray(it)) } })
        }
    }

    data class Stats(
        val dist: Int,
        val moving: Int,
        val pace: Int?,
        val hr: Int?,
        val fresh: Double?,
        val newNets: Int,
        /**
         * Extension (optional, display-only): the phone's current position,
         * WGS84 degrees, and accuracy in metres. A scanner with no GPS of its
         * own (lite) shows it on its Compass / Map pages; it is never written
         * into rows. Sent only when set (both lat and lon), never as null;
         * old scanners ignore it. Use [withPosition] to attach a fresh fix.
         */
        val lat: Double? = null,
        val lon: Double? = null,
        val acc: Double? = null,
    ) : ScannerCommand() {
        override fun toJson() = obj("stats") {
            addProperty("dist", dist)
            addProperty("moving", moving)
            pace?.let { addProperty("pace", it) }
            hr?.let { addProperty("hr", it) }
            fresh?.let { addProperty("fresh", Math.round(it * 100) / 100.0) }
            addProperty("newNets", newNets)
            if (lat != null && lon != null) {
                addProperty("lat", lat)
                addProperty("lon", lon)
                acc?.let { addProperty("acc", it) }
            }
        }

        /**
         * This stats with the phone's fix attached when it is valid and no older
         * than [POSITION_MAX_AGE_MS] (the Pi treats stats as fresh for 15 s);
         * otherwise with no position at all.
         */
        fun withPosition(lat: Double?, lon: Double?, accM: Double?, ageMs: Long?): Stats {
            val ok = lat != null && lon != null && ageMs != null && ageMs in 0..POSITION_MAX_AGE_MS &&
                lat.isFinite() && lon.isFinite() && kotlin.math.abs(lat) <= 90 && kotlin.math.abs(lon) <= 180 &&
                !(lat == 0.0 && lon == 0.0)
            if (!ok) return copy(lat = null, lon = null, acc = null)
            // ~11 cm and 0.1 m: plenty for an e-ink map, and keeps the line short.
            return copy(
                lat = Math.round(lat!! * 1e6) / 1e6,
                lon = Math.round(lon!! * 1e6) / 1e6,
                acc = accM?.takeIf { it.isFinite() && it >= 0 }?.let { Math.round(it * 10) / 10.0 },
            )
        }

        companion object {
            const val POSITION_MAX_AGE_MS = 10_000L
        }
    }

    data class Settings(
        val flip: Boolean,
        val fields: List<String>,
        val bands: Map<String, Boolean>,
        /** Optional "km" or "mi" (accepted by the Pi in addition to the spec's example). */
        val units: String? = null,
    ) : ScannerCommand() {
        override fun toJson() = obj("settings") {
            addProperty("flip", flip)
            add("fields", JsonArray().apply { fields.forEach { add(it) } })
            add("bands", JsonObject().apply { bands.forEach { (k, v) -> addProperty(k, v) } })
            units?.let { addProperty("units", it) }
        }
    }

    data class Time(val ts: Long) : ScannerCommand() {
        override fun toJson() = obj("time") { addProperty("ts", ts) }
    }

    companion object {
        private fun obj(cmd: String, body: JsonObject.() -> Unit): String =
            JsonObject().apply { addProperty("cmd", cmd); body() }.toString()

        private fun round5(v: Double) = Math.round(v * 100_000) / 100_000.0

        private fun pointArray(points: List<Pair<Double, Double>>) = JsonArray().apply {
            points.forEach { (lat, lon) -> add(JsonArray().apply { add(round5(lat)); add(round5(lon)) }) }
        }
    }
}

/** The e-ink Trip page's selectable fields, in the spec's default order. */
val EINK_TRIP_FIELDS = listOf("dist", "time", "pace", "hr", "elev", "heading", "wifi", "ble", "new", "fresh")
