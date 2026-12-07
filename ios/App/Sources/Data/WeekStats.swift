import Foundation

/// This week's totals for the weekly goal and the recap card. Simulated runs are
/// left out by the caller, like streaks and points.
struct WeekStats: Equatable {
    var runs = 0
    var networks = 0
    var newToYou = 0
    var distanceMeters = 0.0
    var movingSeconds = 0
    var points: Int64 = 0

    struct Run { var end: Date; var networks: Int; var newToYou: Int; var distance: Double; var seconds: Int; var points: Int64 }

    /// Runs that ended in the calendar week containing `now` (the locale's first weekday).
    static func compute(_ runs: [Run], now: Date = Date(), calendar: Calendar = .current) -> WeekStats {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return WeekStats() }
        var s = WeekStats()
        for r in runs where week.contains(r.end) {
            s.runs += 1; s.networks += r.networks; s.newToYou += r.newToYou
            s.distanceMeters += r.distance; s.movingSeconds += r.seconds; s.points += r.points
        }
        return s
    }

    /// 0...1, or nil when no goal is set.
    func progress(goal: Int) -> Double? {
        goal > 0 ? min(1, Double(networks) / Double(goal)) : nil
    }

    static let goalChoices = [0, 100, 250, 500, 1000, 2500]
}
