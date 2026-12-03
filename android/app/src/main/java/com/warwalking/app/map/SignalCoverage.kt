// SignalCoverage.kt
// Hexagon binning ported from Pocket Nomad (Mesh module, Coverage.kt).
// SPDX-License-Identifier: Apache-2.0 (the ported HexGrid; WarWalker as a whole is GPL-3.0)
//
// "Signal coverage": where the phone was when it heard something, binned into
// hexagons coloured by the best signal heard there. Per band, so 6 GHz
// coverage (only the Pi scanner hears it) can be told apart from 2.4 GHz.

package com.warwalking.app.map

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/** Pointy-top axial hex grid on web-mercator meters. */
class HexGrid(val cellSize: Double = DEFAULT_CELL_M) {
    companion object {
        /** About half a city block: fine enough for walking. Pocket Nomad uses ~350 m for driving. */
        const val DEFAULT_CELL_M = 35.0
        private const val EARTH_RADIUS = 6_378_137.0
    }

    private fun mercator(lat: Double, lon: Double): Pair<Double, Double> {
        val clamped = maxOf(-85.0, minOf(85.0, lat))
        return EARTH_RADIUS * lon * PI / 180 to EARTH_RADIUS * ln(tan(PI / 4 + clamped * PI / 360))
    }

    private fun unmercator(x: Double, y: Double): Pair<Double, Double> =
        (2 * atan(exp(y / EARTH_RADIUS)) - PI / 2) * 180 / PI to x / EARTH_RADIUS * 180 / PI

    /** Axial (q, r) of the hexagon containing a point. */
    fun hex(latitude: Double, longitude: Double): Pair<Int, Int> {
        val (x, y) = mercator(latitude, longitude)
        val fq = (sqrt(3.0) / 3 * x - y / 3) / cellSize
        val fr = (2.0 / 3 * y) / cellSize
        val fs = -fq - fr
        var q = roundAway(fq)
        var r = roundAway(fr)
        val s = roundAway(fs)
        val dq = abs(q - fq)
        val dr = abs(r - fr)
        val ds = abs(s - fs)
        if (dq > dr && dq > ds) q = -r - s else if (dr > ds) r = -q - s
        return q.toInt() to r.toInt()
    }

    /** (lat, lon) of a cell's centre. */
    fun center(q: Int, r: Int): Pair<Double, Double> =
        unmercator(cellSize * sqrt(3.0) * (q + r / 2.0), cellSize * 1.5 * r)

    /** (lat, lon) of a cell's six corners. */
    fun corners(q: Int, r: Int): List<Pair<Double, Double>> {
        val cx = cellSize * sqrt(3.0) * (q + r / 2.0)
        val cy = cellSize * 1.5 * r
        return (0 until 6).map { i ->
            val a = (60.0 * i - 30) * PI / 180
            unmercator(cx + cellSize * cos(a), cy + cellSize * sin(a))
        }
    }

    private fun roundAway(v: Double): Double = if (v < 0) -floor(-v + 0.5) else floor(v + 0.5)
}

/** One hexagon: the best signal heard while the phone was inside it, and how many rows. */
data class HexCell(val q: Int, val r: Int, val bestRssi: Int, val count: Int)

enum class SignalLevel { STRONG, MEDIUM, WEAK }

object SignalCoverage {
    fun level(rssi: Int): SignalLevel = when {
        rssi >= -65 -> SignalLevel.STRONG
        rssi >= -80 -> SignalLevel.MEDIUM
        else -> SignalLevel.WEAK
    }

    /** Bins [sightings] (only [band] when given) into hexagons. */
    fun bin(sightings: Collection<Sighting>, band: String? = null, grid: HexGrid = HexGrid()): List<HexCell> {
        val cells = HashMap<Pair<Int, Int>, IntArray>() // [best, count]
        for (s in sightings) {
            if (band != null && s.band != band) continue
            val key = grid.hex(s.lat, s.lon)
            val c = cells.getOrPut(key) { intArrayOf(Int.MIN_VALUE, 0) }
            if (s.rssi > c[0]) c[0] = s.rssi
            c[1]++
        }
        return cells.map { (k, v) -> HexCell(k.first, k.second, v[0], v[1]) }
    }
}
