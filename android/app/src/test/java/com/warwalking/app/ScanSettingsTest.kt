package com.warwalking.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScanSettingsTest {
    @Test
    fun `all bands on accepts every frequency`() {
        val s = ScanSettings()
        assertTrue(s.includesWifiFrequency(2437))
        assertTrue(s.includesWifiFrequency(5180))
        assertTrue(s.includesWifiFrequency(5955)) // 6 GHz
    }

    @Test
    fun `2_4 GHz off drops only 2_4 GHz rows`() {
        val s = ScanSettings(scan24GHz = false)
        assertFalse(s.includesWifiFrequency(2412))
        assertFalse(s.includesWifiFrequency(2484))
        assertTrue(s.includesWifiFrequency(5745))
    }

    @Test
    fun `5 GHz off drops 5 and 6 GHz rows`() {
        val s = ScanSettings(scan5GHz = false)
        assertTrue(s.includesWifiFrequency(2462))
        assertFalse(s.includesWifiFrequency(5180))
        assertFalse(s.includesWifiFrequency(6115))
    }

    @Test
    fun `scansWifi is false only when both bands are off`() {
        assertTrue(ScanSettings(scan24GHz = false).scansWifi)
        assertTrue(ScanSettings(scan5GHz = false).scansWifi)
        assertFalse(ScanSettings(scan24GHz = false, scan5GHz = false).scansWifi)
    }
}
