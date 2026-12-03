package com.warwalking.app.training

import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import com.warwalking.app.geo.LocalProjection
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.TemporalAdjusters
import kotlin.math.exp
import kotlin.math.floor

/**
 * On-device training analysis. Everything here is plain Kotlin over
 * timestamped GPS points and heart-rate samples, so it is unit tested on the JVM.
 */
data class TrackPoint(val timeMs: Long, val lat: Double, val lon: Double, val alt: Double? = null) {
    val latLon get() = LatLon(lat, lon)
}

data class HrSample(val timeMs: Long, val bpm: Int)

object Track {
    /** Cumulative distance (m) at each point. */
    fun cumulative(points: List<TrackPoint>): DoubleArray {
        val out = DoubleArray(points.size)
        for (i in 1 until points.size) out[i] = out[i - 1] + Geo.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
        return out
    }

    fun distance(points: List<TrackPoint>): Double = cumulative(points).lastOrNull() ?: 0.0

    /** Time spent moving: intervals faster than [minSpeed] m/s and shorter than [maxGapMs]. */
    fun movingSeconds(points: List<TrackPoint>, minSpeed: Double = 0.5, maxGapMs: Long = 60_000): Double {
        var total = 0.0
        for (i in 1 until points.size) {
            val dt = points[i].timeMs - points[i - 1].timeMs
            if (dt <= 0 || dt > maxGapMs) continue
            val d = Geo.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            if (d / (dt / 1000.0) >= minSpeed) total += dt / 1000.0
        }
        return total
    }

    /** Elevation gain with a small hysteresis so GPS altitude noise doesn't add up. */
    fun elevationGain(points: List<TrackPoint>, thresholdM: Double = 3.0): Double {
        var gain = 0.0
        var ref: Double? = null
        for (p in points) {
            val a = p.alt ?: continue
            val r = ref
            if (r == null) { ref = a; continue }
            if (a - r >= thresholdM) { gain += a - r; ref = a } else if (r - a >= thresholdM) ref = a
        }
        return gain
    }

    /** Seconds per km, or null when not moving. */
    fun pace(distanceM: Double, seconds: Double): Double? = if (distanceM < 1) null else seconds / (distanceM / 1000.0)
}

data class Split(val index: Int, val distanceM: Double, val seconds: Double, val elevationGainM: Double) {
    /** Seconds per [unitM]-long split, scaled for a partial last split. */
    fun pacePer(unitM: Double): Double = seconds * unitM / distanceM
}

object Splits {
    const val KM = 1000.0
    const val MILE = 1609.344

    /** Splits every [unitM] (time interpolated at each boundary); a last partial split over 50 m is included. */
    fun compute(points: List<TrackPoint>, unitM: Double = KM): List<Split> {
        if (points.size < 2) return emptyList()
        val cum = Track.cumulative(points)
        val total = cum.last()
        val splits = ArrayList<Split>()
        var boundary = unitM
        var startTime = points.first().timeMs.toDouble()
        var startIdx = 0
        var index = 1
        for (i in 1 until points.size) {
            while (cum[i] >= boundary) {
                val f = (boundary - cum[i - 1]) / (cum[i] - cum[i - 1]).coerceAtLeast(1e-9)
                val t = points[i - 1].timeMs + f * (points[i].timeMs - points[i - 1].timeMs)
                splits += Split(index++, unitM, (t - startTime) / 1000.0, Track.elevationGain(points.subList(startIdx, i + 1)))
                startTime = t
                startIdx = i - 1
                boundary += unitM
            }
        }
        val rest = total - (boundary - unitM)
        if (rest > 50) {
            splits += Split(index, rest, (points.last().timeMs - startTime) / 1000.0, Track.elevationGain(points.subList(startIdx, points.size)))
        }
        return splits
    }
}

object BestEfforts {
    val DISTANCES = listOf(1000.0 to "1 km", Splits.MILE to "1 mile", 5000.0 to "5 km", 10000.0 to "10 km")

    /** Fastest time (s) to cover exactly [distanceM] anywhere within the track, or null if too short. */
    fun fastest(points: List<TrackPoint>, distanceM: Double): Double? {
        if (points.size < 2) return null
        val cum = Track.cumulative(points)
        if (cum.last() < distanceM) return null
        var best: Double? = null
        var i = 0
        for (j in 1 until points.size) {
            if (cum[j] < distanceM) continue
            val startD = cum[j] - distanceM
            while (i + 1 < j && cum[i + 1] <= startD) i++
            // Interpolate the time at which distance startD was reached, between i and i+1.
            val span = (cum[i + 1] - cum[i]).coerceAtLeast(1e-9)
            val f = ((startD - cum[i]) / span).coerceIn(0.0, 1.0)
            val tStart = points[i].timeMs + f * (points[i + 1].timeMs - points[i].timeMs)
            val secs = (points[j].timeMs - tStart) / 1000.0
            if (best == null || secs < best) best = secs
        }
        return best
    }

    fun all(points: List<TrackPoint>): Map<String, Double?> = DISTANCES.associate { (d, label) -> label to fastest(points, d) }
}

/** Five heart-rate zones by % of max HR: <60, 60-70, 70-80, 80-90, >=90. */
data class HrProfile(val maxHr: Int = 190, val restHr: Int = 60) {
    fun zoneOf(bpm: Int): Int {
        val pct = bpm.toDouble() / maxHr
        return when {
            pct < 0.6 -> 0
            pct < 0.7 -> 1
            pct < 0.8 -> 2
            pct < 0.9 -> 3
            else -> 4
        }
    }

    /** Lower bpm bound of each zone. */
    fun zoneFloors(): List<Int> = listOf(0, (maxHr * 0.6).toInt(), (maxHr * 0.7).toInt(), (maxHr * 0.8).toInt(), (maxHr * 0.9).toInt())
}

object HrAnalysis {
    /** Each sample counts until the next one, capped at [maxGapMs] (a dropout isn't time in zone). */
    fun timeInZones(samples: List<HrSample>, profile: HrProfile, maxGapMs: Long = 30_000): DoubleArray {
        val zones = DoubleArray(5)
        val sorted = samples.sortedBy { it.timeMs }
        for (i in 0 until sorted.size - 1) {
            val dt = (sorted[i + 1].timeMs - sorted[i].timeMs).coerceIn(0, maxGapMs)
            zones[profile.zoneOf(sorted[i].bpm)] += dt / 1000.0
        }
        return zones
    }

    fun average(samples: List<HrSample>): Int? = samples.takeIf { it.isNotEmpty() }?.map { it.bpm }?.average()?.toInt()
}

/** Banister TRIMP: sum of minutes x HRr x 0.64 e^(1.92 HRr), HRr = heart-rate reserve fraction. */
object Trimp {
    fun banister(samples: List<HrSample>, profile: HrProfile, maxGapMs: Long = 30_000): Double {
        val sorted = samples.sortedBy { it.timeMs }
        var load = 0.0
        val range = (profile.maxHr - profile.restHr).coerceAtLeast(1)
        for (i in 0 until sorted.size - 1) {
            val minutes = (sorted[i + 1].timeMs - sorted[i].timeMs).coerceIn(0, maxGapMs) / 60_000.0
            val hrr = ((sorted[i].bpm - profile.restHr).toDouble() / range).coerceIn(0.0, 1.0)
            load += minutes * hrr * 0.64 * exp(1.92 * hrr)
        }
        return load
    }

    /** No heart rate: assume an easy walk at 40% heart-rate reserve. */
    fun estimate(movingSeconds: Double): Double {
        val hrr = 0.4
        return movingSeconds / 60.0 * hrr * 0.64 * exp(1.92 * hrr)
    }
}

data class FitnessDay(val date: LocalDate, val load: Double, val ctl: Double, val atl: Double, val tsb: Double)

/**
 * Fitness (CTL, 42-day EWMA of daily load), fatigue (ATL, 7-day EWMA) and
 * form (TSB = yesterday's CTL - yesterday's ATL).
 */
object FitnessModel {
    const val CTL_DAYS = 42.0
    const val ATL_DAYS = 7.0

    fun compute(dailyLoads: Map<LocalDate, Double>, from: LocalDate, to: LocalDate): List<FitnessDay> {
        val kCtl = 1 - exp(-1 / CTL_DAYS)
        val kAtl = 1 - exp(-1 / ATL_DAYS)
        var ctl = 0.0
        var atl = 0.0
        val out = ArrayList<FitnessDay>()
        var day = from
        while (!day.isAfter(to)) {
            val load = dailyLoads[day] ?: 0.0
            val tsb = ctl - atl
            ctl += (load - ctl) * kCtl
            atl += (load - atl) * kAtl
            out += FitnessDay(day, load, ctl, atl, tsb)
            day = day.plusDays(1)
        }
        return out
    }
}

data class RunSummary(val id: Long, val startMs: Long, val distanceM: Double, val movingSeconds: Double)
data class WeekVolume(val weekStart: LocalDate, val distanceM: Double, val seconds: Double, val runs: Int)

object WeeklyVolume {
    /** Totals per Monday-starting week, oldest first, including empty weeks in [weeks]. */
    fun compute(runs: List<RunSummary>, today: LocalDate, weeks: Int = 12, zone: ZoneId = ZoneId.systemDefault()): List<WeekVolume> {
        val thisWeek = today.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
        val byWeek = runs.groupBy {
            Instant.ofEpochMilli(it.startMs).atZone(zone).toLocalDate().with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
        }
        return (weeks - 1 downTo 0).map { back ->
            val start = thisWeek.minusWeeks(back.toLong())
            val list = byWeek[start].orEmpty()
            WeekVolume(start, list.sumOf { it.distanceM }, list.sumOf { it.movingSeconds }, list.size)
        }
    }
}

data class HeatCell(val lat: Double, val lon: Double, val count: Int)

object Heatmap {
    /** Bins tracks into ~[cellDeg] cells; each run counts once per cell it passes. */
    fun bins(tracks: List<List<TrackPoint>>, cellDeg: Double = 0.0003): List<HeatCell> {
        val counts = HashMap<Pair<Long, Long>, Int>()
        for (t in tracks) {
            val cells = t.map { floor(it.lat / cellDeg).toLong() to floor(it.lon / cellDeg).toLong() }.toSet()
            cells.forEach { counts[it] = (counts[it] ?: 0) + 1 }
        }
        return counts.map { (k, v) -> HeatCell((k.first + 0.5) * cellDeg, (k.second + 0.5) * cellDeg, v) }
    }
}

data class SegmentEffort(val runId: Long, val startMs: Long, val seconds: Double)
data class PersonalSegment(val id: String, val points: List<LatLon>, val lengthM: Double, val efforts: List<SegmentEffort>) {
    val best: SegmentEffort? get() = efforts.minByOrNull { it.seconds }
}

data class RunTrack(val id: Long, val points: List<TrackPoint>)

/**
 * Personal segments: stretches you've walked in the same direction on two or
 * more runs. Each run becomes a sequence of ~[cellM] grid cells; any window
 * of [windowCells] consecutive cells shared by >= [minRuns] runs is a
 * candidate. Non-overlapping candidates, most-repeated first, become segments
 * with each run's time over that stretch.
 */
object PersonalSegments {
    fun find(
        runs: List<RunTrack>,
        cellM: Double = 40.0,
        windowCells: Int = 10,
        minRuns: Int = 2,
        maxSegments: Int = 20,
    ): List<PersonalSegment> {
        val origin = runs.firstOrNull { it.points.isNotEmpty() }?.points?.first()?.latLon ?: return emptyList()
        val proj = LocalProjection(origin)

        data class Visit(val cell: Long, val idx: Int)
        data class Window(val runId: Long, val startIdx: Int, val endIdx: Int)

        fun cellOf(p: TrackPoint): Long {
            val cx = floor(proj.x(p.lon) / cellM).toLong()
            val cy = floor(proj.y(p.lat) / cellM).toLong()
            return (cx shl 32) xor (cy and 0xffffffffL)
        }

        val windows = HashMap<String, MutableList<Window>>()
        val pointsById = runs.associate { it.id to it.points }
        for (run in runs) {
            val visits = ArrayList<Visit>()
            run.points.forEachIndexed { i, p ->
                val c = cellOf(p)
                if (visits.isEmpty() || visits.last().cell != c) visits += Visit(c, i)
            }
            val seenHere = HashSet<String>()
            for (s in 0..visits.size - windowCells) {
                val key = visits.subList(s, s + windowCells).joinToString(",") { it.cell.toString() }
                if (!seenHere.add(key)) continue // first time this run does it
                val endIdx = if (s + windowCells < visits.size) visits[s + windowCells].idx - 1 else run.points.lastIndex
                windows.getOrPut(key) { mutableListOf() } += Window(run.id, visits[s].idx, endIdx.coerceAtLeast(visits[s].idx))
            }
        }

        val candidates = windows.filter { (_, w) -> w.map { it.runId }.toSet().size >= minRuns }
            .entries.sortedByDescending { it.value.size }
        val usedCells = HashSet<String>()
        val result = ArrayList<PersonalSegment>()
        for ((key, list) in candidates) {
            val cells = key.split(",")
            if (cells.count { it in usedCells } * 2 > cells.size) continue
            usedCells += cells
            val first = list.first()
            val pts = pointsById.getValue(first.runId).subList(first.startIdx, first.endIdx + 1)
            val efforts = list.distinctBy { it.runId }.map { w ->
                val p = pointsById.getValue(w.runId)
                SegmentEffort(w.runId, p[w.startIdx].timeMs, (p[w.endIdx].timeMs - p[w.startIdx].timeMs) / 1000.0)
            }
            result += PersonalSegment("seg-${result.size + 1}", pts.map { it.latLon }, Track.distance(pts), efforts)
            if (result.size >= maxSegments) break
        }
        return result
    }
}

/** "5:52" style formatting for paces and durations. */
fun formatDuration(seconds: Double): String {
    val s = seconds.toLong().coerceAtLeast(0)
    val h = s / 3600
    val m = (s % 3600) / 60
    val sec = s % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
}
