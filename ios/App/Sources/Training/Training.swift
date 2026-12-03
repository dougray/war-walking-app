import Foundation

// On-device training analysis, ported from Android's training/Training.kt.
// Plain Swift over timestamped GPS points and heart-rate samples, so it is
// unit tested without HealthKit or SwiftData.

struct TrainingPoint: Equatable, Sendable {
    /// Epoch milliseconds.
    var timeMs: Int64
    var lat: Double
    var lon: Double
    var alt: Double?

    var latLon: LatLon { LatLon(lat, lon) }
}

struct HrSample: Equatable, Sendable {
    var timeMs: Int64
    var bpm: Int
}

enum TrainingTrack {
    /// Cumulative distance (m) at each point.
    static func cumulative(_ points: [TrainingPoint]) -> [Double] {
        var out = [Double](repeating: 0, count: points.count)
        if points.count > 1 {
            for i in 1..<points.count {
                out[i] = out[i - 1] + Geo.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            }
        }
        return out
    }

    static func distance(_ points: [TrainingPoint]) -> Double { cumulative(points).last ?? 0 }

    /// Time spent moving: intervals faster than `minSpeed` m/s and shorter than `maxGapMs`.
    static func movingSeconds(_ points: [TrainingPoint], minSpeed: Double = 0.5, maxGapMs: Int64 = 60_000) -> Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            let dt = points[i].timeMs - points[i - 1].timeMs
            if dt <= 0 || dt > maxGapMs { continue }
            let d = Geo.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            if d / (Double(dt) / 1000) >= minSpeed { total += Double(dt) / 1000 }
        }
        return total
    }

    /// Elevation gain with a small hysteresis so GPS altitude noise doesn't add up.
    static func elevationGain<C: Collection>(_ points: C, threshold: Double = 3) -> Double where C.Element == TrainingPoint {
        var gain = 0.0
        var ref: Double?
        for p in points {
            guard let a = p.alt else { continue }
            guard let r = ref else { ref = a; continue }
            if a - r >= threshold { gain += a - r; ref = a } else if r - a >= threshold { ref = a }
        }
        return gain
    }

    /// Seconds per km, or nil when not moving.
    static func pace(distance: Double, seconds: Double) -> Double? { distance < 1 ? nil : seconds / (distance / 1000) }
}

struct Split: Equatable, Sendable {
    var index: Int
    var distance: Double
    var seconds: Double
    var elevationGain: Double

    /// Seconds per `unit`-long split, scaled for a partial last split.
    func pace(per unit: Double) -> Double { seconds * unit / distance }
}

enum Splits {
    static let km = 1000.0
    static let mile = 1609.344

    /// Splits every `unit` meters (time interpolated at each boundary); a last partial split over 50 m is included.
    static func compute(_ points: [TrainingPoint], unit: Double = km) -> [Split] {
        guard points.count > 1 else { return [] }
        let cum = TrainingTrack.cumulative(points)
        let total = cum[cum.count - 1]
        var splits: [Split] = []
        var boundary = unit
        var startTime = Double(points[0].timeMs)
        var startIdx = 0
        var index = 1
        for i in 1..<points.count {
            while cum[i] >= boundary {
                let f = (boundary - cum[i - 1]) / max(cum[i] - cum[i - 1], 1e-9)
                let t = Double(points[i - 1].timeMs) + f * Double(points[i].timeMs - points[i - 1].timeMs)
                splits.append(Split(index: index, distance: unit, seconds: (t - startTime) / 1000,
                                    elevationGain: TrainingTrack.elevationGain(points[startIdx...i])))
                index += 1
                startTime = t
                startIdx = i - 1
                boundary += unit
            }
        }
        let rest = total - (boundary - unit)
        if rest > 50 {
            splits.append(Split(index: index, distance: rest, seconds: (Double(points[points.count - 1].timeMs) - startTime) / 1000,
                                elevationGain: TrainingTrack.elevationGain(points[startIdx...])))
        }
        return splits
    }
}

enum BestEfforts {
    static let distances: [(meters: Double, label: String)] = [(1000, "1 km"), (Splits.mile, "1 mile"), (5000, "5 km"), (10000, "10 km")]

    /// Fastest time (s) to cover exactly `distance` anywhere within the track, or nil if too short.
    static func fastest(_ points: [TrainingPoint], distance: Double) -> Double? {
        guard points.count > 1 else { return nil }
        let cum = TrainingTrack.cumulative(points)
        guard cum[cum.count - 1] >= distance else { return nil }
        var best: Double?
        var i = 0
        for j in 1..<points.count {
            if cum[j] < distance { continue }
            let startD = cum[j] - distance
            while i + 1 < j && cum[i + 1] <= startD { i += 1 }
            // Interpolate the time at which distance startD was reached, between i and i+1.
            let span = max(cum[i + 1] - cum[i], 1e-9)
            let f = min(max((startD - cum[i]) / span, 0), 1)
            let tStart = Double(points[i].timeMs) + f * Double(points[i + 1].timeMs - points[i].timeMs)
            let secs = (Double(points[j].timeMs) - tStart) / 1000
            if best == nil || secs < best! { best = secs }
        }
        return best
    }

    static func all(_ points: [TrainingPoint]) -> [(label: String, seconds: Double?)] {
        distances.map { ($0.label, fastest(points, distance: $0.meters)) }
    }
}

/// Five heart-rate zones by % of max HR: <60, 60-70, 70-80, 80-90, >=90.
struct HrProfile: Equatable, Codable, Sendable {
    var maxHr = 190
    var restHr = 60

    func zone(of bpm: Int) -> Int {
        let pct = Double(bpm) / Double(maxHr)
        switch pct {
        case ..<0.6: return 0
        case ..<0.7: return 1
        case ..<0.8: return 2
        case ..<0.9: return 3
        default: return 4
        }
    }

    /// Lower bpm bound of each zone.
    var zoneFloors: [Int] {
        [0, Int(Double(maxHr) * 0.6), Int(Double(maxHr) * 0.7), Int(Double(maxHr) * 0.8), Int(Double(maxHr) * 0.9)]
    }

    static let defaultsKey = "training.hrProfile"

    static func load(_ defaults: UserDefaults = .standard) -> HrProfile {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(HrProfile.self, from: $0) } ?? HrProfile()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.defaultsKey) }
    }
}

enum HrAnalysis {
    /// Each sample counts until the next one, capped at `maxGapMs` (a dropout isn't time in zone).
    static func timeInZones(_ samples: [HrSample], profile: HrProfile, maxGapMs: Int64 = 30_000) -> [Double] {
        var zones = [Double](repeating: 0, count: 5)
        let sorted = samples.sorted { $0.timeMs < $1.timeMs }
        guard sorted.count > 1 else { return zones }
        for i in 0..<(sorted.count - 1) {
            let dt = min(max(sorted[i + 1].timeMs - sorted[i].timeMs, 0), maxGapMs)
            zones[profile.zone(of: sorted[i].bpm)] += Double(dt) / 1000
        }
        return zones
    }

    static func average(_ samples: [HrSample]) -> Int? {
        samples.isEmpty ? nil : Int(Double(samples.reduce(0) { $0 + $1.bpm }) / Double(samples.count))
    }
}

/// Banister TRIMP: sum of minutes x HRr x 0.64 e^(1.92 HRr), HRr = heart-rate reserve fraction.
enum Trimp {
    static func banister(_ samples: [HrSample], profile: HrProfile, maxGapMs: Int64 = 30_000) -> Double {
        let sorted = samples.sorted { $0.timeMs < $1.timeMs }
        guard sorted.count > 1 else { return 0 }
        var load = 0.0
        let range = Double(max(profile.maxHr - profile.restHr, 1))
        for i in 0..<(sorted.count - 1) {
            let minutes = Double(min(max(sorted[i + 1].timeMs - sorted[i].timeMs, 0), maxGapMs)) / 60_000
            let hrr = min(max(Double(sorted[i].bpm - profile.restHr) / range, 0), 1)
            load += minutes * hrr * 0.64 * exp(1.92 * hrr)
        }
        return load
    }

    /// No heart rate: assume an easy walk at 40% heart-rate reserve.
    static func estimate(movingSeconds: Double) -> Double {
        let hrr = 0.4
        return movingSeconds / 60 * hrr * 0.64 * exp(1.92 * hrr)
    }
}

struct FitnessDay: Equatable, Sendable {
    var date: Date
    var load: Double
    var ctl: Double
    var atl: Double
    var tsb: Double
}

/// Fitness (CTL, 42-day EWMA of daily load), fatigue (ATL, 7-day EWMA) and
/// form (TSB = yesterday's CTL - yesterday's ATL).
enum FitnessModel {
    static let ctlDays = 42.0
    static let atlDays = 7.0

    /// `dailyLoads` keyed by start of day in `calendar`.
    static func compute(dailyLoads: [Date: Double], from: Date, to: Date, calendar: Calendar = .current) -> [FitnessDay] {
        let kCtl = 1 - exp(-1 / ctlDays)
        let kAtl = 1 - exp(-1 / atlDays)
        var ctl = 0.0, atl = 0.0
        var out: [FitnessDay] = []
        var day = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to)
        while day <= end {
            let load = dailyLoads[day] ?? 0
            let tsb = ctl - atl
            ctl += (load - ctl) * kCtl
            atl += (load - atl) * kAtl
            out.append(FitnessDay(date: day, load: load, ctl: ctl, atl: atl, tsb: tsb))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }
}

struct RunSummary: Equatable, Sendable {
    var id: UUID
    var start: Date
    var distance: Double
    var movingSeconds: Double
}

struct WeekVolume: Equatable, Sendable {
    var weekStart: Date
    var distance: Double
    var seconds: Double
    var runs: Int
}

enum WeeklyVolume {
    /// Monday on or before `date`, at the start of the day.
    static func monday(of date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day) // 1 = Sunday
        return calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: day)!
    }

    /// Totals per Monday-starting week, oldest first, including empty weeks.
    static func compute(_ runs: [RunSummary], today: Date, weeks: Int = 12, calendar: Calendar = .current) -> [WeekVolume] {
        let thisWeek = monday(of: today, calendar: calendar)
        let byWeek = Dictionary(grouping: runs) { monday(of: $0.start, calendar: calendar) }
        return (0..<weeks).reversed().map { back in
            let start = calendar.date(byAdding: .day, value: -7 * back, to: thisWeek)!
            let list = byWeek[start] ?? []
            return WeekVolume(weekStart: start, distance: list.reduce(0) { $0 + $1.distance },
                              seconds: list.reduce(0) { $0 + $1.movingSeconds }, runs: list.count)
        }
    }
}

struct HeatCell: Equatable, Sendable {
    var lat: Double
    var lon: Double
    var count: Int
}

enum Heatmap {
    private struct Key: Hashable { var a: Int64; var b: Int64 }

    /// Bins tracks into ~`cellDeg` cells; each run counts once per cell it passes.
    static func bins(_ tracks: [[TrainingPoint]], cellDeg: Double = 0.0003) -> [HeatCell] {
        var counts: [Key: Int] = [:]
        for t in tracks {
            let cells = Set(t.map { Key(a: Int64(floor($0.lat / cellDeg)), b: Int64(floor($0.lon / cellDeg))) })
            for c in cells { counts[c, default: 0] += 1 }
        }
        return counts.map { HeatCell(lat: (Double($0.key.a) + 0.5) * cellDeg, lon: (Double($0.key.b) + 0.5) * cellDeg, count: $0.value) }
    }
}

struct SegmentEffort: Equatable, Sendable {
    var runId: UUID
    var start: Date
    var seconds: Double
}

struct PersonalSegment: Equatable, Sendable, Identifiable {
    var id: String
    var points: [LatLon]
    var length: Double
    var efforts: [SegmentEffort]
    var best: SegmentEffort? { efforts.min { $0.seconds < $1.seconds } }
    var number: String { id.replacingOccurrences(of: "seg-", with: "") }
}

struct RunTrack: Sendable {
    var id: UUID
    var points: [TrainingPoint]
}

/// Personal segments: stretches you've run in the same direction on two or
/// more runs. Each run becomes a sequence of ~`cellM` grid cells; any window
/// of `windowCells` consecutive cells shared by >= `minRuns` runs is a
/// candidate. Non-overlapping candidates, most-repeated first, become segments
/// with each run's time over that stretch.
enum PersonalSegments {
    private struct Visit { var cell: Int64; var idx: Int }
    private struct Window { var runId: UUID; var startIdx: Int; var endIdx: Int }

    static func find(_ runs: [RunTrack], cellM: Double = 40, windowCells: Int = 10, minRuns: Int = 2,
                     maxSegments: Int = 20) -> [PersonalSegment] {
        guard let origin = runs.first(where: { !$0.points.isEmpty })?.points.first?.latLon else { return [] }
        let proj = LocalProjection(origin: origin)
        func cellOf(_ p: TrainingPoint) -> Int64 {
            let cx = Int64(floor(proj.x(p.lon) / cellM)), cy = Int64(floor(proj.y(p.lat) / cellM))
            return (cx << 32) ^ (cy & 0xffff_ffff)
        }
        var windows: [String: [Window]] = [:]
        var order: [String] = [] // first-seen order, so ties sort the same every time
        var pointsById: [UUID: [TrainingPoint]] = [:]
        for run in runs {
            pointsById[run.id] = run.points
            var visits: [Visit] = []
            for (i, p) in run.points.enumerated() {
                let c = cellOf(p)
                if visits.last?.cell != c { visits.append(Visit(cell: c, idx: i)) }
            }
            guard visits.count >= windowCells else { continue }
            var seenHere = Set<String>()
            for s in 0...(visits.count - windowCells) {
                let key = visits[s..<(s + windowCells)].map { String($0.cell) }.joined(separator: ",")
                if !seenHere.insert(key).inserted { continue } // first time this run does it
                let endIdx = s + windowCells < visits.count ? visits[s + windowCells].idx - 1 : run.points.count - 1
                if windows[key] == nil { order.append(key) }
                windows[key, default: []].append(Window(runId: run.id, startIdx: visits[s].idx,
                                                        endIdx: max(endIdx, visits[s].idx)))
            }
        }
        let candidates = order.compactMap { k -> (String, [Window])? in
            let w = windows[k]!
            return Set(w.map(\.runId)).count >= minRuns ? (k, w) : nil
        }
        .enumerated().sorted { a, b in a.element.1.count != b.element.1.count ? a.element.1.count > b.element.1.count : a.offset < b.offset }
        .map(\.element)

        var usedCells = Set<String>()
        var result: [PersonalSegment] = []
        for (key, list) in candidates {
            let cells = key.split(separator: ",").map(String.init)
            if cells.filter({ usedCells.contains($0) }).count * 2 > cells.count { continue }
            usedCells.formUnion(cells)
            let first = list[0]
            let pts = Array(pointsById[first.runId]![first.startIdx...first.endIdx])
            var seenRuns = Set<UUID>()
            let efforts = list.filter { seenRuns.insert($0.runId).inserted }.map { w -> SegmentEffort in
                let p = pointsById[w.runId]!
                return SegmentEffort(runId: w.runId, start: Date(timeIntervalSince1970: Double(p[w.startIdx].timeMs) / 1000),
                                     seconds: Double(p[w.endIdx].timeMs - p[w.startIdx].timeMs) / 1000)
            }
            result.append(PersonalSegment(id: "seg-\(result.count + 1)", points: pts.map(\.latLon),
                                          length: TrainingTrack.distance(pts), efforts: efforts))
            if result.count >= maxSegments { break }
        }
        return result
    }
}

/// "5:52" / "1:02:03" style formatting for paces and durations.
func formatDuration(_ seconds: Double) -> String {
    let s = max(Int(seconds), 0)
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
