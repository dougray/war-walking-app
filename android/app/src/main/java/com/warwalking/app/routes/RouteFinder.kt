package com.warwalking.app.routes

import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.scanner.RouteTurn
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.ln
import kotlin.random.Random

enum class RouteMode(val label: String) {
    FRESH_FOR_ME("Fresh for me"),
    FRESH_FOR_EVERYONE("Fresh for everyone"),
    STALE("Stale"),
}

/** WiGLE context for one grid cell (see [WigleGrid]). */
data class WigleCell(val key: String, val total: Int, val medianLastSeenEpochDay: Long?)

/** ~250 m grid used to cache WiGLE density lookups. */
object WigleGrid {
    const val CELL_DEG = 0.0025

    fun key(p: LatLon): String = "${floor(p.lat / CELL_DEG).toLong()}:${floor(p.lon / CELL_DEG).toLong()}"

    /** South-west corner and north-east corner of a cell key. */
    fun bounds(key: String): Pair<LatLon, LatLon> {
        val (a, b) = key.split(":").map { it.toLong() }
        return LatLon(a * CELL_DEG, b * CELL_DEG) to LatLon((a + 1) * CELL_DEG, (b + 1) * CELL_DEG)
    }
}

/**
 * How valuable walking each segment is (0..1) for a route mode.
 * - Fresh for me: 1 if you haven't scanned it, else 0.
 * - Fresh for everyone: low WiGLE density -> high value; scanned-by-you streets count less.
 * - Stale: the older WiGLE's last sighting in that area, the higher the value.
 * Cells with no WiGLE data yet count as 0.5 (the grid fills in gradually).
 */
object Freshness {
    fun scores(
        network: StreetNetwork,
        coverage: List<SegmentCoverage>,
        mode: RouteMode,
        wigle: Map<String, WigleCell> = emptyMap(),
        todayEpochDay: Long = 0,
    ): DoubleArray {
        val maxTotal = wigle.values.maxOfOrNull { it.total } ?: 0
        return DoubleArray(network.segments.size) { i ->
            val seg = network.segments[i]
            val mine = coverage.getOrNull(i)?.covered == true
            val cell = wigle[WigleGrid.key(Geo.pointAlong(seg.points, seg.lengthM / 2))]
            when (mode) {
                RouteMode.FRESH_FOR_ME -> if (mine) 0.0 else 1.0
                RouteMode.FRESH_FOR_EVERYONE -> {
                    val density = when {
                        cell == null -> 0.5
                        maxTotal <= 0 -> 0.0
                        else -> ln(1.0 + cell.total) / ln(1.0 + maxTotal)
                    }
                    (1.0 - density) * if (mine) 0.3 else 1.0
                }
                RouteMode.STALE -> {
                    val last = cell?.medianLastSeenEpochDay
                    when {
                        cell == null -> 0.5
                        cell.total == 0 || last == null -> 1.0
                        else -> ((todayEpochDay - last) / 730.0).coerceIn(0.0, 1.0)
                    }
                }
            }
        }
    }
}

data class PlannedRoute(
    val edges: List<Edge>,
    val points: List<LatLon>,
    val lengthM: Double,
    /** Length of distinct segments weighted by their freshness score. */
    val freshM: Double,
    val turns: List<RouteTurn>,
) {
    val freshFraction: Double get() = if (lengthM <= 0) 0.0 else (freshM / lengthM).coerceIn(0.0, 1.0)
}

/**
 * Builds a loop of roughly [targetM] from a start point that maximizes fresh
 * length. Randomized greedy search, many attempts, best score wins:
 * 1. Shortest-path tree from the start (so we always know the way home).
 * 2. Walk outward picking edges at random, weighted toward fresh, unused
 *    segments, never taking an edge that would make the loop too long to close.
 * 3. Close the loop along the shortest path home.
 * Score = fresh length of distinct segments - penalties for repeated
 * segments and for missing the target distance.
 */
class RouteFinder(private val network: StreetNetwork, private val freshness: DoubleArray) {

    fun find(start: LatLon, targetM: Double, attempts: Int = 250, random: Random = Random(42)): PlannedRoute? {
        val startNode = network.nearestNode(start) ?: return null
        val (dist, prev) = network.dijkstra(startNode)
        var best: PlannedRoute? = null
        var bestScore = -Double.MAX_VALUE
        repeat(attempts) {
            val edges = attempt(startNode, targetM, dist, prev, random) ?: return@repeat
            val route = assemble(edges)
            val score = score(route, targetM)
            if (score > bestScore) { bestScore = score; best = route }
        }
        return best
    }

    private fun attempt(start: Long, target: Double, dist: Map<Long, Double>, prev: Map<Long, Edge>, random: Random): List<Edge>? {
        val used = HashMap<Int, Int>()
        val path = ArrayList<Edge>()
        var cur = start
        var t = 0.0
        var last: Edge? = null
        for (step in 0 until 5_000) {
            val home = dist[cur] ?: return null
            if (t >= target * 0.5 && t + home >= target * 0.92) break
            val options = network.edgesFrom(cur).filter { e ->
                val len = network.segments[e.segment].lengthM
                val back = dist[e.to] ?: return@filter false
                t + len + back <= target * 1.08 && !(last != null && e.segment == last.segment && network.edgesFrom(cur).size > 1)
            }
            if (options.isEmpty()) break
            val weights = options.map { e ->
                val f = freshness[e.segment]
                val reuse = used[e.segment] ?: 0
                var w = (0.15 + 2.0 * f) * if (reuse > 0) 0.04 else 1.0
                if (t < target * 0.45 && (dist[e.to] ?: 0.0) > home) w *= 1.6 // head out first
                w * (0.5 + random.nextDouble())
            }
            val pick = options[weightedIndex(weights, random)]
            path += pick
            used[pick.segment] = (used[pick.segment] ?: 0) + 1
            t += network.segments[pick.segment].lengthM
            cur = pick.to
            last = pick
        }
        // Close the loop: follow the shortest-path tree home.
        val homeward = ArrayList<Edge>()
        var node = cur
        while (node != start) {
            val arrive = prev[node] ?: return null
            // arrive goes (parent -> node); walk it backwards.
            val parent = network.fromNodeOf(arrive)
            homeward += Edge(arrive.segment, parent, !arrive.forward)
            node = parent
        }
        return (path + homeward).takeIf { it.isNotEmpty() }
    }

    private fun weightedIndex(weights: List<Double>, random: Random): Int {
        val total = weights.sum()
        var r = random.nextDouble() * total
        weights.forEachIndexed { i, w -> r -= w; if (r <= 0) return i }
        return weights.lastIndex
    }

    private fun assemble(edges: List<Edge>): PlannedRoute {
        val points = ArrayList<LatLon>()
        var length = 0.0
        val seen = HashSet<Int>()
        var fresh = 0.0
        for (e in edges) {
            val pts = network.pointsOf(e)
            if (points.isEmpty()) points += pts else points += pts.drop(1)
            val seg = network.segments[e.segment]
            length += seg.lengthM
            if (seen.add(e.segment)) fresh += seg.lengthM * freshness[e.segment]
        }
        return PlannedRoute(edges, points, length, fresh, TurnList.build(network, edges))
    }

    private fun score(r: PlannedRoute, target: Double): Double {
        val distinct = r.edges.map { it.segment }.toSet().sumOf { network.segments[it].lengthM }
        val repeated = r.lengthM - distinct
        return r.freshM - 0.3 * repeated - 0.8 * abs(r.lengthM - target)
    }
}

/**
 * Turn-by-turn list for a route: one entry at each junction where the
 * direction changes by 20 degrees or more, or the street name changes, plus "arrive".
 * Directions use the same vocabulary as the scanner/watch:
 * left, right, slight-left, slight-right, sharp-left, sharp-right, straight, u-turn, arrive.
 */
object TurnList {
    private const val BEARING_SAMPLE_M = 20.0

    fun direction(angle: Double): String {
        val a = abs(angle)
        val side = if (angle > 0) "right" else "left"
        return when {
            a < 20 -> "straight"
            a < 45 -> "slight-$side"
            a < 135 -> side
            a < 165 -> "sharp-$side"
            else -> "u-turn"
        }
    }

    fun build(network: StreetNetwork, edges: List<Edge>): List<RouteTurn> {
        val turns = ArrayList<RouteTurn>()
        for (i in 1 until edges.size) {
            val inPts = network.pointsOf(edges[i - 1])
            val outPts = network.pointsOf(edges[i])
            val inLen = Geo.length(inPts)
            val outLen = Geo.length(outPts)
            val inBearing = Geo.bearing(Geo.pointAlong(inPts, maxOf(0.0, inLen - BEARING_SAMPLE_M)), inPts.last())
            val outBearing = Geo.bearing(outPts.first(), Geo.pointAlong(outPts, minOf(outLen, BEARING_SAMPLE_M)))
            val angle = Geo.turnAngle(inBearing, outBearing)
            val inName = network.segments[edges[i - 1].segment].name
            val outName = network.segments[edges[i].segment].name
            val dir = direction(angle)
            if (dir != "straight" || inName != outName) {
                val at = outPts.first()
                turns += RouteTurn(at.lat, at.lon, dir, outName)
            }
        }
        // Merge "straight" name changes with no real turn when the name only flickers (unnamed bits).
        val end = edges.lastOrNull()?.let { network.pointsOf(it).last() }
        if (end != null) turns += RouteTurn(end.lat, end.lon, "arrive", "start")
        return turns
    }

    /** Human text for a turn, e.g. "Turn right onto Elm St". */
    fun describe(t: RouteTurn): String = when (t.dir) {
        "arrive" -> "Arrive back at the start"
        "straight" -> "Continue onto ${t.street}"
        "u-turn" -> "Make a U-turn onto ${t.street}"
        else -> "Turn ${t.dir.replace('-', ' ')} onto ${t.street}"
    }
}
