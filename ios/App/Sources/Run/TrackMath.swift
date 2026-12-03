import Foundation

/// Distance / moving time / elevation from a stream of phone fixes.
/// Fixes worse than `maxAccuracy` are ignored; steps under `minStep` are GPS
/// jitter and don't add distance until they accumulate.
struct TrackMath {
    static let maxAccuracy: Double = 30
    static let minStep: Double = 3
    /// Below this speed (m/s) the clock counts as stopped.
    static let movingSpeed: Double = 0.5
    /// A gap longer than this between fixes never counts as moving time.
    static let maxGap: TimeInterval = 30

    private(set) var distance: Double = 0
    private(set) var movingSeconds: Double = 0
    private(set) var elevationGain: Double = 0
    private(set) var splits: [TimeInterval] = []
    private var anchor: PhoneFix?
    private var lastTime: Date?
    private var lastAlt: Double?
    private var splitUnit: Double
    private var splitStartMoving: Double = 0

    init(splitUnitMeters: Double = 1000) {
        splitUnit = splitUnitMeters
    }

    /// Plain distance along a list of fixes (no jitter filtering).
    static func distance(of fixes: [PhoneFix]) -> Double {
        zip(fixes, fixes.dropFirst()).reduce(0) { $0 + haversine($1.0.lat, $1.0.lon, $1.1.lat, $1.1.lon) }
    }

    static func haversine(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6_371_000.0
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }

    mutating func add(_ fix: PhoneFix) {
        guard fix.accuracy >= 0, fix.accuracy <= Self.maxAccuracy else { return }
        guard let a = anchor, let t0 = lastTime else {
            anchor = fix; lastTime = fix.timestamp; lastAlt = fix.alt
            return
        }
        let dt = fix.timestamp.timeIntervalSince(t0)
        guard dt > 0 else { return }
        let d = Self.haversine(a.lat, a.lon, fix.lat, fix.lon)
        if d < Self.minStep {
            // Still: don't move the anchor (so slow drift isn't lost) but time passes.
            lastTime = fix.timestamp
            return
        }
        let speed = d / max(dt, 0.001)
        if dt <= Self.maxGap && speed >= Self.movingSpeed && speed < 12 {
            movingSeconds += dt
        }
        if speed < 12 { // ignore GPS teleports
            distance += d
            while distance >= Double(splits.count + 1) * splitUnit {
                splits.append(movingSeconds - splitStartMoving)
                splitStartMoving = movingSeconds
            }
        }
        if let la = lastAlt, fix.alt - la > 1 { elevationGain += fix.alt - la }
        lastAlt = fix.alt
        anchor = fix
        lastTime = fix.timestamp
    }

    /// Split times for a list of fixes (used by History for saved runs).
    static func splits(for fixes: [PhoneFix], unitMeters: Double) -> [TimeInterval] {
        var m = TrackMath(splitUnitMeters: unitMeters)
        fixes.forEach { m.add($0) }
        return m.splits
    }
}
