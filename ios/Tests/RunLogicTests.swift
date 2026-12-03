import XCTest
@testable import WarWalker

final class RunAccumulatorTests: XCTestCase {
    let t0: Int64 = 1_793_975_400_000

    func wifi(_ seq: Int, _ bssid: String, freq: Int = 2437, ts: Int64? = nil, lat: Double? = 30.1, lon: Double? = -97.1,
              acc: Double? = 10) -> ScannerEvent {
        .wifi(WifiEvent(seq: seq, ts: ts ?? t0 + Int64(seq) * 10_000, bssid: bssid, ssid: "N\(seq)", auth: "[ESS]",
                        freq: freq, ch: 0, rssi: -60, lat: lat, lon: lon, alt: 100, acc: acc))
    }

    func ble(_ seq: Int, _ mac: String, lat: Double? = 30.1) -> ScannerEvent {
        .ble(BleEvent(seq: seq, ts: t0 + Int64(seq) * 10_000, mac: mac, name: "", rssi: -70, mfr: nil,
                      lat: lat, lon: lat == nil ? nil : -97.1, alt: nil, acc: lat == nil ? nil : 8))
    }

    let noPhone: (Date) -> PhoneFix? = { _ in nil }

    func testScannerFixKept() {
        var a = RunAccumulator(knownBefore: [])
        let row = a.ingest(wifi(1, "aa:00:00:00:00:01"), phoneFixAt: noPhone)
        XCTAssertEqual(row?.lat, 30.1)
        XCTAssertEqual(row?.accuracy, 10)
        XCTAssertEqual(row?.channel, 6, "channel derived from freq when ch is 0")
        XCTAssertEqual(row?.type, .wifi)
    }

    func testMissingFixFilledFromPhone() {
        var a = RunAccumulator(knownBefore: [])
        let phone = PhoneFix(timestamp: Date(), lat: 1, lon: 2, alt: 3, accuracy: 5)
        let row = a.ingest(wifi(1, "aa:00:00:00:00:01", lat: nil, lon: nil, acc: nil), phoneFixAt: { _ in phone })
        XCTAssertEqual(row?.lat, 1)
        XCTAssertEqual(row?.lon, 2)
        XCTAssertEqual(row?.accuracy, 5)
    }

    func testBetterPhoneFixPreferred() {
        var a = RunAccumulator(knownBefore: [])
        let phone = PhoneFix(timestamp: Date(), lat: 1, lon: 2, alt: 3, accuracy: 4)
        let row = a.ingest(wifi(1, "aa:00:00:00:00:01", acc: 25), phoneFixAt: { _ in phone })
        XCTAssertEqual(row?.lat, 1)
        let row2 = a.ingest(wifi(2, "aa:00:00:00:00:02", acc: 3), phoneFixAt: { _ in phone })
        XCTAssertEqual(row2?.lat, 30.1, "scanner fix kept when it is better")
    }

    func testSimulatedRunNeverUsesPhoneFix() {
        var a = RunAccumulator(knownBefore: [])
        a.simulated = true
        let phone = PhoneFix(timestamp: Date(), lat: 1, lon: 2, alt: 3, accuracy: 1)
        let row = a.ingest(wifi(1, "aa:00:00:00:00:01", acc: 25), phoneFixAt: { _ in phone })
        XCTAssertEqual(row?.lat, 30.1, "an invented walk keeps the scanner's invented fix")
        XCTAssertNil(a.ingest(wifi(2, "aa:00:00:00:00:02", lat: nil, lon: nil, acc: nil), phoneFixAt: { _ in phone }),
                     "an unlocated simulated row is dropped, not placed at the phone")
    }

    func testUnlocatedRowDropped() {
        var a = RunAccumulator(knownBefore: [])
        XCTAssertNil(a.ingest(wifi(1, "aa:00:00:00:00:01", lat: nil, lon: nil, acc: nil), phoneFixAt: noPhone))
        XCTAssertNil(a.ingest(ble(2, "11:00:00:00:00:01", lat: nil), phoneFixAt: noPhone))
        XCTAssertEqual(a.rowsDropped, 2)
        XCTAssertEqual(a.totalUnique, 0, "dropped rows never count")
    }

    func testPoorPhoneFixNotUsed() {
        var a = RunAccumulator(knownBefore: [])
        let phone = PhoneFix(timestamp: Date(), lat: 1, lon: 2, alt: 3, accuracy: 500)
        XCTAssertNil(a.ingest(wifi(1, "aa:00:00:00:00:01", lat: nil, lon: nil, acc: nil), phoneFixAt: { _ in phone }))
    }

    func testDedupPerBandAndNewToYou() {
        var a = RunAccumulator(knownBefore: [NetworkKey.wifi("AA:00:00:00:00:01")])
        _ = a.ingest(wifi(1, "aa:00:00:00:00:01"), phoneFixAt: noPhone)
        _ = a.ingest(wifi(2, "aa:00:00:00:00:01"), phoneFixAt: noPhone)
        _ = a.ingest(wifi(3, "aa:00:00:00:00:02", freq: 5180), phoneFixAt: noPhone)
        _ = a.ingest(wifi(4, "aa:00:00:00:00:03", freq: 6115), phoneFixAt: noPhone)
        _ = a.ingest(ble(5, "11:00:00:00:00:01"), phoneFixAt: noPhone)
        _ = a.ingest(ble(6, "11:00:00:00:00:01"), phoneFixAt: noPhone)
        XCTAssertEqual(a.count(.ghz24), 1)
        XCTAssertEqual(a.count(.ghz5), 1)
        XCTAssertEqual(a.count(.ghz6), 1)
        XCTAssertEqual(a.count(.ble), 1)
        XCTAssertEqual(a.totalUnique, 4)
        XCTAssertEqual(a.newToYou, 3, "the known 2.4 GHz network (case-insensitive) is not new")
        XCTAssertEqual(a.live.first?.band, .ble, "newest first")
        XCTAssertEqual(a.live.count, 4)
    }

    func testDisabledBandIgnored() {
        var a = RunAccumulator(knownBefore: [])
        a.enabledBands = [.ghz24]
        XCTAssertNil(a.ingest(ble(1, "11:00:00:00:00:01"), phoneFixAt: noPhone))
        XCTAssertEqual(a.totalUnique, 0)
    }

    func testRowThrottle() {
        var a = RunAccumulator(knownBefore: [])
        XCTAssertNotNil(a.ingest(wifi(1, "aa:00:00:00:00:01", ts: t0), phoneFixAt: noPhone))
        XCTAssertNil(a.ingest(wifi(2, "aa:00:00:00:00:01", ts: t0 + 2000), phoneFixAt: noPhone))
        XCTAssertNotNil(a.ingest(wifi(3, "aa:00:00:00:00:01", ts: t0 + 6000), phoneFixAt: noPhone))
        XCTAssertEqual(a.rowsLogged, 2)
    }

    func testSeqDedupHandlesReplayOverlap() {
        var a = RunAccumulator(knownBefore: [])
        XCTAssertTrue(a.accept(seq: 1))
        XCTAssertTrue(a.accept(seq: 2))
        XCTAssertTrue(a.accept(seq: 5)) // live event arrives during replay
        XCTAssertFalse(a.accept(seq: 2)) // replay resends 2
        XCTAssertTrue(a.accept(seq: 3)) // ...and the missing ones still count
        XCTAssertEqual(a.lastSeq, 5)
        a.resetSeq()
        XCTAssertTrue(a.accept(seq: 1))
    }

    func testNearestFix() {
        let base = Date(timeIntervalSince1970: 1000)
        let fixes = (0..<10).map { PhoneFix(timestamp: base.addingTimeInterval(Double($0) * 10), lat: Double($0), lon: 0, alt: 0, accuracy: 5) }
        XCTAssertEqual(RunEngine.nearestFix(fixes, to: base.addingTimeInterval(31))?.lat, 3)
        XCTAssertEqual(RunEngine.nearestFix(fixes, to: base.addingTimeInterval(-5))?.lat, 0)
        XCTAssertNil(RunEngine.nearestFix(fixes, to: base.addingTimeInterval(200)))
        XCTAssertNil(RunEngine.nearestFix([], to: base))
    }
}

final class ScoringTests: XCTestCase {
    let cal = Calendar(identifier: .gregorian)
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 12))! }
    func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: now)! }

    func testStreakCountsBackFromToday() {
        XCTAssertEqual(Scoring.currentStreak(endTimes: [daysAgo(0), daysAgo(1), daysAgo(2), daysAgo(4)], now: now, calendar: cal), 3)
    }

    func testStreakStillAliveFromYesterday() {
        XCTAssertEqual(Scoring.currentStreak(endTimes: [daysAgo(1), daysAgo(2)], now: now, calendar: cal), 2)
    }

    func testStreakDecaysAfterMissedDay() {
        XCTAssertEqual(Scoring.currentStreak(endTimes: [daysAgo(2), daysAgo(3)], now: now, calendar: cal), 0)
        XCTAssertEqual(Scoring.currentStreak(endTimes: [], now: now, calendar: cal), 0)
    }

    func testMultipleRunsSameDayCountOnce() {
        XCTAssertEqual(Scoring.currentStreak(endTimes: [daysAgo(0), daysAgo(0).addingTimeInterval(-3600)], now: now, calendar: cal), 1)
    }

    func testPointsAreStepsTimesNetworks() {
        XCTAssertEqual(Scoring.points(steps: 5000, networks: 412), 2_060_000)
        XCTAssertTrue(Scoring.stepsVerified(source: .healthKit))
        XCTAssertFalse(Scoring.stepsVerified(source: .none))
    }

    func testSummaryLines() {
        XCTAssertNil(Scoring.summaryLine(steps: 10, source: .healthKit, sensorSteps: nil, networks: 2).note)
        let unverified = Scoring.summaryLine(steps: 0, source: .none, sensorSteps: 1200, networks: 1)
        XCTAssertTrue(unverified.line.hasPrefix("~"))
        XCTAssertTrue(unverified.line.contains("1 network"))
        XCTAssertNotNil(unverified.note)
    }

    func testLastSevenDays() {
        let days = Scoring.lastSevenDays([(daysAgo(0), 5), (daysAgo(0), 7), (daysAgo(6), 1), (daysAgo(9), 100)], now: now, calendar: cal)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.last?.points, 12)
        XCTAssertEqual(days.first?.points, 1)
    }

    func testRouteCodecMatchesAndroid() {
        let enc = RouteCodec.encode([(30.1, -97.2), (30.3, -97.4)])
        XCTAssertEqual(enc, "30.1,-97.2;30.3,-97.4")
        XCTAssertEqual(RouteCodec.decode(enc).count, 2)
        XCTAssertEqual(RouteCodec.decode("bad;30,1;x,y").count, 1)
        XCTAssertNil(RouteCodec.encode([]))
        XCTAssertEqual(RouteCodec.downsample(Array(0..<1000), maxPoints: 10).count, 10)
        XCTAssertEqual(RouteCodec.downsample(Array(0..<1000), maxPoints: 10).last, 999)
    }
}

final class TrackMathTests: XCTestCase {
    func testStraightLineDistanceAndMovingTime() {
        var m = TrackMath()
        let base = Date(timeIntervalSince1970: 0)
        // ~11.1 m north every 4 s (2.8 m/s) for 100 fixes = ~1100 m.
        for i in 0...100 {
            m.add(PhoneFix(timestamp: base.addingTimeInterval(Double(i) * 4), lat: 30 + Double(i) * 0.0001, lon: -97,
                           alt: 100, accuracy: 5))
        }
        XCTAssertEqual(m.distance, 1112, accuracy: 15)
        XCTAssertEqual(m.movingSeconds, 400, accuracy: 1)
        XCTAssertEqual(m.splits.count, 1)
    }

    func testJitterAndBadFixesIgnored() {
        var m = TrackMath()
        let base = Date(timeIntervalSince1970: 0)
        for i in 0..<50 {
            m.add(PhoneFix(timestamp: base.addingTimeInterval(Double(i)), lat: 30 + (i % 2 == 0 ? 0 : 0.00001), lon: -97,
                           alt: 100, accuracy: 5))
        }
        m.add(PhoneFix(timestamp: base.addingTimeInterval(60), lat: 31, lon: -97, alt: 100, accuracy: 200))
        XCTAssertEqual(m.distance, 0)
    }

    func testPaceFormatting() {
        XCTAssertEqual(RunFormat.pace(352, unit: .km), "5:52 /km")
        XCTAssertEqual(RunFormat.pace(352, unit: .mi, suffix: false), "9:26")
        XCTAssertEqual(RunFormat.pace(nil, unit: .km, suffix: false), "--:--")
        XCTAssertEqual(RunFormat.paceSecondsPerKm(distance: 3410, movingSeconds: 1200), 352)
        XCTAssertEqual(RunFormat.duration(3725), "1:02:05")
        XCTAssertEqual(RunFormat.cardinal(312), "NW")
    }
}
