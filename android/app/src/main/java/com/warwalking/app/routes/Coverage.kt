package com.warwalking.app.routes

import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.LatLon
import com.warwalking.app.geo.LocalProjection
import kotlin.math.floor
import kotlin.math.hypot

/** A position from a walk recorded while scanning. */
data class TrackSample(val lat: Double, val lon: Double, val timeMs: Long)

data class SegmentCoverage(val fraction: Double, val covered: Boolean, val lastCoveredAtMs: Long?)

data class Completion(val totalM: Double, val coveredM: Double, val coveredSegments: Int, val totalSegments: Int) {
    val fraction: Double get() = if (totalM <= 0) 0.0 else coveredM / totalM
}

/**
 * Spatial index of walk tracks (projected to meters, bucketed in a grid) so
 * "is this point within 25 m of anywhere I walked while scanning?" is fast.
 * Consecutive track points more than [maxJumpM] apart are not joined: that's
 * a GPS gap, not a path walked.
 */
class TrackIndex(
    tracks: List<List<TrackSample>>,
    origin: LatLon,
    private val radiusM: Double = Coverage.RADIUS_M,
    private val maxJumpM: Double = 150.0,
) {
    private val proj = LocalProjection(origin)
    private val cell = maxOf(radiusM, 25.0)

    private class Seg(val ax: Double, val ay: Double, val bx: Double, val by: Double, val timeMs: Long)

    private val grid = HashMap<Long, MutableList<Seg>>()

    private fun key(cx: Int, cy: Int): Long = (cx.toLong() shl 32) or (cy.toLong() and 0xffffffffL)

    init {
        for (track in tracks) {
            for (i in track.indices) {
                val a = track[i]
                val b = if (i + 1 < track.size) track[i + 1] else a
                val ax = proj.x(a.lon); val ay = proj.y(a.lat)
                var bx = proj.x(b.lon); var by = proj.y(b.lat)
                if (hypot(bx - ax, by - ay) > maxJumpM) { bx = ax; by = ay }
                val seg = Seg(ax, ay, bx, by, maxOf(a.timeMs, b.timeMs))
                val x0 = floor(minOf(ax, bx) / cell).toInt(); val x1 = floor(maxOf(ax, bx) / cell).toInt()
                val y0 = floor(minOf(ay, by) / cell).toInt(); val y1 = floor(maxOf(ay, by) / cell).toInt()
                for (cx in x0..x1) for (cy in y0..y1) grid.getOrPut(key(cx, cy)) { mutableListOf() } += seg
            }
        }
    }

    val isEmpty: Boolean get() = grid.isEmpty()

    /** Latest time any track passed within the radius of p, or null. */
    fun coveredAt(p: LatLon): Long? {
        val px = proj.x(p.lon); val py = proj.y(p.lat)
        val cx = floor(px / cell).toInt(); val cy = floor(py / cell).toInt()
        var best: Long? = null
        for (dx in -1..1) for (dy in -1..1) {
            val list = grid[key(cx + dx, cy + dy)] ?: continue
            for (s in list) {
                if (LocalProjection.pointSegmentDistance(px, py, s.ax, s.ay, s.bx, s.by) <= radiusM) {
                    if (best == null || s.timeMs > best) best = s.timeMs
                }
            }
        }
        return best
    }
}

/**
 * Street coverage: a segment counts as scanned once walks (with the scanner
 * running) passed within 25 m of most (> 50%) of its length.
 */
object Coverage {
    const val RADIUS_M = 25.0
    const val COVERED_FRACTION = 0.5
    private const val SAMPLE_STEP_M = 10.0

    fun segment(seg: StreetSegment, index: TrackIndex): SegmentCoverage {
        if (index.isEmpty) return SegmentCoverage(0.0, false, null)
        val n = maxOf(2, (seg.lengthM / SAMPLE_STEP_M).toInt() + 1)
        var hits = 0
        var last: Long? = null
        for (i in 0 until n) {
            val p = com.warwalking.app.geo.Geo.pointAlong(seg.points, seg.lengthM * i / (n - 1))
            val t = index.coveredAt(p)
            if (t != null) {
                hits++
                if (last == null || t > last) last = t
            }
        }
        val fraction = hits.toDouble() / n
        return SegmentCoverage(fraction, fraction > COVERED_FRACTION, if (hits > 0) last else null)
    }

    /** Coverage of every segment of [network], indexed like network.segments. */
    fun compute(network: StreetNetwork, tracks: List<List<TrackSample>>): List<SegmentCoverage> {
        val box = BBox.of(network.nodes.values) ?: return emptyList()
        val margin = box.expand(RADIUS_M * 2)
        // Only track points near this area matter.
        val nearby = tracks.map { t -> t.filter { margin.contains(LatLon(it.lat, it.lon)) } }.filter { it.isNotEmpty() }
        val index = TrackIndex(nearby, box.center)
        return network.segments.map { segment(it, index) }
    }

    fun completion(network: StreetNetwork, coverage: List<SegmentCoverage>): Completion {
        var covered = 0.0
        var count = 0
        network.segments.forEachIndexed { i, s ->
            if (coverage.getOrNull(i)?.covered == true) { covered += s.lengthM; count++ }
        }
        return Completion(network.totalLengthM, covered, count, network.segments.size)
    }
}
