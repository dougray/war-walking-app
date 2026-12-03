import Foundation

/// Scoring and streak rules, ported from Android so both platforms agree:
/// - points = verified steps x networks found (WalkSessionEntity.pointsEarned);
///   unverified runs store 0 steps, so they score 0.
/// - streak = consecutive local calendar days with a run (by end time) ending
///   today or yesterday; 0 once a whole day is missed (StreakCalculator).
enum Scoring {
    /// Android: stepsVerified. Rows from before step sources existed do not occur on iOS.
    static func stepsVerified(source: StepSource) -> Bool { source == .healthKit }

    static func points(steps: Int, networks: Int) -> Int64 {
        Int64(steps) * Int64(networks)
    }

    static func currentStreak(endTimes: [Date], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(endTimes.map { calendar.startOfDay(for: $0) })
        guard let mostRecent = days.max() else { return 0 }
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return 0 }
        if mostRecent < yesterday { return 0 }
        var streak = 0
        var cursor = mostRecent
        while days.contains(cursor) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    /// Points per local day for the last 7 days (oldest first), like Android's Profile chart.
    static func lastSevenDays(_ runs: [(end: Date, points: Int64)], now: Date = Date(),
                              calendar: Calendar = .current) -> [(day: Date, points: Int64)] {
        let today = calendar.startOfDay(for: now)
        var byDay: [Date: Int64] = [:]
        for r in runs { byDay[calendar.startOfDay(for: r.end), default: 0] += r.points }
        return (0..<7).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return (d, byDay[d] ?? 0)
        }
    }

    /// History card line (Android SessionSummary).
    static func summaryLine(steps: Int, source: StepSource, sensorSteps: Int?, networks: Int,
                            pending: Bool = false) -> (line: String, note: String?) {
        let aps = pluralize(networks, "network")
        if pending && !stepsVerified(source: source) {
            return ("Steps pending · \(aps)", "Apple Health was locked when this run was saved. Its steps are checked the next time you unlock your phone.")
        }
        if stepsVerified(source: source) {
            return ("\(pluralize(steps, "step")) · \(aps) · \(RunFormat.count(Int(points(steps: steps, networks: networks)))) pts", nil)
        }
        let note = "No points: steps weren't verified by Apple Health."
        if let s = sensorSteps {
            return ("~\(pluralize(s, "step")) (unverified) · \(aps)", note)
        }
        return ("Steps not counted · \(aps)", note)
    }

    static func pluralize(_ n: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(RunFormat.count(n)) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }
}

extension RunRecord {
    var stepsVerified: Bool { Scoring.stepsVerified(source: stepSource) }
    var pointsEarned: Int64 { Scoring.points(steps: stepsCounted, networks: apDiscovered) }
    var summary: (line: String, note: String?) {
        Scoring.summaryLine(steps: stepsCounted, source: stepSource, sensorSteps: sensorSteps, networks: apDiscovered,
                            pending: stepsPending)
    }
    var routeSketch: [(lat: Double, lon: Double)] { RouteCodec.decode(routePoints) }
}

/// Android's encodeRoutePoints / decodeRoutePoints.
enum RouteCodec {
    static func encode(_ points: [(lat: Double, lon: Double)]) -> String? {
        guard !points.isEmpty else { return nil }
        return points.map { "\($0.lat),\($0.lon)" }.joined(separator: ";")
    }

    static func decode(_ s: String?) -> [(lat: Double, lon: Double)] {
        guard let s, !s.isEmpty else { return [] }
        return s.split(separator: ";").compactMap { pair in
            let parts = pair.split(separator: ",")
            guard parts.count >= 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
            return (lat, lon)
        }
    }

    /// Keeps at most `maxPoints`, evenly spaced, always including the last point.
    static func downsample<T>(_ points: [T], maxPoints: Int) -> [T] {
        guard points.count > maxPoints, maxPoints > 1 else { return points }
        let step = Double(points.count - 1) / Double(maxPoints - 1)
        return (0..<maxPoints).map { points[Int((Double($0) * step).rounded())] }
    }
}
