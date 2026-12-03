package com.warwalking.app.scanner

import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Every event/command example from the spec's "Scanner <-> phone Bluetooth protocol (v1)". */
class ScannerProtocolTest {

    private val hello = """{"t":"hello","seq":0,"proto":1,"fw":"0.1.0","model":"pi-zero-2w","bands":["2.4","5","6","ble"],"gps":true,"compass":true,"session":null}"""
    private val wifi = """{"t":"wifi","seq":12,"ts":1793975400123,"bssid":"aa:bb:cc:dd:ee:ff","ssid":"Home","auth":"[WPA2-PSK-CCMP][ESS]","freq":5180,"ch":36,"rssi":-67,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}"""
    private val ble = """{"t":"ble","seq":13,"ts":1793975400200,"mac":"11:22:33:44:55:66","name":"Fitbit","rssi":-80,"mfr":224,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}"""
    private val status = """{"t":"status","seq":14,"ts":1793975401000,"bat":78,"charging":false,"gps":{"fix":3,"sats":9,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0,"hdop":0.9,"speed":2.8,"course":312.0},"heading":312.0,"radios":{"2.4":201,"5":148,"6":9,"ble":54},"adapter":true,"rows":1203,"session":"2026-11-06T08-15-02","page":"compass"}"""
    private val mark = """{"t":"mark","seq":15,"ts":1793975402000,"lat":30.27903,"lon":-97.73863}"""
    private val ended = """{"t":"ended","seq":16,"session":"2026-11-06T08-15-02","rows":1203,"file":"WigleWifi_2026-11-06T08-15-02.csv"}"""

    @Test fun decodesHello() {
        val e = ScannerEventDecoder.decode(hello) as ScannerEvent.Hello
        assertEquals(0, e.seq)
        assertEquals(1, e.proto)
        assertEquals("0.1.0", e.fw)
        assertEquals("pi-zero-2w", e.model)
        assertEquals(listOf("2.4", "5", "6", "ble"), e.bands)
        assertTrue(e.gps && e.compass)
        assertNull(e.session)
    }

    @Test fun decodesWifi() {
        val e = ScannerEventDecoder.decode(wifi) as ScannerEvent.Wifi
        assertEquals(12, e.seq)
        assertEquals(1793975400123L, e.ts)
        assertEquals("aa:bb:cc:dd:ee:ff", e.bssid)
        assertEquals("Home", e.ssid)
        assertEquals("[WPA2-PSK-CCMP][ESS]", e.auth)
        assertEquals(5180, e.freq)
        assertEquals(36, e.ch)
        assertEquals(-67, e.rssi)
        assertEquals(GeoFix(30.27903, -97.73863, 162.0, 4.0), e.fix)
    }

    @Test fun decodesBle() {
        val e = ScannerEventDecoder.decode(ble) as ScannerEvent.Ble
        assertEquals(13, e.seq)
        assertEquals("11:22:33:44:55:66", e.mac)
        assertEquals("Fitbit", e.name)
        assertEquals(-80, e.rssi)
        assertEquals(224, e.mfr)
        assertEquals(30.27903, e.fix!!.lat, 1e-9)
    }

    @Test fun decodesStatus() {
        val e = ScannerEventDecoder.decode(status) as ScannerEvent.Status
        assertEquals(14, e.seq)
        assertEquals(78, e.battery)
        assertEquals(false, e.charging)
        assertEquals(3, e.gps!!.fix)
        assertEquals(9, e.gps!!.sats)
        assertEquals(0.9, e.gps!!.hdop!!, 1e-9)
        assertEquals(2.8, e.gps!!.speed!!, 1e-9)
        assertEquals(312.0, e.gps!!.course!!, 1e-9)
        assertEquals(312.0, e.heading!!, 1e-9)
        assertEquals(mapOf("2.4" to 201, "5" to 148, "6" to 9, "ble" to 54), e.radios)
        assertTrue(e.adapter)
        assertEquals(1203, e.rows)
        assertEquals("2026-11-06T08-15-02", e.session)
        assertEquals("compass", e.page)
    }

    @Test fun decodesMarkAndEnded() {
        val m = ScannerEventDecoder.decode(mark) as ScannerEvent.Mark
        assertEquals(15, m.seq)
        assertEquals(-97.73863, m.position!!.lon, 1e-9)
        val e = ScannerEventDecoder.decode(ended) as ScannerEvent.Ended
        assertEquals(16, e.seq)
        assertEquals(1203, e.rows)
        assertEquals("WigleWifi_2026-11-06T08-15-02.csv", e.file)
    }

    @Test fun rowsWithoutFixHaveNullPosition() {
        val e = ScannerEventDecoder.decode(
            """{"t":"wifi","seq":20,"ts":1,"bssid":"aa:bb:cc:dd:ee:00","ssid":"","auth":"[ESS]","freq":2412,"ch":1,"rssi":-90,"lat":null,"lon":null,"alt":null,"acc":null}"""
        ) as ScannerEvent.Wifi
        assertNull(e.fix)
    }

    @Test fun unknownAndMalformed() {
        assertTrue(ScannerEventDecoder.decode("""{"t":"future","seq":3}""") is ScannerEvent.Unknown)
        assertNull(ScannerEventDecoder.decode("not json"))
        assertNull(ScannerEventDecoder.decode("""{"seq":3}"""))
        assertNull(ScannerEventDecoder.decode("""[1,2]"""))
    }

    private fun assertJson(expected: String, actual: String) {
        assertEquals(JsonParser.parseString(expected), JsonParser.parseString(actual))
    }

    @Test fun encodesEveryCommandExample() {
        assertEquals("""{"cmd":"start","session":"2026-11-06T08-15-02"}""", ScannerCommand.Start("2026-11-06T08-15-02").toJson())
        assertEquals("""{"cmd":"stop"}""", ScannerCommand.Stop.toJson())
        assertEquals("""{"cmd":"replay","from":1180}""", ScannerCommand.Replay(1180).toJson())
        assertJson(
            """{"cmd":"route","name":"Fresh 5k","points":[[30.27,-97.73],[30.28,-97.73]],"turns":[{"lat":30.28,"lon":-97.73,"dir":"right","street":"Elm St"}]}""",
            ScannerCommand.Route("Fresh 5k", listOf(30.27 to -97.73, 30.28 to -97.73), listOf(RouteTurn(30.28, -97.73, "right", "Elm St"))).toJson()
        )
        assertJson(
            """{"cmd":"streets","scanned":[[[30.27,-97.73],[30.28,-97.73]]],"fresh":[[[30.27,-97.74],[30.28,-97.74]]]}""",
            ScannerCommand.Streets(listOf(listOf(30.27 to -97.73, 30.28 to -97.73)), listOf(listOf(30.27 to -97.74, 30.28 to -97.74))).toJson()
        )
        assertEquals(
            """{"cmd":"stats","dist":3410,"moving":1457,"pace":352,"hr":152,"fresh":0.71,"newNets":38}""",
            ScannerCommand.Stats(3410, 1457, 352, 152, 0.71, 38).toJson()
        )
        assertEquals(
            """{"cmd":"settings","flip":false,"fields":["dist","time","pace","hr","elev","heading","wifi","ble","new","fresh"],"bands":{"2.4":true,"5":true,"6":true,"ble":true}}""",
            ScannerCommand.Settings(false, EINK_TRIP_FIELDS, mapOf("2.4" to true, "5" to true, "6" to true, "ble" to true)).toJson()
        )
        // The app always adds the optional units key.
        assertEquals(
            """{"cmd":"settings","flip":true,"fields":["dist","time","pace","hr","elev","heading","wifi","ble","new","fresh"],"bands":{"2.4":true,"5":false,"6":true,"ble":true},"units":"mi"}""",
            EinkSettings(flip = true, bands = mapOf("5" to false)).toCommand(useMiles = true).toJson()
        )
        assertEquals("""{"cmd":"time","ts":1793975400000}""", ScannerCommand.Time(1793975400000L).toJson())
    }

    @Test fun statsOmitsUnknownHrAndFresh() {
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"newNets":0}""", ScannerCommand.Stats(10, 5, null, null, null, 0).toJson())
    }

    @Test fun statsWithoutPositionOmitsKeys() {
        val plain = ScannerCommand.Stats(10, 5, null, null, null, 0)
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"newNets":0}""", plain.withPosition(null, null, null, null).toJson())
        // Stale (over 10 s) or invalid fixes are left out, never sent as null.
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"newNets":0}""", plain.withPosition(30.2, -97.7, 5.0, 11_000L).toJson())
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"newNets":0}""", plain.withPosition(91.0, 0.0, 5.0, 0L).toJson())
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"newNets":0}""", plain.withPosition(30.2, -97.7, 5.0, -1L).toJson())
    }

    @Test fun statsWithPosition() {
        val json = ScannerCommand.Stats(10, 5, 300, null, 0.5, 2).withPosition(30.26721234, -97.74314567, 4.86, 2_000L).toJson()
        assertEquals("""{"cmd":"stats","dist":10,"moving":5,"pace":300,"fresh":0.5,"newNets":2,"lat":30.267212,"lon":-97.743146,"acc":4.9}""", json)
        assertTrue(json.length < 1024)
        // No accuracy: lat/lon only.
        assertEquals("""{"cmd":"stats","dist":1,"moving":1,"newNets":0,"lat":1.5,"lon":2.5}""",
            ScannerCommand.Stats(1, 1, null, null, null, 0).withPosition(1.5, 2.5, null, 0L).toJson())
    }

    @Test fun liteScannerProfile() {
        fun hello(bands: List<String>, gps: Boolean) = ScannerEvent.Hello(0, 1, "1", "pi-zero-2w", bands, gps, gps, null)
        val lite = ScannerProfile.from(hello(listOf("2.4", "ble"), gps = false))
        assertTrue(lite.isLite)
        assertEquals(listOf(RadioBand.GHZ_24, RadioBand.BLE), lite.visibleBands)
        assertEquals("Lite scanner · 2.4 GHz + BLE · phone GPS", lite.liteSummary)
        assertEquals("Phone", lite.geotagSourceLabel)

        val full = ScannerProfile.from(hello(listOf("2.4", "5", "6", "ble"), gps = true))
        assertTrue(!full.isLite)
        assertNull(full.liteSummary)
        assertNull(full.geotagSourceLabel)
        assertEquals(RadioBand.entries.toList(), full.visibleBands)

        // No hello yet: nothing hidden, no lite line.
        assertTrue(!ScannerProfile.from(null).isLite)
        assertEquals(RadioBand.entries.toList(), ScannerProfile.from(null).visibleBands)

        // 6E stick but no GPS: phone geotags, all bands shown.
        val noGps = ScannerProfile.from(hello(listOf("2.4", "5", "6", "ble"), gps = false))
        assertTrue(noGps.isLite)
        assertEquals(RadioBand.entries.toList(), noGps.visibleBands)
        assertEquals("Phone", noGps.geotagSourceLabel)
    }

    @Test fun framerReassemblesSplitMessages() {
        val framer = LineFramer()
        val bytes = (wifi + "\n" + ble + "\n").toByteArray()
        val out = mutableListOf<String>()
        bytes.toList().chunked(20).forEach { out += framer.feed(it.toByteArray()) }
        assertEquals(listOf(wifi, ble), out)
        assertEquals(0, framer.pendingBytes)
    }

    @Test fun framerHandlesMultipleMessagesInOneChunkAndCrLf() {
        val framer = LineFramer()
        assertEquals(listOf(hello, mark), framer.feed("$hello\r\n\n$mark\n$ended".toByteArray()))
        assertEquals(listOf(ended), framer.feed("\n".toByteArray()))
    }

    @Test fun framerKeepsUtf8SplitAcrossChunks() {
        val msg = """{"t":"wifi","seq":1,"ts":1,"bssid":"aa:bb:cc:dd:ee:ff","ssid":"Café ☕","freq":2412,"rssi":-50,"lat":1.0,"lon":2.0}"""
        val bytes = (msg + "\n").toByteArray(Charsets.UTF_8)
        val framer = LineFramer()
        val out = mutableListOf<String>()
        // 1-byte chunks guarantee every multi-byte character is split.
        bytes.forEach { out += framer.feed(byteArrayOf(it)) }
        assertEquals(listOf(msg), out)
        assertEquals("Café ☕", (ScannerEventDecoder.decode(out.single()) as ScannerEvent.Wifi).ssid)
    }

    @Test fun framerDropsRunawayBuffer() {
        val framer = LineFramer(maxBuffer = 100)
        framer.feed(ByteArray(150) { 'x'.code.toByte() })
        assertTrue(framer.pendingBytes <= 100)
        assertEquals(listOf(mark), framer.feed("\n$mark\n".toByteArray()).filter { it.startsWith("{") })
    }

    @Test fun chunkingRoundTripsThroughFramer() {
        val json = ScannerCommand.Route("Loop", List(50) { 30.0 + it * 0.001 to -97.0 }, emptyList()).toJson()
        val chunks = chunkMessage(json, payloadForMtu(23))
        assertTrue(chunks.all { it.size <= 20 })
        val framer = LineFramer()
        val out = chunks.flatMap { framer.feed(it) }
        assertEquals(listOf(json), out)
    }

    @Test fun payloadForMtu() {
        assertEquals(20, payloadForMtu(23))
        assertEquals(182, payloadForMtu(185))
        assertEquals(509, payloadForMtu(517))
    }
}
