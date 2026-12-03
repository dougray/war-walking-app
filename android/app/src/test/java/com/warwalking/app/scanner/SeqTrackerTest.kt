package com.warwalking.app.scanner

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SeqTrackerTest {

    private val walk = "2026-11-10T09-00-00"
    private val boot = "boot-2026-11-10T08-00-00"

    private fun status(seq: Int, session: String?) = ScannerEvent.Status(
        seq, 0L, null, false, null, null, emptyMap(), false, 0, session, null,
    )
    private fun wifi(seq: Int) = ScannerEvent.Wifi(seq, 0L, "aa:bb:cc:dd:ee:%02x".format(seq % 256), "n$seq", "[ESS]", 2412, 1, -60, null)

    @Test fun floorFollowsContiguousSeqs() {
        val t = SeqTracker()
        assertTrue(t.insert(1)); assertTrue(t.insert(2)); assertTrue(t.insert(4))
        assertFalse(t.insert(2))
        assertEquals(2, t.floor)
        assertEquals(2, t.replayFrom)
        assertTrue(t.hasGaps)
        t.insert(3)
        assertEquals(4, t.floor)
        assertTrue(t.insert(0)) // hello is never tracked
        assertEquals(4, t.floor)
    }

    @Test fun bootSessionEndedNeverPoisonsTheNewSession() {
        // The finding: the boot session's `ended` (old numbering, e.g. seq 1000)
        // arrived after our `start` and set lastSeq = 1000, so seq 1..N of the
        // new session were dropped and never replayed.
        val s = ScannerSession(now = { 0L })
        assertEquals(listOf(ScannerCommand.Start(walk)), s.beginWalk(walk, linked = true))
        assertNull(s.onEvent(ScannerEvent.Ended(1000, boot, 900, "x.csv")).deliver)
        assertNull("old rows before confirmation are ignored", s.onEvent(wifi(999)).deliver)
        s.onEvent(status(1, walk))
        assertNotNull(s.onEvent(wifi(2)).deliver)
        assertNotNull(s.onEvent(wifi(3)).deliver)
        // A late `ended` of the boot session after confirmation is ignored too.
        s.onEvent(ScannerEvent.Ended(1001, boot, 900, "x.csv"))
        assertNotNull(s.onEvent(wifi(4)).deliver)
        assertEquals(4, s.seqs.floor)
        assertEquals(4, s.seqs.maxSeen)
    }

    @Test fun ownSessionEndedCountsAsPresent() {
        val s = ScannerSession(now = { 0L })
        s.beginWalk(walk, linked = true)
        s.onEvent(status(1, walk))
        s.onEvent(wifi(2))
        assertNull(s.onEvent(ScannerEvent.Ended(3, walk, 1, null)).deliver)
        assertEquals(3, s.seqs.floor)
    }

    @Test fun statusFromAnotherSessionMidWalkRollsBack() {
        val s = ScannerSession(now = { 0L })
        s.beginWalk(walk, linked = true)
        s.onEvent(status(1, walk))
        // Scanner rebooted onto its boot session.
        assertEquals(listOf(ScannerCommand.Start(walk)), s.onEvent(status(1, boot)).send)
        assertTrue(s.awaiting)
    }

    @Test fun followsScannerSessionAfterTenSeconds() {
        var now = 0L
        val s = ScannerSession(now = { now })
        s.beginWalk(walk, linked = true)
        assertTrue(s.onEvent(status(5, boot)).send.isEmpty())
        now = 10_001L
        assertEquals(listOf(ScannerCommand.Replay(0)), s.onEvent(status(6, boot)).send)
        assertEquals(boot, s.scannerSession)
        assertFalse(s.awaiting)
    }

    @Test fun dropBeforeConfirmationResetsAndReplaysFromZero() {
        val s = ScannerSession(now = { 0L })
        s.beginWalk(walk, linked = true)
        // Link drops before any confirming status; reconnect shows our session.
        assertEquals(listOf(ScannerCommand.Replay(0)), s.onConnected(walk))
        assertFalse(s.awaiting)
    }

    @Test fun reconnectToOtherSessionSendsStart() {
        val s = ScannerSession(now = { 0L })
        s.beginWalk(walk, linked = false)
        assertEquals(listOf(ScannerCommand.Start(walk)), s.onConnected(boot))
        assertEquals(emptyList<ScannerCommand>(), ScannerSession().onConnected(walk)) // no walk, no handshake
    }

    @Test fun belowFirstReplayedRowIsAskedAgainThenGivenUpAfterFourRounds() {
        val t = SeqTracker()
        listOf(1, 2).forEach { t.insert(it) }
        t.insert(10)
        assertEquals(2, t.beginReplay())
        // The replay lost its start: only 8, 9 come back.
        listOf(8, 9).forEach { t.noteRow(it); t.insert(it) }
        t.insert(11); assertNull(t.noteStatus())
        t.insert(12); assertNull(t.noteStatus())
        t.insert(13)
        assertEquals("gap below the first replayed row: ask again", 2, t.noteStatus())
        // Three more rounds deliver nothing: then it stops asking.
        repeat(2) {
            repeat(2) { assertNull(t.noteStatus()) }
            assertEquals(2, t.noteStatus())
        }
        repeat(2) { assertNull(t.noteStatus()) }
        assertNull("gives up after 4 rounds", t.noteStatus())
        assertFalse(t.hasGaps)
        assertNull(t.replay)
    }

    @Test fun minuteCheckAsksForAnOldGap() {
        val s = ScannerSession(now = { 0L })
        s.beginWalk(walk, linked = true)
        s.onEvent(status(1, walk))
        s.onEvent(wifi(2))
        assertTrue(s.onMinute().isEmpty())
        (4..9).forEach { s.onEvent(wifi(it)) } // 3 dropped
        assertEquals(listOf(ScannerCommand.Replay(2)), s.onMinute())
    }

    @Test fun sidecarRoundTripAndResume() {
        val written = StringBuilder()
        val s = ScannerSession(now = { 0L })
        s.sidecar = object : SeqSidecar { override fun write(text: String) { written.append(text) } }
        s.beginWalk(walk, linked = true)
        s.onEvent(status(1, walk))
        s.onEvent(wifi(2))
        s.onEvent(wifi(4))
        val (tracker, session) = SeqTracker.load(written.toString())
        assertEquals(walk, session)
        assertEquals(2, tracker.floor)
        assertTrue(tracker.contains(4))

        // After a service restart: the resumed walk asks only from its first gap, never `start`.
        val r = ScannerSession(now = { 0L })
        assertEquals(listOf(ScannerCommand.Replay(2)), r.beginWalk(walk, tracker to session, linked = true))
        assertNull("already logged before the restart", r.onEvent(wifi(4)).deliver)
        assertNotNull(r.onEvent(wifi(3)).deliver)
    }

    @Test fun sidecarStartsOverAtEachSessionLine() {
        val (t, s) = SeqTracker.load("#a\n1\n2\n3\n#b\n1\n")
        assertEquals("b", s)
        assertEquals(1, t.floor)
    }
}
