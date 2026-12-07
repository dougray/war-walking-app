package com.warwalking.app.share

import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareCardTest {
    /** A straight line heading north, one point every ~11 m (0.0001 deg of latitude). */
    private fun line(n: Int) = (0 until n).map { LatLon(30.0 + it * 0.0001, -97.0) }

    @Test fun trimCutsBothEnds() {
        val route = line(200)
        val out = RouteTrim.trim(route, 150.0)
        assertTrue(out.isNotEmpty())
        assertTrue(Geo.distance(route.first(), out.first()) >= 150.0)
        assertTrue(Geo.distance(out.last(), route.last()) >= 150.0)
        assertTrue(out.size < route.size)
    }

    @Test fun shortRouteIsHiddenNotSliced() {
        assertTrue(RouteTrim.trim(line(20), 150.0).isEmpty())
    }

    @Test fun zeroTrimKeepsEverything() {
        assertEquals(20, RouteTrim.trim(line(20), 0.0).size)
    }

    @Test fun emptyAndSinglePoint() {
        assertTrue(RouteTrim.trim(emptyList(), 150.0).isEmpty())
        assertTrue(RouteTrim.trim(line(1), 150.0).isEmpty())
    }

    @Test fun projectorStaysInsideWithPadding() {
        val route = line(50) + line(50).map { LatLon(it.lat, it.lon + 0.002) }
        val pts = RouteProjector.project(route, 800f, 400f, 40f)
        assertEquals(100, pts.size)
        for ((x, y) in pts) {
            assertTrue(x in 39.9f..760.1f)
            assertTrue(y in 39.9f..360.1f)
        }
    }

    @Test fun northIsUp() {
        val pts = RouteProjector.project(line(10), 400f, 400f, 20f)
        assertTrue(pts.last().second < pts.first().second)
    }

    @Test fun paceText() {
        assertEquals("--:--", paceText(null, 100.0, false))
        assertEquals("--:--", paceText(30.0, 100.0, false))
        assertEquals("5:00", paceText(1000.0, 300.0, false))
        assertEquals("8:03", paceText(1609.344, 483.0, true))
    }
}
