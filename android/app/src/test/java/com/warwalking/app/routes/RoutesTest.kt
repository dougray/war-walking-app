package com.warwalking.app.routes

import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

class RoutesTest {
    private val lat0 = 30.27
    private val lon0 = -97.74
    private val step = 0.001 // ~111 m north-south, ~96 m east-west here

    /** n x n street grid: "Row r" ways run east-west, "Col c" ways run north-south. */
    private fun grid(n: Int): List<OsmWay> {
        fun nodeId(r: Int, c: Int) = (r * 100 + c).toLong()
        fun pos(r: Int, c: Int) = LatLon(lat0 + r * step, lon0 + c * step)
        val rows = (0 until n).map { r ->
            OsmWay(1000L + r, (0 until n).map { nodeId(r, it) }, (0 until n).map { pos(r, it) }, mapOf("highway" to "residential", "name" to "Row $r"))
        }
        val cols = (0 until n).map { c ->
            OsmWay(2000L + c, (0 until n).map { nodeId(it, c) }, (0 until n).map { pos(it, c) }, mapOf("highway" to "residential", "name" to "Col $c"))
        }
        return rows + cols
    }

    private fun walk(vararg pts: LatLon, startMs: Long = 0): List<TrackSample> {
        // Densify to a point every ~5 m, 1 s apart.
        val out = ArrayList<TrackSample>()
        var t = startMs
        for (i in 1 until pts.size) {
            val d = Geo.distance(pts[i - 1], pts[i])
            val n = maxOf(1, (d / 5).toInt())
            for (k in 0 until n) {
                val f = k.toDouble() / n
                out += TrackSample(pts[i - 1].lat + (pts[i].lat - pts[i - 1].lat) * f, pts[i - 1].lon + (pts[i].lon - pts[i - 1].lon) * f, t)
                t += 1000
            }
        }
        out += TrackSample(pts.last().lat, pts.last().lon, t)
        return out
    }

    @Test fun parsesOverpassWaysAndAreas() {
        val json = """{"version":0.6,"elements":[
            {"type":"way","id":42,"bounds":{},"nodes":[1,2,3],"geometry":[{"lat":30.0,"lon":-97.0},{"lat":30.001,"lon":-97.0},{"lat":30.002,"lon":-97.0}],"tags":{"highway":"residential","name":"Elm St"}},
            {"type":"way","id":43,"nodes":[3,4],"geometry":[{"lat":30.002,"lon":-97.0},null]},
            {"type":"node","id":9,"lat":1.0,"lon":2.0}
        ]}"""
        val ways = OverpassParser.parseWays(json)
        assertEquals(1, ways.size)
        assertEquals("Elm St", ways[0].displayName)
        assertEquals(listOf(1L, 2L, 3L), ways[0].nodeIds)

        val areas = OverpassParser.parseAreas("""{"elements":[
            {"type":"area","id":3600113314,"tags":{"name":"Austin","admin_level":"8","boundary":"administrative"}},
            {"type":"area","id":3600001111,"tags":{"name":"Travis County","admin_level":"6"}}]}""")
        assertEquals(listOf("Austin", "Travis County"), areas.map { it.name })
        assertEquals(3600113314L, areas[0].areaId)
    }

    @Test fun queriesAreWellFormed() {
        val q = OverpassQueries.walkableWays(BBox(30.0, -97.8, 30.1, -97.7))
        assertTrue(q.startsWith("[out:json]"))
        assertTrue(q.contains("(30.000000,-97.800000,30.100000,-97.700000)"))
        assertTrue(q.endsWith("out geom;"))
        assertTrue(OverpassQueries.walkableWaysInArea(3600113314).contains("area(id:3600113314)"))
        assertTrue(OverpassQueries.areasAt(LatLon(30.27, -97.74)).contains("is_in(30.270000,-97.740000)"))
        assertFalse(OverpassQueries.areasNamed("Aus\"tin);").contains("\";"))
    }

    @Test fun networkSplitsWaysAtJunctions() {
        val net = StreetNetwork.build(grid(3))
        // 3 rows + 3 cols, each split into 2 blocks.
        assertEquals(12, net.segments.size)
        assertEquals(9, net.nodes.size)
        assertEquals(4, net.edgesFrom(101L).size) // centre node
        assertEquals(2, net.edgesFrom(0L).size)   // corner
    }

    @Test fun coverageNeedsMostOfTheSegmentWithin25m() {
        val net = StreetNetwork.build(grid(3))
        // Walk the whole of Row 0 (two blocks), 10 m off the centreline.
        val off = 10.0 / Geo.METERS_PER_DEG_LAT
        val track = walk(LatLon(lat0 + off, lon0), LatLon(lat0 + off, lon0 + 2 * step))
        val cov = Coverage.compute(net, listOf(track))
        val coveredNames = net.segments.filterIndexed { i, _ -> cov[i].covered }.map { it.name }.toSet()
        assertEquals(setOf("Row 0"), coveredNames)

        // 40 m off the street: not covered.
        val far = 40.0 / Geo.METERS_PER_DEG_LAT
        val cov2 = Coverage.compute(net, listOf(walk(LatLon(lat0 - far, lon0), LatLon(lat0 - far, lon0 + 2 * step))))
        assertTrue(cov2.none { it.covered })

        // Only ~10% of one block (+25 m radius ~ 36%): not covered (needs more than half).
        val cov3 = Coverage.compute(net, listOf(walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + step * 0.1))))
        assertTrue(cov3.none { it.covered })
        assertTrue(cov3.any { it.fraction > 0.2 })
    }

    @Test fun cityCompletionIsLengthWeighted() {
        val net = StreetNetwork.build(grid(3))
        val track = walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))
        val c = Coverage.completion(net, Coverage.compute(net, listOf(track)))
        assertEquals(2, c.coveredSegments)
        assertEquals(12, c.totalSegments)
        // Rows are ~96 m blocks, cols ~111 m: two row blocks of the total.
        val rowBlock = Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
        assertEquals(2 * rowBlock / net.totalLengthM, c.fraction, 0.01)
    }

    @Test fun freshnessModes() {
        val net = StreetNetwork.build(grid(3))
        val cov = Coverage.compute(net, listOf(walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))))
        val mine = Freshness.scores(net, cov, RouteMode.FRESH_FOR_ME)
        net.segments.forEachIndexed { i, s -> assertEquals(if (s.name == "Row 0") 0.0 else 1.0, mine[i], 0.0) }

        val dense = WigleCell(WigleGrid.key(LatLon(lat0 + 0.0005, lon0 + 0.0005)), 500, 20_000)
        val everyone = Freshness.scores(net, cov, RouteMode.FRESH_FOR_EVERYONE, mapOf(dense.key to dense))
        assertTrue(everyone.all { it in 0.0..1.0 })
        assertTrue(everyone.any { it == 0.0 }) // in the densest cell
        val stale = Freshness.scores(net, cov, RouteMode.STALE, mapOf(dense.key to dense), todayEpochDay = 20_000 + 730)
        assertTrue(stale.any { it == 1.0 })
    }

    @Test fun routeFinderBuildsALoopNearTheTarget() {
        val net = StreetNetwork.build(grid(8))
        val fresh = DoubleArray(net.segments.size) { 1.0 }
        val start = LatLon(lat0 + 3 * step, lon0 + 3 * step)
        val route = RouteFinder(net, fresh).find(start, 2_000.0, random = Random(1))
        assertNotNull(route)
        route!!
        assertTrue("length ${route.lengthM}", route.lengthM in 1_500.0..2_500.0)
        assertTrue(Geo.distance(route.points.first(), route.points.last()) < 1.0)
        assertEquals("arrive", route.turns.last().dir)
        // Consecutive edges connect.
        for (i in 1 until route.edges.size) assertEquals(route.edges[i - 1].to, net.fromNodeOf(route.edges[i]))
        assertTrue(route.freshFraction > 0.6)
    }

    @Test fun routeFinderPrefersFreshStreets() {
        val net = StreetNetwork.build(grid(8))
        // Everything west of column 4 already scanned.
        val fresh = DoubleArray(net.segments.size) { i ->
            val mid = Geo.pointAlong(net.segments[i].points, net.segments[i].lengthM / 2)
            if (mid.lon < lon0 + 3.5 * step) 0.0 else 1.0
        }
        val start = LatLon(lat0 + 3 * step, lon0 + 3.5 * step)
        val route = RouteFinder(net, fresh).find(start, 2_000.0, random = Random(7))!!
        val allFresh = RouteFinder(net, DoubleArray(net.segments.size) { 1.0 }).find(start, 2_000.0, random = Random(7))!!
        // Most of the chosen loop is on fresh streets.
        assertTrue("fresh ${route.freshFraction}", route.freshFraction > 0.6)
        assertTrue(allFresh.lengthM > 0)
    }

    @Test fun turnDirections() {
        assertEquals("straight", TurnList.direction(5.0))
        assertEquals("slight-right", TurnList.direction(30.0))
        assertEquals("right", TurnList.direction(90.0))
        assertEquals("left", TurnList.direction(-90.0))
        assertEquals("sharp-left", TurnList.direction(-150.0))
        assertEquals("u-turn", TurnList.direction(178.0))
    }

    @Test fun turnListForAnLShapedRoute() {
        val net = StreetNetwork.build(grid(3))
        // Go east along Row 0 then north up Col 2: a left turn onto Col 2.
        val east1 = net.edgesFrom(0L).first { it.to == 1L }
        val east2 = net.edgesFrom(1L).first { it.to == 2L }
        val north = net.edgesFrom(2L).first { it.to == 102L }
        val turns = TurnList.build(net, listOf(east1, east2, north))
        assertEquals(listOf("left", "arrive"), turns.map { it.dir })
        assertEquals("Col 2", turns.first().street)
        assertEquals("Turn left onto Col 2", TurnList.describe(turns.first()))
    }
}
