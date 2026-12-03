package com.warwalking.app.service

import com.warwalking.app.data.StreakCalculator
import com.warwalking.app.data.WalkSessionEntity
import com.warwalking.app.data.pointsEarned
import com.warwalking.app.data.realWalks
import com.warwalking.app.data.summary
import com.warwalking.app.network.UploadQueue
import com.warwalking.app.network.UploadState
import com.warwalking.app.scanner.GeoFix
import com.warwalking.app.scanner.ScannerEvent
import com.warwalking.app.scanner.ScannerEventDecoder
import com.warwalking.app.scanner.ScannerGps
import com.warwalking.app.scanner.ScannerLinkState
import com.warwalking.app.scanner.ScannerUiState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SimulatedWalkTest {
    private fun hello(json: String) = ScannerEventDecoder.decode(json) as ScannerEvent.Hello

    @Test fun helloSimFlagParsing() {
        assertTrue(hello("""{"t":"hello","seq":0,"proto":1,"fw":"mac-standin","model":"Mac","bands":["2.4"],"gps":true,"compass":false,"sim":true}""").sim)
        assertFalse(hello("""{"t":"hello","seq":0,"proto":1,"fw":"1.0","model":"Pi","bands":[],"gps":true,"compass":true}""").sim)
        assertFalse(hello("""{"t":"hello","seq":0,"sim":false}""").sim)
        // Not a boolean: not simulated (strict, like the spec's optional bool).
        assertFalse(hello("""{"t":"hello","seq":0,"sim":"yes"}""").sim)
    }

    @Test fun simOnlyCountsForTheConnectedScanner() {
        val h = hello("""{"t":"hello","seq":0,"sim":true}""")
        assertTrue(SimulatedWalk.isSim(h))
        assertTrue(SimulatedWalk.isSim(ScannerUiState(link = ScannerLinkState.CONNECTED, hello = h)))
        assertFalse(SimulatedWalk.isSim(ScannerUiState(link = ScannerLinkState.DISCONNECTED, hello = h)))
        assertFalse(SimulatedWalk.isSim(ScannerUiState(link = ScannerLinkState.CONNECTED, hello = h.copy(sim = false))))
        assertFalse(SimulatedWalk.isSim(null as ScannerEvent.Hello?))
    }

    @Test fun locallyAdministeredMacs() {
        assertTrue(SimulatedWalk.isLocallyAdministered("02:11:22:33:44:55"))
        assertTrue(SimulatedWalk.isLocallyAdministered("DA:A1:19:00:00:01"))
        assertTrue(SimulatedWalk.isLocallyAdministered("06-00-00-00-00-00"))
        assertFalse(SimulatedWalk.isLocallyAdministered("a0:b1:c2:d3:e4:f5"))
        assertFalse(SimulatedWalk.isLocallyAdministered("00:1A:2B:3C:4D:5E"))
        assertFalse(SimulatedWalk.isLocallyAdministered("garbage"))
    }

    @Test fun inventedScannerRowsNeverEnterTheUploadFile() {
        // Simulated scanner + locally administered MAC: dropped from the file.
        assertFalse(SimulatedWalk.keepInUploadFile(fromScanner = true, scannerSim = true, mac = "02:00:00:00:00:01"))
        // Anything else is kept.
        assertTrue(SimulatedWalk.keepInUploadFile(fromScanner = true, scannerSim = true, mac = "a0:b1:c2:d3:e4:f5"))
        assertTrue(SimulatedWalk.keepInUploadFile(fromScanner = true, scannerSim = false, mac = "02:00:00:00:00:01"))
        assertTrue(SimulatedWalk.keepInUploadFile(fromScanner = false, scannerSim = true, mac = "02:00:00:00:00:01"))
    }

    private fun walk(id: Long, sim: Boolean?, csv: String? = "f", end: Long = System.currentTimeMillis()) =
        WalkSessionEntity(id = id, startTime = end - 1000, endTime = end, stepsCounted = 1000, apDiscovered = 240,
            csvPath = csv, stepSource = "HEALTH_CONNECT", simulated = sim)

    @Test fun simulatedWalkIsNeverUploaded() {
        val sim = walk(1, true)
        val real = walk(2, null)
        assertEquals(UploadState.SIMULATED, UploadQueue.state(sim, uploading = false, hasKey = true))
        assertEquals(UploadState.SIMULATED, UploadQueue.state(sim, uploading = false, hasKey = false))
        assertEquals(UploadState.WAITING, UploadQueue.state(real, uploading = false, hasKey = true))
        // "Upload all now" and the app-start auto upload both skip it.
        assertEquals(listOf(2L), UploadQueue.uploadable(listOf(sim, real), emptySet()).map { it.id })
        assertEquals(listOf(2L), UploadQueue.autoUploadable(listOf(sim, real)).map { it.id })
        val summary = UploadQueue.summary(listOf(sim, real), emptySet(), hasKey = true)
        assertEquals(1, summary.waiting)
        assertEquals(1, summary.simulated)
        assertEquals(1, summary.pending) // simulated isn't pending
        assertTrue(UploadQueue.summary(listOf(sim), emptySet(), true).isEmpty)
    }

    @Test fun simulatedWalkIsLeftOutOfStats() {
        val sim = walk(1, true)
        val real = walk(2, false)
        assertEquals(0L, sim.pointsEarned)
        assertEquals(240_000L, real.pointsEarned)
        assertEquals(listOf(2L), listOf(sim, real).realWalks().map { it.id })
        assertEquals(0, StreakCalculator.currentStreak(listOf(sim)))
        assertEquals(1, StreakCalculator.currentStreak(listOf(real)))
        assertTrue(sim.summary().line.startsWith("Simulated"))
    }

    // --- Track choice (iOS RunEngine.chooseTrack) ---------------------------------

    @Test fun trackChoice() {
        val phone = listOf("p1", "p2", "p3")
        val scanner = listOf("s1", "s2")
        // Real walk, both tracks: the phone's.
        assertEquals(phone, TrackChooser.choose(phone, scanner, simulated = false))
        // Simulated: the scanner's (the phone isn't on the simulated walk).
        assertEquals(scanner, TrackChooser.choose(phone, scanner, simulated = true))
        // Phone has no usable track (indoors): the scanner's.
        assertEquals(scanner, TrackChooser.choose(listOf("p1"), scanner, simulated = false))
        assertEquals(scanner, TrackChooser.choose(emptyList(), scanner, simulated = false))
        // Scanner has no usable track: always the phone's.
        assertEquals(phone, TrackChooser.choose(phone, listOf("s1"), simulated = true))
        assertEquals(emptyList<String>(), TrackChooser.choose(emptyList(), emptyList<String>(), simulated = true))
        assertFalse(TrackChooser.usesScanner(phoneSize = 50, scannerSize = 50, simulated = false))
        assertTrue(TrackChooser.usesScanner(phoneSize = 50, scannerSize = 50, simulated = true))
    }

    // --- Live map fix source ---------------------------------------------------------

    private val now = 1_000_000_000L
    private fun fix(lat: Double, ageMs: Long) = PhoneFix(lat, -97.7, 5.0, null, null, now - ageMs)

    @Test fun mapFollowsTheGeotaggingFix() {
        val phone = fix(1.0, 1_000)
        val pi = fix(2.0, 1_000)
        fun choose(p: PhoneFix?, s: PhoneFix?, geotag: GeotagSource? = null, preferPhone: Boolean = false, sim: Boolean = false) =
            LiveFixChooser.choose(p, s, geotag, preferPhone, sim, now)

        // Phone indoors with no fix, Pi has one: follow the Pi (the bug).
        assertEquals(LiveFix(pi, GeotagSource.SCANNER), choose(null, pi))
        // Phone fix gone stale: the Pi.
        assertEquals(GeotagSource.SCANNER, choose(fix(1.0, 120_000), pi)!!.source)
        // No scanner (or its fix is stale): the phone.
        assertEquals(LiveFix(phone, GeotagSource.PHONE), choose(phone, null))
        assertEquals(GeotagSource.PHONE, choose(phone, fix(2.0, 60_000))!!.source)
        assertNull(choose(null, null))
        assertNull(choose(null, fix(2.0, 60_000)))
        // During a walk the latest row's geotag decides.
        assertEquals(GeotagSource.PHONE, choose(phone, pi, geotag = GeotagSource.PHONE)!!.source)
        assertEquals(GeotagSource.SCANNER, choose(phone, pi, geotag = GeotagSource.SCANNER, preferPhone = true)!!.source)
        // Between walks: the preference (default scanner).
        assertEquals(GeotagSource.SCANNER, choose(phone, pi)!!.source)
        assertEquals(GeotagSource.PHONE, choose(phone, pi, preferPhone = true)!!.source)
        // Simulated: the scanner, whatever the phone has.
        assertEquals(GeotagSource.SCANNER, choose(phone, pi, geotag = GeotagSource.PHONE, preferPhone = true, sim = true)!!.source)
    }

    @Test fun scannerFixFromStatus() {
        fun state(fixType: Int, link: ScannerLinkState = ScannerLinkState.CONNECTED, pos: GeoFix? = GeoFix(30.27, -97.74, 160.0, 4.0)) = ScannerUiState(
            link = link,
            status = ScannerEvent.Status(1, 0, null, false, ScannerGps(fixType, 9, pos, 0.9, 1.2, 312.0), null, emptyMap(), true, 0, null, null),
            statusAtMillis = now,
        )
        val f = LiveFixChooser.scannerFix(state(3))!!
        assertEquals(30.27, f.lat, 0.0)
        assertEquals(4.0, f.accuracyM!!, 0.0)
        assertEquals(312.0, f.bearing!!, 0.0)
        assertEquals(now, f.timeMs)
        assertNull(LiveFixChooser.scannerFix(state(1)))
        assertNull(LiveFixChooser.scannerFix(state(3, link = ScannerLinkState.DISCONNECTED)))
        assertNull(LiveFixChooser.scannerFix(state(3, pos = null)))
    }
}
