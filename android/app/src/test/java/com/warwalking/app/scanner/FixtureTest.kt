package com.warwalking.app.scanner

import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonNull
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The shared golden fixtures (docs/protocol/fixtures, written by the Pi
 * reference implementation), read in place: every file is decoded,
 * round-tripped, reassembled from its chunk streams, and the scripted
 * replay/rollover sessions are run through [ScannerSession].
 */
class FixtureTest {

    private val dir: File = (System.getProperty("warwalker.fixtures")?.let(::File)
        ?: File("../../docs/protocol/fixtures")).also { require(it.isDirectory) { "fixtures not found at $it" } }

    private fun lines(name: String) = File(dir, name).readText(Charsets.UTF_8).split('\n').filter { it.isNotEmpty() }

    /** "Same JSON values": a null member equals an absent one (the Pi writes nulls, Kotlin omits them). */
    private fun norm(e: JsonElement): JsonElement = when {
        e.isJsonObject -> JsonObject().also { o ->
            e.asJsonObject.entrySet().forEach { (k, v) -> if (!v.isJsonNull) o.add(k, norm(v)) }
        }
        e.isJsonArray -> JsonArray().also { a -> e.asJsonArray.forEach { a.add(norm(it)) } }
        else -> e
    }

    private fun assertSameJson(expected: String, actual: JsonElement) =
        assertEquals(expected, norm(JsonParser.parseString(expected)), norm(actual))

    // --- events.jsonl -------------------------------------------------------

    private fun JsonObject.fix(f: GeoFix?) {
        addProperty("lat", f?.lat); addProperty("lon", f?.lon); addProperty("alt", f?.alt); addProperty("acc", f?.acc)
    }

    /** Test-side encoder (the app only decodes events), to prove nothing is lost in decoding. */
    private fun encode(e: ScannerEvent): JsonElement = JsonObject().apply {
        when (e) {
            is ScannerEvent.Hello -> {
                addProperty("t", "hello"); addProperty("seq", e.seq); addProperty("proto", e.proto)
                addProperty("fw", e.fw); addProperty("model", e.model)
                add("bands", JsonArray().apply { e.bands.forEach { add(it) } })
                addProperty("gps", e.gps); addProperty("compass", e.compass); addProperty("session", e.session)
            }
            is ScannerEvent.Wifi -> {
                addProperty("t", "wifi"); addProperty("seq", e.seq); addProperty("ts", e.ts)
                addProperty("bssid", e.bssid); addProperty("ssid", e.ssid); addProperty("auth", e.auth)
                addProperty("freq", e.freq); addProperty("ch", e.ch); addProperty("rssi", e.rssi); fix(e.fix)
            }
            is ScannerEvent.Ble -> {
                addProperty("t", "ble"); addProperty("seq", e.seq); addProperty("ts", e.ts)
                addProperty("mac", e.mac); addProperty("name", e.name); addProperty("rssi", e.rssi)
                addProperty("mfr", e.mfr); fix(e.fix)
            }
            is ScannerEvent.Status -> {
                addProperty("t", "status"); addProperty("seq", e.seq); addProperty("ts", e.ts)
                addProperty("bat", e.battery); addProperty("charging", e.charging)
                e.gps?.let { g ->
                    add("gps", JsonObject().apply {
                        addProperty("fix", g.fix); addProperty("sats", g.sats); fix(g.position)
                        addProperty("hdop", g.hdop); addProperty("speed", g.speed); addProperty("course", g.course)
                    })
                }
                addProperty("heading", e.heading)
                add("radios", JsonObject().apply { e.radios.forEach { (k, v) -> addProperty(k, v) } })
                addProperty("adapter", e.adapter); addProperty("rows", e.rows)
                addProperty("session", e.session); addProperty("page", e.page)
            }
            is ScannerEvent.Mark -> {
                addProperty("t", "mark"); addProperty("seq", e.seq); addProperty("ts", e.ts)
                addProperty("lat", e.position?.lat); addProperty("lon", e.position?.lon)
            }
            is ScannerEvent.Ended -> {
                addProperty("t", "ended"); addProperty("seq", e.seq); addProperty("session", e.session)
                addProperty("rows", e.rows); addProperty("file", e.file)
            }
            is ScannerEvent.Unknown -> error("unknown types are not round-tripped")
        }
    }

    @Test fun eventsDecodeAndRoundTrip() {
        val all = lines("events.jsonl")
        assertEquals(18, all.size)
        for (line in all) {
            val e = ScannerEventDecoder.decode(line)
            assertNotNull("decodes: $line", e)
            if (e is ScannerEvent.Unknown) {
                assertEquals("future", e.type)
                assertEquals(99, e.seq)
            } else {
                assertSameJson(line, encode(e!!))
            }
        }
        val decoded = all.mapNotNull(ScannerEventDecoder::decode)
        // 6 GHz channel 1 is told apart from 2.4 GHz channel 1 by its frequency.
        val sixE = decoded.filterIsInstance<ScannerEvent.Wifi>().first { it.freq == 5955 }
        assertEquals(1, sixE.ch)
        assertEquals(RadioBand.GHZ_6, RadioBand.forFrequency(sixE.freq))
        assertEquals(1, channelForFrequency(5955))
        assertEquals(33, channelForFrequency(6115))
        assertTrue(decoded.any { it is ScannerEvent.Wifi && it.ssid == "Café ☕ 東京 🛜" })
        assertTrue(decoded.any { it is ScannerEvent.Wifi && it.ssid == "say \"hi\", \\ back\nslash\t\u0001" })
        assertTrue(decoded.any { it is ScannerEvent.Wifi && it.ssid.isEmpty() })
        assertTrue(decoded.any { it is ScannerEvent.Wifi && it.ssid == "NoFixYet" && it.fix == null })
        assertTrue(decoded.any { it is ScannerEvent.Ble && it.mfr == 76 })
        assertTrue(decoded.any { it is ScannerEvent.Ble && it.mfr == null && it.name.isEmpty() })
    }

    // --- commands.jsonl -----------------------------------------------------

    /** Test-side command decoder; the app's own encoder (toJson) must give back the same JSON. */
    private fun decodeCommand(line: String): ScannerCommand {
        val o = JsonParser.parseString(line).asJsonObject
        fun pts(a: JsonArray) = a.map { p -> p.asJsonArray.let { it[0].asDouble to it[1].asDouble } }
        fun intOrNull(k: String) = o.get(k)?.takeUnless { it.isJsonNull }?.asDouble?.toInt()
        return when (o["cmd"].asString) {
            "start" -> ScannerCommand.Start(o["session"].asString)
            "stop" -> ScannerCommand.Stop
            "replay" -> ScannerCommand.Replay(o["from"].asInt)
            "route" -> ScannerCommand.Route(
                o["name"].asString, pts(o["points"].asJsonArray),
                o["turns"].asJsonArray.map { t ->
                    t.asJsonObject.let { RouteTurn(it["lat"].asDouble, it["lon"].asDouble, it["dir"].asString, it["street"].asString) }
                },
            )
            "streets" -> ScannerCommand.Streets(
                o["scanned"].asJsonArray.map { pts(it.asJsonArray) }, o["fresh"].asJsonArray.map { pts(it.asJsonArray) },
            )
            "stats" -> ScannerCommand.Stats(
                o["dist"].asDouble.toInt(), o["moving"].asInt, intOrNull("pace"), intOrNull("hr"),
                o.get("fresh")?.takeUnless { it.isJsonNull }?.asDouble, o["newNets"].asInt,
            )
            "settings" -> ScannerCommand.Settings(
                o["flip"].asBoolean, o["fields"].asJsonArray.map { it.asString },
                o["bands"].asJsonObject.entrySet().associate { it.key to it.value.asBoolean }, o["units"]?.asString,
            )
            "time" -> ScannerCommand.Time(o["ts"].asLong)
            else -> error("unknown command $line")
        }
    }

    @Test fun commandsRoundTrip() {
        val all = lines("commands.jsonl")
        assertEquals(10, all.size)
        for (line in all) assertSameJson(line, JsonParser.parseString(decodeCommand(line).toJson()))
        // settings carries units.
        assertTrue(all.any { it.contains("\"units\":\"mi\"") })
    }

    // --- chunk streams --------------------------------------------------------

    private fun hexChunks(name: String) = lines(name).map { h ->
        ByteArray(h.length / 2) { i -> h.substring(2 * i, 2 * i + 2).toInt(16).toByte() }
    }

    private fun reassembles(name: String) {
        val framer = LineFramer()
        val out = hexChunks(name).flatMap { framer.feed(it) }
        assertEquals(lines("stream.jsonl"), out)
        assertEquals(0, framer.pendingBytes)
        out.forEach { assertNotNull(ScannerEventDecoder.decode(it)) }
    }

    @Test fun stream20ByteChunksReassemble() = reassembles("stream-chunks-20.hex")
    @Test fun stream185ByteChunksReassemble() = reassembles("stream-chunks-185.hex")

    @Test fun ourChunkerMatchesThePi() {
        // chunkMessage cuts the same way as the Pi's protocol.chunk.
        val stream = File(dir, "stream.jsonl").readBytes()
        for ((size, name) in listOf(20 to "stream-chunks-20.hex", 185 to "stream-chunks-185.hex")) {
            val joined = hexChunks(name).fold(ByteArray(0)) { a, b -> a + b }
            assertTrue(stream.contentEquals(joined))
            val ours = lines("stream.jsonl").flatMap { chunkMessage(it, size) }.fold(ByteArray(0)) { a, b -> a + b }
            assertTrue(stream.contentEquals(ours))
        }
    }

    // --- line cap -------------------------------------------------------------

    @Test fun lineAtCapIsAccepted() {
        val bytes = File(dir, "line-at-cap.jsonl").readBytes()
        assertEquals(65_537, bytes.size) // 65,536 + '\n'
        val framer = LineFramer()
        val out = bytes.toList().chunked(509).flatMap { framer.feed(it.toByteArray()) }
        assertEquals(1, out.size)
        assertEquals(65_536, out[0].toByteArray(Charsets.UTF_8).size)
        val o = JsonParser.parseString(out[0]).asJsonObject
        assertEquals("streets", o["cmd"].asString)
        assertEquals(ScannerLink.MAX_LINE_BYTES, out[0].toByteArray(Charsets.UTF_8).size)
    }

    @Test fun lineOverCapIsDroppedAndTheNextLineStillArrives() {
        val bytes = File(dir, "line-over-cap.jsonl").readBytes()
        assertEquals(65_538, bytes.size)
        val framer = LineFramer()
        val next = """{"t":"mark","seq":5,"ts":1,"lat":30.0,"lon":-97.0}""" + "\n"
        val all = bytes + next.toByteArray()
        val out = all.toList().chunked(20).flatMap { framer.feed(it.toByteArray()) }
        assertEquals(listOf(next.trimEnd('\n')), out)
        assertEquals(0, framer.pendingBytes)
    }

    // --- scripted sessions ------------------------------------------------------

    private data class Step(val dir: String, val msg: JsonElement)

    private fun script(name: String) = lines(name).map { l ->
        JsonParser.parseString(l).asJsonObject.let { Step(it["dir"].asString, it["msg"] ?: JsonNull.INSTANCE) }
    }

    @Test fun replayGapAsksFromFirstGapAndSettles() {
        val session = "2026-11-06T08-15-02"
        val s = ScannerSession(now = { 0L })
        s.beginWalk(session, linked = false)
        // Linked at connect time, the scanner already on our session.
        assertEquals(listOf(ScannerCommand.Replay(0)), s.onConnected(session))
        val sent = mutableListOf<ScannerCommand>()
        val delivered = mutableListOf<Int>()
        var linkUp = true
        for (step in script("replay-gap.jsonl")) {
            when (step.dir) {
                "note" -> {
                    val note = step.msg.asString
                    if (note.startsWith("link drops")) linkUp = false
                }
                "scanner" -> {
                    val e = ScannerEventDecoder.decode(step.msg.toString())!!
                    if (e is ScannerEvent.Hello && !linkUp) {
                        // Reconnect: the info read shows the same session.
                        linkUp = true
                        sent += s.onConnected(e.session)
                    } else {
                        val o = s.onEvent(e)
                        sent += o.send
                        o.deliver?.takeIf { it !is ScannerEvent.Status }?.let { delivered += it.seq }
                    }
                }
                "phone" -> assertEquals(
                    "phone sends what the script expects", JsonParser.parseString(step.msg.toString()),
                    JsonParser.parseString(sent.removeAt(0).toJson()),
                )
            }
        }
        assertTrue("no second replay: $sent", sent.isEmpty())
        assertEquals(listOf(1, 2, 4, 5, 6, 8, 9, 10, 12), delivered)
        assertEquals(14, s.seqs.floor)
        assertFalse(s.seqs.hasGaps)
        assertEquals(null, s.seqs.replay)
    }

    @Test fun sessionRolloverIgnoresOldSessionUntilConfirmed() {
        val session = "2026-11-06T08-15-02"
        val s = ScannerSession(now = { 0L })
        val delivered = mutableListOf<String>()
        var walking = false
        for (step in script("session-rollover.jsonl")) {
            when (step.dir) {
                "phone" -> {
                    val o = step.msg.asJsonObject
                    when (o["cmd"].asString) {
                        "start" -> if (!walking) {
                            walking = true
                            assertEquals(listOf(ScannerCommand.Start(session)), s.beginWalk(session, linked = true))
                        } else {
                            // Re-sent start (reconnect without a readable hello).
                            assertEquals(listOf(ScannerCommand.Start(session)), s.onConnected(null))
                        }
                        "stop" -> s.endWalk()
                        else -> Unit
                    }
                }
                "scanner" -> {
                    val e = ScannerEventDecoder.decode(step.msg.toString())!!
                    val o = s.onEvent(e)
                    assertTrue(o.send.isEmpty())
                    when (val d = o.deliver) {
                        is ScannerEvent.Wifi -> delivered += d.ssid
                        is ScannerEvent.Ble -> delivered += d.name
                        else -> Unit
                    }
                }
            }
        }
        assertEquals(listOf("New1", "New2"), delivered)
    }
}
