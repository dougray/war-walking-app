import XCTest
@testable import WarWalker

/// Ports Android's TrainingTest (same synthetic runs, same expectations) plus
/// the iOS analysis pipeline. GPX/Strava/codec cases belong to other passes.
final class TrainingTests: XCTestCase {
    let lat0 = 30.0
    let lon0 = -97.0
    let degPerMeter = 180.0 / (Double.pi * Geo.earthRadius)

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// Straight north at `speeds` m/s per segment of `segmentM` meters, 1 point per second.
    func run(_ speeds: [Double], segmentM: Double = 1000, startMs: Int64 = 0) -> [TrainingPoint] {
        var pts = [TrainingPoint(timeMs: startMs, lat: lat0, lon: lon0, alt: 100)]
        var d = 0.0
        var t = startMs
        for v in speeds {
            let end = d + segmentM
            while d < end - 1e-9 {
                d = min(end, d + v)
                t += 1000
                pts.append(TrainingPoint(timeMs: t, lat: lat0 + d * degPerMeter, lon: lon0, alt: 100))
            }
        }
        return pts
    }

    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d))! }

    func testDistanceAndMovingTime() {
        let pts = run([2, 2])
        XCTAssertEqual(TrainingTrack.distance(pts), 2000, accuracy: 5)
        XCTAssertEqual(TrainingTrack.movingSeconds(pts), 1000, accuracy: 2)
        // A 10-minute stop at the end isn't moving time.
        let stopped = pts + [TrainingPoint(timeMs: pts.last!.timeMs + 600_000, lat: pts.last!.lat, lon: pts.last!.lon)]
        XCTAssertEqual(TrainingTrack.movingSeconds(stopped), 1000, accuracy: 2)
        XCTAssertEqual(TrainingTrack.pace(distance: 2000, seconds: 1000)!, 500, accuracy: 1e-9)
        XCTAssertNil(TrainingTrack.pace(distance: 0.5, seconds: 10))
    }

    func testSplitsInterpolateBoundaries() {
        let splits = Splits.compute(run([2, 4, 2]))
        XCTAssertEqual(splits.count, 3)
        XCTAssertEqual(splits[0].seconds, 500, accuracy: 2)
        XCTAssertEqual(splits[1].seconds, 250, accuracy: 2)
        XCTAssertEqual(splits[2].seconds, 500, accuracy: 2)
        let partial = Splits.compute(run([2], segmentM: 1300))
        XCTAssertEqual(partial.count, 2)
        XCTAssertEqual(partial[1].distance, 300, accuracy: 2)
        XCTAssertEqual(partial[1].pace(per: 1000), 500, accuracy: 3)
        // Mile splits.
        XCTAssertEqual(Splits.compute(run([2, 2]), unit: Splits.mile).first?.seconds ?? 0, 1609.344 / 2, accuracy: 2)
    }

    func testElevationGainIgnoresNoise() {
        let base = run([2], segmentM: 200)
        let noisy = base.enumerated().map { i, p -> TrainingPoint in
            var q = p
            q.alt = 100 + (i % 2 == 0 ? 1 : 0) + Double(i) * 0.1
            return q
        }
        XCTAssertEqual(TrainingTrack.elevationGain(noisy), 10, accuracy: 3)
    }

    func testBestEffortsFindFastestWindow() {
        // 2 km slow, 1 km fast, 2 km slow.
        let pts = run([2, 2, 5, 2, 2])
        XCTAssertEqual(BestEfforts.fastest(pts, distance: 1000)!, 200, accuracy: 2)
        // Best mile = the fast km + 609 m at 2 m/s.
        XCTAssertEqual(BestEfforts.fastest(pts, distance: Splits.mile)!, 200 + 609.344 / 2, accuracy: 3)
        XCTAssertGreaterThan(BestEfforts.fastest(pts, distance: 5000)!, 0)
        XCTAssertNil(BestEfforts.fastest(pts, distance: 10000))
        XCTAssertEqual(BestEfforts.all(pts).count, 4)
    }

    func testHrZonesAndTrimp() {
        let profile = HrProfile(maxHr: 200, restHr: 60)
        XCTAssertEqual(profile.zone(of: 100), 0)
        XCTAssertEqual(profile.zone(of: 125), 1)
        XCTAssertEqual(profile.zone(of: 150), 2)
        XCTAssertEqual(profile.zone(of: 170), 3)
        XCTAssertEqual(profile.zone(of: 185), 4)
        let samples = (0...60).map { HrSample(timeMs: Int64($0) * 10_000, bpm: $0 < 30 ? 125 : 170) }
        let zones = HrAnalysis.timeInZones(samples, profile: profile)
        XCTAssertEqual(zones[1], 300, accuracy: 0.1)
        XCTAssertEqual(zones[3], 300, accuracy: 0.1)
        // Gaps over 30 s are capped.
        XCTAssertEqual(HrAnalysis.timeInZones([HrSample(timeMs: 0, bpm: 125), HrSample(timeMs: 600_000, bpm: 125)], profile: profile)[1],
                       30, accuracy: 0.1)

        // 60 minutes at HRr 0.5: 60 * 0.5 * 0.64 * e^0.96
        let steady = (0...360).map { HrSample(timeMs: Int64($0) * 10_000, bpm: 130) }
        XCTAssertEqual(Trimp.banister(steady, profile: profile), 60 * 0.5 * 0.64 * exp(0.96), accuracy: 0.01)
        XCTAssertGreaterThan(Trimp.estimate(movingSeconds: 3600), 0)
        XCTAssertEqual(HrAnalysis.average(samples), 147)
        XCTAssertEqual(profile.zoneFloors, [0, 120, 140, 160, 180])
    }

    func testFitnessModelEwma() {
        let cal = utc
        let start = day(2026, 1, 1)
        var loads: [Date: Double] = [:]
        for i in 0..<100 { loads[cal.date(byAdding: .day, value: i, to: start)!] = 100 }
        let days = FitnessModel.compute(dailyLoads: loads, from: start, to: cal.date(byAdding: .day, value: 99, to: start)!, calendar: cal)
        XCTAssertEqual(days.count, 100)
        let last = days.last!
        // Steady load: ATL converges fast, CTL slowly; form negative while building.
        XCTAssertGreaterThan(last.atl, 99)
        XCTAssertEqual(last.ctl, 100 * (1 - exp(-100 / 42.0)), accuracy: 0.5)
        XCTAssertLessThan(last.tsb, 0)
        XCTAssertEqual(days.first!.tsb, 0, accuracy: 1e-9)
        // After rest, fatigue drops faster than fitness: form turns positive.
        let rest = FitnessModel.compute(dailyLoads: loads, from: start, to: cal.date(byAdding: .day, value: 120, to: start)!, calendar: cal).last!
        XCTAssertGreaterThan(rest.tsb, 0)
    }

    func testWeeklyVolumeGroupsByMonday() {
        let cal = utc
        let today = day(2026, 11, 6) // Friday
        func at(_ d: Date) -> Date { d.addingTimeInterval(3600) }
        let runs = [
            RunSummary(id: UUID(), start: at(day(2026, 11, 2)), distance: 3000, movingSeconds: 1800), // Monday this week
            RunSummary(id: UUID(), start: at(day(2026, 11, 5)), distance: 2000, movingSeconds: 1200),
            RunSummary(id: UUID(), start: at(day(2026, 11, 1)), distance: 5000, movingSeconds: 3000), // Sunday last week
        ]
        let weeks = WeeklyVolume.compute(runs, today: today, weeks: 3, calendar: cal)
        XCTAssertEqual(weeks.map(\.weekStart), [day(2026, 10, 19), day(2026, 10, 26), day(2026, 11, 2)])
        XCTAssertEqual(weeks[2].distance, 5000, accuracy: 1e-9)
        XCTAssertEqual(weeks[2].runs, 2)
        XCTAssertEqual(weeks[1].distance, 5000, accuracy: 1e-9)
        XCTAssertEqual(weeks[0].runs, 0)
    }

    func testHeatmapCountsRunsPerCell() {
        let a = run([2], segmentM: 100)
        let cells = Heatmap.bins([a, a])
        XCTAssertFalse(cells.isEmpty)
        XCTAssertTrue(cells.allSatisfy { $0.count == 2 })
    }

    func testPersonalSegmentsFoundOnRepeatedStretch() throws {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let r1 = RunTrack(id: id1, points: run([2], segmentM: 800, startMs: 0))
        let r2 = RunTrack(id: id2, points: run([4], segmentM: 800, startMs: 10_000_000))
        let other = RunTrack(id: id3, points: run([2], segmentM: 800).map { var p = $0; p.lon += 0.05; return p })
        let segs = PersonalSegments.find([r1, r2, other])
        let s = try XCTUnwrap(segs.first)
        XCTAssertEqual(Set(s.efforts.map(\.runId)), [id1, id2])
        XCTAssertEqual(s.best?.runId, id2) // the faster run
        XCTAssertGreaterThan(s.length, 300)
        XCTAssertTrue(PersonalSegments.find([r1]).isEmpty)
    }

    func testFormatDuration() {
        XCTAssertEqual(formatDuration(352), "5:52")
        XCTAssertEqual(formatDuration(3723), "1:02:03")
        XCTAssertEqual(formatDuration(-5), "0:00")
    }

    // MARK: iOS pipeline

    func testAnalyzeBuildsEverySection() {
        let cal = utc
        let now = day(2026, 11, 6).addingTimeInterval(12 * 3600)
        func input(_ daysAgo: Int, _ speeds: [Double], hr: Bool) -> TrainingModel.Input {
            let start = cal.date(byAdding: .day, value: -daysAgo, to: now)!
            let pts = run(speeds, startMs: Int64(start.timeIntervalSince1970 * 1000))
            let samples = hr ? stride(from: 0, to: pts.count, by: 5).map { HrSample(timeMs: pts[$0].timeMs, bpm: 150) } : []
            return TrainingModel.Input(id: UUID(), title: "Run \(daysAgo)", start: start, distance: 0, movingSeconds: 0,
                                       points: pts, hr: samples)
        }
        let inputs = [input(0, [2.5, 2.5, 3], hr: true), input(3, [2, 2], hr: false), input(10, [2.2, 2.2, 2.2], hr: true)]
        let r = TrainingModel.analyze(inputs, profile: HrProfile(), now: now, calendar: cal)
        XCTAssertEqual(r.runs.count, 3)
        XCTAssertEqual(r.fitness.count, 90)
        XCTAssertGreaterThan(r.fitness.last!.ctl, 0)
        XCTAssertEqual(r.weeks.count, 12)
        XCTAssertEqual(r.weeks.last!.runs, 2) // Fri + Tue this week
        XCTAssertNotNil(r.bests.first { $0.label == "1 km" }?.seconds)
        XCTAssertNil(r.bests.first { $0.label == "10 km" }?.seconds)
        XCTAssertTrue(r.runs[0].loadFromHr)
        XCTAssertFalse(r.runs[1].loadFromHr)
        XCTAssertEqual(r.runs[0].splitsKm.count, 3)
        XCTAssertNotNil(r.runs[0].hrZones)
        // All three run north from the same point: they share a personal segment.
        XCTAssertFalse(r.segments.isEmpty)
        XCTAssertFalse(r.heat.isEmpty)
    }

    func testHrProfilePersists() throws {
        let suite = "ww-hr-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(HrProfile.load(defaults), HrProfile(maxHr: 190, restHr: 60))
        HrProfile(maxHr: 178, restHr: 52).save(defaults)
        XCTAssertEqual(HrProfile.load(defaults), HrProfile(maxHr: 178, restHr: 52))
    }

    func testDemoHeartRateFollowsSpeed() {
        let slow = DemoData.heartRate(for: run([1.5], segmentM: 300))
        let fast = DemoData.heartRate(for: run([3.5], segmentM: 300))
        XCTAssertFalse(slow.isEmpty)
        XCTAssertGreaterThan(HrAnalysis.average(fast)!, HrAnalysis.average(slow)!)
    }
}
