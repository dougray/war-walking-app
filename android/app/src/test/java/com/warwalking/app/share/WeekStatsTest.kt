package com.warwalking.app.share

import com.warwalking.app.data.WalkSessionEntity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

class WeekStatsTest {
    private val zone = ZoneId.of("UTC")
    private val today = LocalDate.of(2026, 12, 6) // a Sunday
    private fun walk(d: LocalDate, nets: Int, simulated: Boolean = false) = WalkSessionEntity(
        startTime = d.atTime(11, 0).atZone(zone).toInstant().toEpochMilli(),
        endTime = d.atTime(12, 0).atZone(zone).toInstant().toEpochMilli(),
        stepsCounted = 1000, apDiscovered = nets, distanceM = 3000.0, movingSeconds = 1800.0, newToMe = nets / 4,
        simulated = simulated,
    )

    @Test fun mondayStartWeekCountsOnlyThisWeek() {
        val list = listOf(walk(today, 100), walk(LocalDate.of(2026, 11, 30), 50), walk(LocalDate.of(2026, 11, 29), 999))
        val w = WeekStats.compute(list, today, zone, Locale.UK) // UK: Monday first
        assertEquals(2, w.walks)
        assertEquals(150, w.networks)
        assertEquals(6000.0, w.distanceM, 0.0)
    }

    @Test fun simulatedWalksNeverCount() {
        assertEquals(0, WeekStats.compute(listOf(walk(today, 100, simulated = true)), today, zone, Locale.UK).walks)
    }

    @Test fun usSundayStart() {
        assertEquals(LocalDate.of(2026, 12, 6), WeekStats.weekStart(today, Locale.US))
        assertEquals(LocalDate.of(2026, 11, 30), WeekStats.weekStart(today, Locale.UK))
    }

    @Test fun progress() {
        assertNull(WeekStats(networks = 250).progress(0))
        assertEquals(0.5, WeekStats(networks = 250).progress(500)!!, 0.0)
        assertEquals(1.0, WeekStats(networks = 250).progress(100)!!, 0.0)
    }
}
