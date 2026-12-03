package com.warwalking.app.geo

import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/** WGS84 decimal degrees. Pure Kotlin geometry shared by routes, coverage and training. */
data class LatLon(val lat: Double, val lon: Double)

data class BBox(val south: Double, val west: Double, val north: Double, val east: Double) {
    fun contains(p: LatLon) = p.lat in south..north && p.lon in west..east
    fun expand(meters: Double): BBox {
        val dLat = meters / Geo.METERS_PER_DEG_LAT
        val dLon = meters / (Geo.METERS_PER_DEG_LAT * cos(Math.toRadians((south + north) / 2)).coerceAtLeast(0.01))
        return BBox(south - dLat, west - dLon, north + dLat, east + dLon)
    }
    val center get() = LatLon((south + north) / 2, (west + east) / 2)

    companion object {
        fun around(p: LatLon, radiusM: Double) = BBox(p.lat, p.lon, p.lat, p.lon).expand(radiusM)
        fun of(points: Iterable<LatLon>): BBox? {
            var s = Double.MAX_VALUE; var w = Double.MAX_VALUE; var n = -Double.MAX_VALUE; var e = -Double.MAX_VALUE
            var any = false
            for (p in points) { any = true; s = minOf(s, p.lat); n = maxOf(n, p.lat); w = minOf(w, p.lon); e = maxOf(e, p.lon) }
            return if (any) BBox(s, w, n, e) else null
        }
    }
}

object Geo {
    const val EARTH_RADIUS_M = 6_371_008.8
    const val METERS_PER_DEG_LAT = 111_320.0

    /** Great-circle distance in meters (haversine). */
    fun distance(a: LatLon, b: LatLon): Double = distance(a.lat, a.lon, b.lat, b.lon)

    fun distance(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val p1 = Math.toRadians(lat1)
        val p2 = Math.toRadians(lat2)
        val dp = p2 - p1
        val dl = Math.toRadians(lon2 - lon1)
        val h = sin(dp / 2).let { it * it } + cos(p1) * cos(p2) * sin(dl / 2).let { it * it }
        return 2 * EARTH_RADIUS_M * asin(sqrt(h.coerceIn(0.0, 1.0)))
    }

    /** Initial bearing a -> b in degrees, 0 = north, clockwise, 0..360. */
    fun bearing(a: LatLon, b: LatLon): Double {
        val p1 = Math.toRadians(a.lat)
        val p2 = Math.toRadians(b.lat)
        val dl = Math.toRadians(b.lon - a.lon)
        val y = sin(dl) * cos(p2)
        val x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (Math.toDegrees(atan2(y, x)) + 360.0) % 360.0
    }

    /** Signed smallest difference to - from, in -180..180 (positive = clockwise / right). */
    fun turnAngle(fromBearing: Double, toBearing: Double): Double {
        var d = (toBearing - fromBearing) % 360.0
        if (d > 180) d -= 360.0
        if (d <= -180) d += 360.0
        return d
    }

    fun length(points: List<LatLon>): Double {
        var total = 0.0
        for (i in 1 until points.size) total += distance(points[i - 1], points[i])
        return total
    }

    /** Point at [meters] along [points] (clamped to the ends). */
    fun pointAlong(points: List<LatLon>, meters: Double): LatLon {
        if (points.isEmpty()) error("empty polyline")
        if (meters <= 0) return points.first()
        var left = meters
        for (i in 1 until points.size) {
            val d = distance(points[i - 1], points[i])
            if (d >= left && d > 0) {
                val f = left / d
                return LatLon(points[i - 1].lat + (points[i].lat - points[i - 1].lat) * f,
                    points[i - 1].lon + (points[i].lon - points[i - 1].lon) * f)
            }
            left -= d
        }
        return points.last()
    }
}

/**
 * Equirectangular projection to local meters around an origin. Accurate to
 * well under 1% across a city, which is all coverage and segment matching need.
 */
class LocalProjection(origin: LatLon) {
    private val lat0 = origin.lat
    private val lon0 = origin.lon
    private val kx = Geo.METERS_PER_DEG_LAT * cos(lat0 * PI / 180.0)
    private val ky = Geo.METERS_PER_DEG_LAT

    fun x(lon: Double) = (lon - lon0) * kx
    fun y(lat: Double) = (lat - lat0) * ky
    fun toLatLon(x: Double, y: Double) = LatLon(lat0 + y / ky, lon0 + x / kx)

    companion object {
        /** Distance from point p to segment ab, all in projected meters. */
        fun pointSegmentDistance(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
            val dx = bx - ax
            val dy = by - ay
            val len2 = dx * dx + dy * dy
            val t = if (len2 == 0.0) 0.0 else (((px - ax) * dx + (py - ay) * dy) / len2).coerceIn(0.0, 1.0)
            val cx = ax + t * dx - px
            val cy = ay + t * dy - py
            return sqrt(cx * cx + cy * cy)
        }
    }
}
