package com.warwalking.app.storage

import com.warwalking.app.scanner.ScannerEvent
import com.warwalking.app.scanner.ScannerEventDecoder
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File
import java.time.Instant

/** docs/protocol/wigle-csv.md, byte for byte (the iOS WigleCSVTests check the same bytes). */
class WigleCsvTest {
    private fun t(s: String) = Instant.parse(s).toEpochMilli()

    private val expected = """
WigleWifi-1.6,appRelease=WarWalker-iOS-0.1.0,model=iPhone17 1,release=27.0,device=WarWalker-3F2A,display=iOS 27.0,board=pi-zero-2w,brand=Apple,star=Sol,body=3,subBody=0
MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type
a0:b1:c2:d3:e4:f5,HomeNet,[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS],2026-11-06 14:30:00,6,2437,-58,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f6,HomeNet-5G,[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS],2026-11-06 14:30:00,36,5180,-66,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f7,HomeNet-6E,[RSN-SAE-CCMP][ESS],2026-11-06 14:30:00,1,5955,-71,30.2672,-97.7431,151.2,4.5,,,WIFI
a0:b1:c2:d3:e4:f8,"Cafe, Guest",[RSN-SAE-CCMP][ESS],2026-11-06 14:30:01,33,6115,-74,30.2672,-97.7431,151.2,4.5,,,WIFI
f4:5c:89:aa:bb:cc,Demo Watch,Misc [LE],2026-11-06 14:30:02,,,-64,30.2672,-97.7431,151.2,4.5,,76,BLE
c0:ff:ee:00:00:01,,Misc [LE],2026-11-06 14:30:02,,,-90,30.2672,-97.7431,151.2,4.5,,,BLE
""".trimStart('\n')

    private fun wifi(mac: String, ssid: String, auth: String, time: String, freq: Int, rssi: Int) =
        WigleCsv.row(mac, ssid, auth, t(time), null, freq, rssi, 30.2672, -97.7431, 151.2, 4.5, isBle = false)

    private fun ble(mac: String, name: String, time: String, rssi: Int, mfr: Int?) =
        WigleCsv.row(mac, name, "ignored for BLE", t(time), null, null, rssi, 30.2672, -97.7431, 151.2, 4.5, isBle = true, mfgrId = mfr)

    @Test fun docExampleByteForByte() {
        val text = WigleCsv.header("WarWalker-iOS-0.1.0", "iPhone17,1", "27.0", "WarWalker-3F2A", "iOS 27.0", "pi-zero-2w", "Apple") +
            wifi("A0:B1:C2:D3:E4:F5", "HomeNet", "[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS]", "2026-11-06T14:30:00Z", 2437, -58) +
            wifi("a0:b1:c2:d3:e4:f6", "HomeNet-5G", "[WPA2-PSK-CCMP][RSN-PSK-CCMP][ESS]", "2026-11-06T14:30:00Z", 5180, -66) +
            wifi("a0:b1:c2:d3:e4:f7", "HomeNet-6E", "[RSN-SAE-CCMP][ESS]", "2026-11-06T14:30:00Z", 5955, -71) +
            wifi("a0:b1:c2:d3:e4:f8", "Cafe, Guest", "[RSN-SAE-CCMP][ESS]", "2026-11-06T14:30:01Z", 6115, -74) +
            ble("f4:5c:89:aa:bb:cc", "Demo Watch", "2026-11-06T14:30:02Z", -64, 76) +
            ble("c0:ff:ee:00:00:01", "", "2026-11-06T14:30:02Z", -90, null)
        assertEquals(expected, text)
    }

    @Test fun firstSeenIsUtcAndNumbersRoundTrip() {
        val r = WigleCsv.row("aa:bb:cc:dd:ee:ff", "x", "[ESS]", 0L, 6, 2437, -1, 1.0E-5, 162.0, 0.0, 0.0, isBle = false)
        assertEquals("aa:bb:cc:dd:ee:ff,x,[ESS],1970-01-01 00:00:00,6,2437,-1,0.00001,162.0,0.0,0.0,,,WIFI\n", r)
        assertEquals("\"a\nb \"\"q\"\"\"", WigleCsv.field("a\nb \"q\""))
        assertEquals("\"cr\r\"", WigleCsv.field("cr\r"))
    }

    @Test fun piSixGhzRowsKeepTheirFrequency() {
        val dir = System.getProperty("warwalker.fixtures")?.let(::File) ?: File("../../docs/protocol/fixtures")
        val sixE = File(dir, "events.jsonl").readLines().mapNotNull(ScannerEventDecoder::decode)
            .filterIsInstance<ScannerEvent.Wifi>().first { it.freq == 5955 }
        val row = WigleCsv.row(sixE.bssid, sixE.ssid, sixE.auth, sixE.ts, sixE.ch, sixE.freq, sixE.rssi,
            sixE.fix!!.lat, sixE.fix!!.lon, sixE.fix!!.alt!!, sixE.fix!!.acc!!, isBle = false)
        assertEquals("1,5955", row.split(',').let { "${it[4]},${it[5]}" })
        // No channel from the scanner: derived from the frequency (WiGLE's rule).
        val derived = WigleCsv.row("aa:bb:cc:dd:ee:ff", "", "", 0L, 0, 6115, -70, 1.0, 1.0, 0.0, 0.0, isBle = false)
        assertEquals("33,6115", derived.split(',').let { "${it[4]},${it[5]}" })
    }

    @Test fun readsBothVersionsByColumnName() {
        val v16 = WigleCsv.parseRows(expected)
        assertEquals(6, v16.size)
        assertEquals(5955, v16[2].freqMhz)
        assertEquals("BLE", v16[4].type)
        assertEquals(t("2026-11-06T14:30:02Z"), v16[4].timeMs)
        val v14 = WigleCsv.parseRows(
            "WigleWifi-1.4,appRelease=1.0.0,model=x\n" +
                "MAC,SSID,AuthMode,FirstSeen,Channel,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,Type\n" +
                "aa:bb:cc:dd:ee:ff,\"a,b\",[ESS],2026-11-06 14:30:00,36,-60,1.0,2.0,3.0,4.0,WIFI\n"
        )
        assertEquals(1, v14.size)
        assertEquals(36, v14[0].channel)
        assertEquals(null, v14[0].freqMhz)
    }
}
