package com.warwalking.app.map

import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.scanner.RouteTurn

/** The next turn of a planned route from where the walker is now. Pure Kotlin. */
object NextTurn {
    data class Ahead(val turn: RouteTurn, val meters: Double)

    /**
     * Projects [me] onto the nearest vertex of [points] (searching forward
     * from [fromIndex] first, so a loop's shared start/end isn't confused),
     * and returns the first turn further along. Turns are in route order.
     */
    fun find(points: List<LatLon>, turns: List<RouteTurn>, me: LatLon): Ahead? {
        if (points.size < 2 || turns.isEmpty()) return null
        val along = DoubleArray(points.size)
        for (i in 1 until points.size) along[i] = along[i - 1] + Geo.distance(points[i - 1], points[i])
        val myIndex = points.indices.minBy { Geo.distance(me, points[it]) }
        val myAlong = along[myIndex]
        var searchFrom = 0
        for (t in turns) {
            val tp = LatLon(t.lat, t.lon)
            var best = searchFrom
            var bestD = Double.MAX_VALUE
            for (i in searchFrom until points.size) {
                val d = Geo.distance(tp, points[i])
                if (d < bestD) { bestD = d; best = i }
                if (bestD < 1.0) break
            }
            searchFrom = best
            if (along[best] > myAlong + 3.0) return Ahead(t, along[best] - myAlong)
        }
        return null
    }
}
