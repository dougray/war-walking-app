import XCTest
@testable import WarWalker

final class RecapReminderTests: XCTestCase {
    func cal(firstWeekday: Int = 2) -> Calendar {
        var c = Calendar(identifier: .gregorian); c.firstWeekday = firstWeekday; c.timeZone = TimeZone(identifier: "UTC")!; return c
    }
    func at(_ day: Int, _ hour: Int) -> Date { cal().date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! } // Dec 6 2026 = Sunday

    func week(_ runs: Int, _ networks: Int, _ new: Int = 0) -> WeekStats {
        var w = WeekStats(); w.runs = runs; w.networks = networks; w.newToYou = new; return w
    }
    func plan(_ w: WeekStats, goal: Int = 0, now: Date? = nil, firstWeekday: Int = 2) -> RecapReminder.Plan? {
        RecapReminder.plan(week: w, goal: goal, now: now ?? at(2, 12), calendar: cal(firstWeekday: firstWeekday), locale: Locale(identifier: "en_GB"))
    }

    func testFiresAtSixOnTheLastDayOfTheWeek() {
        XCTAssertEqual(plan(week(2, 320))?.at, at(6, 18))
        XCTAssertEqual(plan(week(2, 320), firstWeekday: 1)?.at, at(5, 18))
    }

    func testNothingWithoutRunsOrAfterTheTimeHasPassed() {
        XCTAssertNil(plan(WeekStats()))
        XCTAssertNil(plan(week(1, 5), now: at(6, 18)))
    }

    func testTextFollowsTheGoal() {
        XCTAssertEqual(plan(week(3, 1234, 54))?.text, "1,234 networks from 3 runs (54 new to you).")
        XCTAssertEqual(plan(week(3, 1234), goal: 1000)?.text, "Goal reached: 1,234 networks from 3 runs.")
        XCTAssertEqual(plan(week(3, 1234), goal: 2500)?.text, "1,234 of 2,500 networks from 3 runs.")
    }

    func testSingulars() {
        XCTAssertEqual(plan(week(1, 1, 1))?.text, "1 network from 1 run (1 new to you).")
    }
}
