package com.warwalking.app.map

import com.warwalking.app.geo.LatLon
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TargetsTest {
    private fun s(mac: String, rssi: Int, lat: Double, lon: Double, t: Long, band: String? = "2.4", ssid: String = "Net",
                  open: Boolean = false, isNew: Boolean = false) =
        Sighting(mac, ssid, band, rssi, lat, lon, t, open, isNew, "phone")

    @Test fun centroidIsPulledTowardStrongerSightings() {
        val t = Targets.of(listOf(s("a", -40, 0.0, 0.0, 1), s("a", -80, 0.0, 0.001, 2)))
        assertTrue("estimate should be near the -40 dBm sighting", t.lon < 0.0001)
        assertEquals(-40, t.bestRssi)
        assertEquals(2, t.sightings)
        assertEquals(1L, t.firstSeenMs)
        assertEquals(2L, t.lastSeenMs)
    }

    @Test fun equalSignalsAverage() {
        val t = Targets.of(listOf(s("a", -60, 0.0, 0.0, 1), s("a", -60, 0.002, 0.002, 2)))
        assertEquals(0.001, t.lat, 1e-9)
        assertEquals(0.001, t.lon, 1e-9)
    }

    @Test fun buildGroupsByMacCaseInsensitiveAndKeepsFlags() {
        val list = Targets.build(listOf(
            s("AA:BB", -50, 0.0, 0.0, 1, ssid = ""), s("aa:bb", -55, 0.0, 0.0, 2, ssid = "Cafe", isNew = true),
            s("cc", -70, 0.0, 0.0, 3, band = "ble"),
        ))
        assertEquals(2, list.size)
        val a = list.first { it.mac.equals("aa:bb", true) }
        assertEquals("Cafe", a.ssid)
        assertTrue(a.isNew)
    }

    @Test fun openDetection() {
        assertTrue(Targets.isOpen("[ESS]", false))
        assertFalse(Targets.isOpen("[WPA2-PSK-CCMP][ESS]", false))
        assertFalse(Targets.isOpen("[RSN-SAE]", false))
        assertFalse(Targets.isOpen("[BLE]", true))
    }

    @Test fun filterAndSort() {
        val ts = Targets.build(listOf(
            s("1", -80, 0.0, 0.0, 10, band = "2.4", ssid = "Home", open = true),
            s("2", -40, 0.01, 0.0, 20, band = "5", ssid = "Office", isNew = true),
            s("3", -60, 0.001, 0.0, 30, band = "ble", ssid = "Buds"),
        ))
        assertEquals(listOf("3", "2", "1"), Targets.sort(ts, TargetSort.NEWEST, null).map { it.mac })
        assertEquals(listOf("2", "3", "1"), Targets.sort(ts, TargetSort.STRONGEST, null).map { it.mac })
        assertEquals(listOf("1", "3", "2"), Targets.sort(ts, TargetSort.NEAREST, LatLon(0.0, 0.0)).map { it.mac })
        assertEquals(listOf("2"), Targets.filter(ts, TargetFilter(query = "off")).map { it.mac })
        assertEquals(listOf("2"), Targets.filter(ts, TargetFilter(newOnly = true)).map { it.mac })
        assertEquals(listOf("1"), Targets.filter(ts, TargetFilter(openOnly = true)).map { it.mac })
        assertEquals(setOf("1", "3"), Targets.filter(ts, TargetFilter(bands = setOf("2.4", "ble"))).map { it.mac }.toSet())
    }
}

class DotDecimatorTest {
    private fun t(mac: String, lat: Double, lon: Double, rssi: Int = -70, isNew: Boolean = false) =
        Target(mac, "", "2.4", false, isNew, lat, lon, 0, 0, rssi, 1)

    @Test fun nearbyTargetsCollapseIntoOneDotPreferringNewThenStrongest() {
        val ts = listOf(t("a", 45.0, -122.0, -40), t("b", 45.00001, -122.00001, -80, isNew = true), t("c", 45.000015, -122.0, -50))
        val dots = DotDecimator.decimate(ts, cellMeters = 50.0)
        assertEquals(1, dots.size)
        assertEquals("b", dots[0].mac)
        assertEquals(3, dots[0].count)
        assertTrue(dots[0].isNew)
    }

    @Test fun farApartTargetsStaySeparate() {
        val ts = listOf(t("a", 45.0, -122.0), t("b", 45.01, -122.0), t("c", 45.0, -122.01))
        assertEquals(3, DotDecimator.decimate(ts, cellMeters = 20.0).size)
    }

    @Test fun capsDotCountKeepingNewAndBiggestClusters() {
        val ts = (0 until 1000).map { i -> t("m$i", 45.0 + i * 0.001, -122.0, isNew = i == 999) }
        val dots = DotDecimator.decimate(ts, cellMeters = 10.0, maxDots = 50)
        assertEquals(50, dots.size)
        assertEquals("m999", dots.first().mac)
    }

    @Test fun emptyAndMetersPerPixel() {
        assertTrue(DotDecimator.decimate(emptyList(), 10.0).isEmpty())
        // MapLibre (512 px tiles): ~0.6 m/px at zoom 17 on the equator.
        assertEquals(0.597, DotDecimator.metersForPixels(1.0, 17.0, 0.0), 0.01)
    }
}

class SignalCoverageTest {
    @Test fun hexCenterRoundTrips() {
        val g = HexGrid(35.0)
        val (q, r) = g.hex(45.5231, -122.6765)
        val (la, lo) = g.center(q, r)
        assertEquals(q to r, g.hex(la, lo))
        assertEquals(6, g.corners(q, r).size)
    }

    @Test fun binsByCellKeepingBestSignalAndBandFilter() {
        fun s(rssi: Int, band: String, lat: Double) = Sighting("m", "", band, rssi, lat, -122.0, 0, false, false, "phone")
        val list = listOf(s(-70, "2.4", 45.0), s(-50, "2.4", 45.00001), s(-30, "5", 45.0), s(-60, "2.4", 45.01))
        val all24 = SignalCoverage.bin(list, "2.4")
        assertEquals(2, all24.size)
        val near = all24.first { it.count == 2 }
        assertEquals(-50, near.bestRssi)
        assertEquals(-30, SignalCoverage.bin(list, "5").single().bestRssi)
        assertEquals(SignalLevel.STRONG, SignalCoverage.level(-50))
        assertEquals(SignalLevel.MEDIUM, SignalCoverage.level(-75))
        assertEquals(SignalLevel.WEAK, SignalCoverage.level(-90))
    }
}

class SightingStoreTest {
    @Test fun encodeDecodeRoundTripKeepsCommasInSsid() {
        val s = Sighting("AA:BB:CC:DD:EE:FF", "Cafe, Guest", "5", -61, 30.123456, -97.654321, 1_700_000_000_000, true, true, "scanner")
        assertEquals(s, SightingStore.decode(SightingStore.encode(s)))
        val ble = s.copy(band = null, ssid = "", open = false, isNew = false, source = "phone")
        assertEquals(ble, SightingStore.decode(SightingStore.encode(ble)))
        assertEquals(null, SightingStore.decode("garbage"))
    }
}

class NextTurnTest {
    private val pts = (0..10).map { LatLon(0.0, it * 0.001) } // eastward, ~111 m per step
    private val turns = listOf(
        com.warwalking.app.scanner.RouteTurn(0.0, 0.003, "left", "A St"),
        com.warwalking.app.scanner.RouteTurn(0.0, 0.007, "right", "B St"),
        com.warwalking.app.scanner.RouteTurn(0.0, 0.010, "arrive", "start"),
    )

    @Test fun findsFirstTurnAhead() {
        val a = NextTurn.find(pts, turns, LatLon(0.0, 0.0011))!!
        assertEquals("A St", a.turn.street)
        assertEquals(222.6, a.meters, 2.0)
        assertEquals("B St", NextTurn.find(pts, turns, LatLon(0.0, 0.004))!!.turn.street)
        assertEquals("arrive", NextTurn.find(pts, turns, LatLon(0.0, 0.0095))!!.turn.dir)
        assertEquals(null, NextTurn.find(pts, turns, LatLon(0.0, 0.010)))
    }
}
