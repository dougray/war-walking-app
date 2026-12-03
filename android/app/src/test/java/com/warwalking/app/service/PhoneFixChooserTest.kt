package com.warwalking.app.service

import com.warwalking.app.service.PhoneFixChooser.Candidate
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneFixChooserTest {
    private fun gps(t: Long, acc: Float = 5f) = Candidate(t, acc, isGps = true)
    private fun net(t: Long, acc: Float = 30f) = Candidate(t, acc, isGps = false)

    @Test fun firstFixAlwaysWins() = assertTrue(PhoneFixChooser.replaces(null, net(0)))

    @Test fun coarseNetworkFixNeverOverwritesFreshGps() {
        assertFalse(PhoneFixChooser.replaces(gps(10_000), net(12_000)))
        // Newer by > 10 s but less accurate: GPS stays.
        assertFalse(PhoneFixChooser.replaces(gps(10_000, 5f), net(25_000, 30f)))
    }

    @Test fun networkWinsWhenMuchNewerAndMoreAccurate() =
        assertTrue(PhoneFixChooser.replaces(gps(10_000, 50f), net(25_000, 20f)))

    @Test fun gpsHeldUpToSixtySecondsThenNetworkTakesOver() {
        assertFalse(PhoneFixChooser.replaces(gps(0), net(59_000)))
        assertTrue(PhoneFixChooser.replaces(gps(0), net(61_000)))
    }

    @Test fun gpsAlwaysReplacesNetworkAndOlderGps() {
        assertTrue(PhoneFixChooser.replaces(net(10_000), gps(9_000)))
        assertTrue(PhoneFixChooser.replaces(gps(1_000), gps(2_000)))
        assertFalse(PhoneFixChooser.replaces(gps(2_000), gps(1_000)))
        assertTrue(PhoneFixChooser.replaces(net(1_000), net(2_000)))
    }
}
