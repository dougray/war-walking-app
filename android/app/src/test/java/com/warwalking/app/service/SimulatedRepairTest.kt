package com.warwalking.app.service

import com.warwalking.app.storage.WigleCsv
import com.warwalking.app.storage.WigleCsv.ParsedRow
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SimulatedRepairTest {
    private val standin = "WigleWifi-1.6,appRelease=WarWalker-Android-0.5,model=Pixel,release=15,device=Mac,display=Android 15,board=mac-standin,brand=google,star=Sol,body=3,subBody=0"
    private val pi = standin.replace("board=mac-standin", "board=Pi Zero 2 W")

    private fun wifi(mac: String) = ParsedRow(mac, "WIFI", 2437, 6, null)
    private fun ble(mac: String) = ParsedRow(mac, "BLE", null, null, null)
    private val invented = "02:11:22:33:44:55" // locally administered
    private val vendor = "a4:2b:b0:11:22:33"   // real OUI

    @Test fun standinWithMostlyInventedWifiIsSimulated() {
        assertTrue(SimulatedWalk.looksSimulated(standin, listOf(wifi(invented), wifi(invented), wifi(vendor))))
    }

    @Test fun exactlyHalfIsNotSimulated() {
        assertFalse(SimulatedWalk.looksSimulated(standin, listOf(wifi(invented), wifi(vendor))))
    }

    @Test fun otherBoardIsNeverSimulated() {
        assertFalse(SimulatedWalk.looksSimulated(pi, listOf(wifi(invented), wifi(invented))))
        assertFalse(SimulatedWalk.looksSimulated(standin.replace("board=mac-standin", "board=none"), listOf(wifi(invented))))
        // A value that only contains the name doesn't count.
        assertFalse(SimulatedWalk.looksSimulated(standin.replace("board=mac-standin", "board=mac-standin-x"), listOf(wifi(invented))))
    }

    @Test fun bleRowsIgnoredWhenThereIsWifi() {
        // Phones randomize BLE addresses: many locally administered BLE rows don't tip a real Wi-Fi majority.
        val rows = listOf(wifi(vendor), wifi(vendor), ble(invented), ble(invented), ble(invented), ble(invented))
        assertFalse(SimulatedWalk.looksSimulated(standin, rows))
        val sim = listOf(wifi(invented), wifi(invented), wifi(vendor), ble(vendor), ble(vendor), ble(vendor))
        assertTrue(SimulatedWalk.looksSimulated(standin, sim))
    }

    @Test fun allRowsCountedWhenNoWifi() {
        assertTrue(SimulatedWalk.looksSimulated(standin, listOf(ble(invented), ble(invented), ble(vendor))))
        assertFalse(SimulatedWalk.looksSimulated(standin, listOf(ble(invented), ble(vendor), ble(vendor))))
    }

    @Test fun noRowsIsNotSimulated() {
        assertFalse(SimulatedWalk.looksSimulated(standin, emptyList()))
    }

    @Test fun wholeCsv() {
        fun csv(board: String, vararg macs: String) =
            WigleCsv.header("WarWalker-Android-0.5", "Pixel", "15", "Mac", "Android 15", board, "google") +
                macs.joinToString("") { WigleCsv.row(it, "net", "[WPA2]", 0L, 6, 2437, -60, 30.0, -97.0, 0.0, 5.0, false) }
        assertTrue(SimulatedWalk.csvLooksSimulated(csv("mac-standin", invented, "06:00:00:00:00:01", vendor)))
        assertFalse(SimulatedWalk.csvLooksSimulated(csv("mac-standin", vendor, vendor, invented)))
        assertFalse(SimulatedWalk.csvLooksSimulated(csv("Pi", invented, invented)))
        assertFalse(SimulatedWalk.csvLooksSimulated(csv("mac-standin")))
        assertFalse(SimulatedWalk.csvLooksSimulated(""))
    }
}
