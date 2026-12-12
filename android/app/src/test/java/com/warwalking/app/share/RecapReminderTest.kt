package com.warwalking.app.share

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.Locale

class RecapReminderTest {
    private val zone = ZoneId.of("UTC")
    private fun at(day: Int, hour: Int) = LocalDateTime.of(2026, 12, day, hour, 0).atZone(zone).toInstant() // Dec 6 2026 = Sunday
    private fun plan(week: WeekStats, goal: Int = 0, day: Int = 2, hour: Int = 12, locale: Locale = Locale.UK) =
        RecapReminder.plan(week, goal, at(day, hour), zone, locale)

    @Test fun firesAtSixOnTheLastDayOfTheWeek() {
        val week = WeekStats(walks = 2, networks = 320, newToYou = 54)
        assertEquals(at(6, 18), plan(week)!!.at) // Monday first: Sunday
        assertEquals(at(5, 18), plan(week, locale = Locale.US)!!.at) // Sunday first: Saturday
    }

    @Test fun nothingWithoutWalksOrAfterTheTimeHasPassed() {
        assertNull(plan(WeekStats()))
        assertNull(plan(WeekStats(walks = 1, networks = 5), day = 6, hour = 18))
    }

    @Test fun textFollowsTheGoal() {
        val week = WeekStats(walks = 3, networks = 1234, newToYou = 54)
        assertEquals("1,234 networks from 3 walks (54 new to you).", plan(week)!!.text)
        assertEquals("Goal reached: 1,234 networks from 3 walks.", plan(week, goal = 1000)!!.text)
        assertEquals("1,234 of 2,500 networks from 3 walks.", plan(week, goal = 2500)!!.text)
    }

    @Test fun singulars() {
        assertEquals("1 network from 1 walk (1 new to you).", plan(WeekStats(walks = 1, networks = 1, newToYou = 1))!!.text)
    }
}
