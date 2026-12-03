package com.warwalking.app.data

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test
import java.util.Locale

class SessionSummaryTest {
    private lateinit var saved: Locale

    @Before fun setUp() { saved = Locale.getDefault(); Locale.setDefault(Locale.US) }
    @After fun tearDown() { Locale.setDefault(saved) }

    private fun session(steps: Int, aps: Int, source: String?, sensor: Int? = null) = WalkSessionEntity(
        startTime = 0, endTime = 0, stepsCounted = steps, apDiscovered = aps,
        stepSource = source, sensorSteps = sensor,
    )

    @Test
    fun `verified steps show points with grouping`() {
        val s = session(1234, 42, STEP_SOURCE_HEALTH_CONNECT).summary()
        assertEquals("1,234 steps · 42 APs · 51,828 pts", s.line)
        assertNull(s.note)
    }

    @Test
    fun `unverified sensor steps are labelled and score nothing`() {
        val s = session(0, 3, STEP_SOURCE_NONE, sensor = 980).summary()
        assertEquals("~980 steps (unverified) · 3 APs", s.line)
        assertEquals("No points: steps weren't verified by Health Connect.", s.note)
    }

    @Test
    fun `no step data says so instead of 0 pts`() {
        assertEquals("Steps not counted · 1 AP", session(0, 1, STEP_SOURCE_NONE).summary().line)
    }

    @Test
    fun `legacy rows with steps count as verified`() {
        assertEquals("10 steps · 2 APs · 20 pts", session(10, 2, null).summary().line)
        assertEquals("Steps not counted · 2 APs", session(0, 2, null).summary().line)
    }

    @Test
    fun `pluralize handles one`() {
        assertEquals("1 Day", pluralize(1, "Day"))
        assertEquals("0 Days", pluralize(0, "Day"))
        assertEquals("12,000 networks", pluralize(12000, "network"))
    }
}
