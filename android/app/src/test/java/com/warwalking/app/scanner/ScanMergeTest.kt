package com.warwalking.app.scanner

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ScanMergeTest {

    @Test fun bandsByFrequency() {
        assertEquals(RadioBand.GHZ_24, RadioBand.forFrequency(2412))
        assertEquals(RadioBand.GHZ_24, RadioBand.forFrequency(2484))
        assertEquals(RadioBand.GHZ_5, RadioBand.forFrequency(5180))
        assertEquals(RadioBand.GHZ_5, RadioBand.forFrequency(5825))
        assertEquals(RadioBand.GHZ_6, RadioBand.forFrequency(5955))
        assertEquals(RadioBand.GHZ_6, RadioBand.forFrequency(7115))
        assertNull(RadioBand.forFrequency(900))
    }

    @Test fun channels() {
        assertEquals(1, channelForFrequency(2412))
        assertEquals(6, channelForFrequency(2437))
        assertEquals(14, channelForFrequency(2484))
        assertEquals(36, channelForFrequency(5180))
        assertEquals(165, channelForFrequency(5825))
        assertEquals(1, channelForFrequency(5955))
        assertEquals(233, channelForFrequency(7115))
    }

    private val scannerFix = GeoFix(30.0, -97.0, 160.0, 8.0)
    private val phoneFix = GeoFix(30.1, -97.1, 150.0, 4.0)

    @Test fun scannerFixUsedWhenPhoneMissingOrWorse() {
        assertEquals(scannerFix, FixResolver.resolve(scannerFix, null, 1000))
        val worsePhone = TimedFix(phoneFix.copy(acc = 20.0), 1000)
        assertEquals(scannerFix, FixResolver.resolve(scannerFix, worsePhone, 1000))
    }

    @Test fun phoneFixPreferredWhenMoreAccurateAndFresh() {
        assertEquals(phoneFix, FixResolver.resolve(scannerFix, TimedFix(phoneFix, 1000), 5000))
        // Stale phone fix is not preferred.
        assertEquals(scannerFix, FixResolver.resolve(scannerFix, TimedFix(phoneFix, 0), 60_000))
    }

    @Test fun preferPhoneUsesFreshPhoneFixEvenWhenLessAccurate() {
        val worsePhone = TimedFix(phoneFix.copy(acc = 20.0), 1000)
        assertEquals(worsePhone.fix, FixResolver.resolve(scannerFix, worsePhone, 1000, preferPhone = true))
        // Stale phone fix still falls back to the scanner.
        assertEquals(scannerFix, FixResolver.resolve(scannerFix, TimedFix(phoneFix, 0), 60_000, preferPhone = true))
    }

    @Test fun missingScannerFixFilledFromPhone() {
        assertEquals(phoneFix, FixResolver.resolve(null, TimedFix(phoneFix, 1000), 10_000))
    }

    @Test fun unlocatedRowsDropped() {
        assertNull(FixResolver.resolve(null, null, 1000))
        assertNull(FixResolver.resolve(null, TimedFix(phoneFix, 0), 120_000))
    }

    @Test fun deduperWifiWindowAndBleOncePerWalk() {
        val d = RowDeduper(wifiWindowMs = 5_000)
        assertTrue(d.shouldLog("AA:BB:CC:DD:EE:FF", false, 0))
        assertFalse(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 4_000)) // phone + scanner, same AP
        assertTrue(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 5_000))
        assertTrue(d.shouldLog("11:22:33:44:55:66", true, 0))
        assertFalse(d.shouldLog("11:22:33:44:55:66", true, 3_600_000))
        // Same MAC as Wi-Fi and BLE are separate transmitters.
        assertTrue(d.shouldLog("aa:bb:cc:dd:ee:ff", true, 6_000))
    }

    @Test fun deduperComparesReplayedOlderRowsByDistanceInTime() {
        val d = RowDeduper()
        assertTrue(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 100_000))
        // A replayed scanner row from 60 s earlier is a separate sighting: kept.
        assertTrue(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 40_000))
        // One 2 s older than the newest is a duplicate.
        assertFalse(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 98_000))
        // The old row didn't reopen the window for live rows.
        assertFalse(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 103_000))
        assertTrue(d.shouldLog("aa:bb:cc:dd:ee:ff", false, 105_000))
    }

    @Test fun channelsFollowWiglesRule() {
        assertEquals(0, channelForFrequency(0))
        assertEquals(2, channelForFrequency(5935))
        assertEquals(184, channelForFrequency(4920))
    }

    @Test fun bandCounterUniquePerBand() {
        val c = BandCounter()
        assertTrue(c.add("aa:aa:aa:aa:aa:01", RadioBand.GHZ_24))
        assertFalse(c.add("AA:AA:AA:AA:AA:01", RadioBand.GHZ_24))
        c.add("aa:aa:aa:aa:aa:02", RadioBand.GHZ_5)
        c.add("aa:aa:aa:aa:aa:03", RadioBand.GHZ_6)
        c.add("aa:aa:aa:aa:aa:04", RadioBand.BLE)
        assertEquals(4, c.total)
        assertEquals(mapOf(RadioBand.GHZ_24 to 1, RadioBand.GHZ_5 to 1, RadioBand.GHZ_6 to 1, RadioBand.BLE to 1), c.counts())
    }
}
