import XCTest
@testable import WarWalker

final class WeekStatsTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func day(_ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 12))! } // Dec 6 2026 = Sunday

    func run(_ d: Int, nets: Int) -> WeekStats.Run {
        .init(end: day(d), networks: nets, newToYou: nets / 4, distance: 3000, seconds: 1800, points: Int64(nets) * 10)
    }

    func testCountsOnlyThisWeekMondayStart() {
        // Week of Mon Nov 30 .. Sun Dec 6; Nov 29 (Sun) belongs to the previous week.
        let runs = [run(6, nets: 100), run(1, nets: 50), WeekStats.Run(end: day(1).addingTimeInterval(-86_400 * 2), networks: 999, newToYou: 0, distance: 0, seconds: 0, points: 0)]
        let w = WeekStats.compute(runs, now: day(6), calendar: cal)
        XCTAssertEqual(w.runs, 2)
        XCTAssertEqual(w.networks, 150)
        XCTAssertEqual(w.distanceMeters, 6000)
        XCTAssertEqual(w.points, 1500)
    }

    func testProgress() {
        var w = WeekStats(); w.networks = 250
        XCTAssertNil(w.progress(goal: 0))
        XCTAssertEqual(w.progress(goal: 500), 0.5)
        XCTAssertEqual(w.progress(goal: 100), 1, "capped at 1")
    }

    func testEmptyWeek() {
        XCTAssertEqual(WeekStats.compute([], now: day(6), calendar: cal), WeekStats())
    }

    @MainActor
    func testWeekCardRenders() throws {
        var w = WeekStats(); w.runs = 3; w.networks = 740; w.newToYou = 120; w.distanceMeters = 14_000; w.movingSeconds = 5400
        let img = try XCTUnwrap(WeekCardRenderer.image(week: w, goal: 1000, streak: 5, unit: .km))
        XCTAssertEqual(img.size.width * img.scale, 1080)
        XCTAssertEqual(img.size.height * img.scale, 1350)
        if let out = ProcessInfo.processInfo.environment["WEEKCARD_OUT"], let png = img.pngData() {
            try png.write(to: URL(fileURLWithPath: out))
        }
    }
}
