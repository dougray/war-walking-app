package com.warwalking.app.training

import com.warwalking.app.geo.Geo
import com.warwalking.app.strava.GpxWriter
import com.warwalking.app.strava.StravaText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneOffset

class TrainingTest {
    private val lat0 = 30.0
    private val lon0 = -97.0
    private val degPerMeter = 180.0 / (Math.PI * Geo.EARTH_RADIUS_M)

    /** Straight north at [speeds] m/s per segment of [segmentM] meters, 1 point per second. */
    private fun run(speeds: List<Double>, segmentM: Double = 1000.0, startMs: Long = 0): List<TrackPoint> {
        val pts = ArrayList<TrackPoint>()
        var d = 0.0
        var t = startMs
        pts += TrackPoint(t, lat0, lon0, 100.0)
        for (v in speeds) {
            val end = d + segmentM
            while (d < end - 1e-9) {
                d = minOf(end, d + v)
                t += 1000
                pts += TrackPoint(t, lat0 + d * degPerMeter, lon0, 100.0)
            }
        }
        return pts
    }

    @Test fun distanceAndMovingTime() {
        val pts = run(listOf(2.0, 2.0))
        assertEquals(2000.0, Track.distance(pts), 5.0)
        assertEquals(1000.0, Track.movingSeconds(pts), 2.0)
        // A 10-minute stop at the end isn't moving time.
        val stopped = pts + TrackPoint(pts.last().timeMs + 600_000, pts.last().lat, pts.last().lon)
        assertEquals(1000.0, Track.movingSeconds(stopped), 2.0)
        assertEquals(500.0, Track.pace(2000.0, 1000.0)!!, 1e-9)
    }

    @Test fun splitsInterpolateBoundaries() {
        val pts = run(listOf(2.0, 4.0, 2.0), segmentM = 1000.0) + emptyList()
        val splits = Splits.compute(pts)
        assertEquals(3, splits.size)
        assertEquals(500.0, splits[0].seconds, 2.0)
        assertEquals(250.0, splits[1].seconds, 2.0)
        assertEquals(500.0, splits[2].seconds, 2.0)
        val partial = Splits.compute(run(listOf(2.0), segmentM = 1300.0))
        assertEquals(2, partial.size)
        assertEquals(300.0, partial[1].distanceM, 2.0)
        assertEquals(500.0, partial[1].pacePer(1000.0), 3.0)
    }

    @Test fun elevationGainIgnoresNoise() {
        val base = run(listOf(2.0), segmentM = 200.0)
        val noisy = base.mapIndexed { i, p -> p.copy(alt = 100.0 + (if (i % 2 == 0) 1.0 else 0.0) + i * 0.1) }
        assertEquals(10.0, Track.elevationGain(noisy), 3.0)
    }

    @Test fun bestEffortsFindFastestWindow() {
        // 2 km slow, 1 km fast, 2 km slow.
        val pts = run(listOf(2.0, 2.0, 5.0, 2.0, 2.0))
        assertEquals(200.0, BestEfforts.fastest(pts, 1000.0)!!, 2.0)
        // Best mile = the fast km + 609 m at 2 m/s.
        assertEquals(200.0 + 609.344 / 2.0, BestEfforts.fastest(pts, Splits.MILE)!!, 3.0)
        assertTrue(BestEfforts.fastest(pts, 5000.0)!! > 0)
        assertNull(BestEfforts.fastest(pts, 10000.0))
        assertEquals(4, BestEfforts.all(pts).size)
    }

    @Test fun hrZonesAndTrimp() {
        val profile = HrProfile(maxHr = 200, restHr = 60)
        assertEquals(0, profile.zoneOf(100))
        assertEquals(1, profile.zoneOf(125))
        assertEquals(2, profile.zoneOf(150))
        assertEquals(3, profile.zoneOf(170))
        assertEquals(4, profile.zoneOf(185))
        val samples = (0..60).map { HrSample(it * 10_000L, if (it < 30) 125 else 170) }
        val zones = HrAnalysis.timeInZones(samples, profile)
        assertEquals(300.0, zones[1], 0.1)
        assertEquals(300.0, zones[3], 0.1)
        // Gaps over 30 s are capped.
        assertEquals(30.0, HrAnalysis.timeInZones(listOf(HrSample(0, 125), HrSample(600_000, 125)), profile)[1], 0.1)

        // 60 minutes at HRr 0.5: 60 * 0.5 * 0.64 * e^0.96
        val steady = (0..360).map { HrSample(it * 10_000L, 130) }
        assertEquals(60 * 0.5 * 0.64 * Math.exp(0.96), Trimp.banister(steady, profile), 0.01)
        assertTrue(Trimp.estimate(3600.0) > 0)
        assertEquals(147, HrAnalysis.average(samples))
    }

    @Test fun fitnessModelEwma() {
        val start = LocalDate.of(2026, 1, 1)
        val loads = (0 until 100).associate { start.plusDays(it.toLong()) to 100.0 }
        val days = FitnessModel.compute(loads, start, start.plusDays(99))
        val last = days.last()
        // Steady load: ATL converges fast, CTL slowly; form negative while building.
        assertTrue(last.atl > 99.0)
        assertEquals(100 * (1 - Math.exp(-100 / 42.0)), last.ctl, 0.5)
        assertTrue(last.tsb < 0)
        assertEquals(0.0, days.first().tsb, 1e-9)
        // After rest, fatigue drops faster than fitness: form turns positive.
        val rest = FitnessModel.compute(loads, start, start.plusDays(120)).last()
        assertTrue(rest.tsb > 0)
    }

    @Test fun weeklyVolumeGroupsByMonday() {
        val today = LocalDate.of(2026, 11, 6) // Friday
        fun ms(d: LocalDate) = d.atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli() + 3_600_000
        val runs = listOf(
            RunSummary(1, ms(LocalDate.of(2026, 11, 2)), 3000.0, 1800.0), // Monday this week
            RunSummary(2, ms(LocalDate.of(2026, 11, 5)), 2000.0, 1200.0),
            RunSummary(3, ms(LocalDate.of(2026, 11, 1)), 5000.0, 3000.0), // Sunday last week
        )
        val weeks = WeeklyVolume.compute(runs, today, weeks = 3, zone = ZoneOffset.UTC)
        assertEquals(listOf(LocalDate.of(2026, 10, 19), LocalDate.of(2026, 10, 26), LocalDate.of(2026, 11, 2)), weeks.map { it.weekStart })
        assertEquals(5000.0, weeks[2].distanceM, 1e-9)
        assertEquals(2, weeks[2].runs)
        assertEquals(5000.0, weeks[1].distanceM, 1e-9)
        assertEquals(0, weeks[0].runs)
    }

    @Test fun heatmapCountsRunsPerCell() {
        val a = run(listOf(2.0), segmentM = 100.0)
        val cells = Heatmap.bins(listOf(a, a))
        assertTrue(cells.isNotEmpty())
        assertTrue(cells.all { it.count == 2 })
    }

    @Test fun personalSegmentsFoundOnRepeatedStretch() {
        val r1 = RunTrack(1, run(listOf(2.0), segmentM = 800.0, startMs = 0))
        val r2 = RunTrack(2, run(listOf(4.0), segmentM = 800.0, startMs = 10_000_000))
        val other = RunTrack(3, run(listOf(2.0), segmentM = 800.0).map { it.copy(lon = it.lon + 0.05) })
        val segs = PersonalSegments.find(listOf(r1, r2, other))
        assertTrue(segs.isNotEmpty())
        val s = segs.first()
        assertEquals(setOf(1L, 2L), s.efforts.map { it.runId }.toSet())
        assertEquals(2L, s.best!!.runId) // the faster run
        assertTrue(s.lengthM > 300)
        assertTrue(PersonalSegments.find(listOf(r1)).isEmpty())
    }

    @Test fun trackCodecRoundTrip() {
        val pts = listOf(TrackPoint(1000, 30.123456, -97.654321, 162.5), TrackPoint(2000, 30.2, -97.7))
        val back = TrackCodec.decodeTrack(TrackCodec.encodeTrack(pts))
        assertEquals(pts, back)
        val hr = listOf(HrSample(1, 120), HrSample(2, 121))
        assertEquals(hr, TrackCodec.decodeHr(TrackCodec.encodeHr(hr)))
        assertTrue(TrackCodec.decodeTrack(null).isEmpty())
    }

    @Test fun gpxHasTimesAndHeartRate() {
        val pts = listOf(TrackPoint(1793975400000, 30.0, -97.0, 100.0), TrackPoint(1793975405000, 30.0001, -97.0))
        val gpx = GpxWriter.write("Walk <1> & more", pts, listOf(HrSample(1793975400000, 120)))
        assertTrue(gpx.contains("<gpx version=\"1.1\""))
        assertEquals(2, Regex("<time>").findAll(gpx).count() - 1) // + metadata time
        assertTrue(gpx.contains("<time>2026-11-06T14:30:00Z</time>"))
        assertTrue(gpx.contains("<gpxtpx:hr>120</gpxtpx:hr>"))
        assertEquals(2, Regex("<gpxtpx:hr>").findAll(gpx).count()) // 2nd point is 5 s later, within 15 s
        assertTrue(gpx.contains("Walk &lt;1&gt; &amp; more"))
    }

    @Test fun stravaDescription() {
        assertEquals("412 networks, 38 new to WiGLE · WarWalker", StravaText.description(412, 38, 50))
        assertEquals("412 networks, 50 new to me · WarWalker", StravaText.description(412, null, 50))
        assertEquals("1 network · WarWalker", StravaText.description(1, null, null))
        assertEquals("123456", StravaText.duplicateActivityId("data.gpx duplicate of activity 123456"))
        assertEquals("987", StravaText.duplicateActivityId("x duplicate of <a href='/activities/987' target='_blank'>987</a>"))
        assertNull(StravaText.duplicateActivityId(null))
    }
}
