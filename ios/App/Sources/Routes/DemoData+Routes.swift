import Foundation
import SwiftData

/// Demo additions for the Routes and Training screens (`-WWDemoData` only,
/// in-memory store): runs along real downtown Austin streets so coverage and
/// personal segments have something to find, invented WiGLE density, and
/// invented heart rate. Nothing here is ever used outside demo mode.
extension DemoData {
    /// Start for the demo loop. Chosen so the planning circle stays inside one
    /// 0.05-degree Overpass tile (one download for the screenshots).
    static let routesStart = LatLon(30.2685, -97.7375)

    /// Street-following runs near 30.2672, -97.7431 (vertices on OSM street centrelines).
    static let streetRuns: [(daysAgo: Int, speed: Double, title: String, path: [LatLon])] = [
        (3, 2.6, "Congress & 6th", streetPathA),
        (8, 2.9, "Congress & 6th again", streetPathA),
        (12, 2.4, "Brazos block", streetPathB),
        (20, 2.7, "Warehouse district", streetPathB),
    ]

    /// Congress Ave 6th -> 9th, East 9th to San Jacinto, San Jacinto down to 5th, back along 5th.
    /// Intersections worked out from OpenStreetMap street lines (© OpenStreetMap contributors, ODbL).
    static let streetPathA: [LatLon] = [
        LatLon(30.268074, -97.742814), LatLon(30.270848, -97.741786), LatLon(30.270485, -97.740459),
        LatLon(30.270184, -97.739360), LatLon(30.267395, -97.740403), LatLon(30.266467, -97.740750),
        LatLon(30.266768, -97.741829), LatLon(30.267140, -97.743161), LatLon(30.268074, -97.742814),
    ]
    /// East along 7th from Congress to Trinity, up to 8th, back west along 8th.
    static let streetPathB: [LatLon] = [
        LatLon(30.268999, -97.742471), LatLon(30.268628, -97.741143), LatLon(30.268325, -97.740055),
        LatLon(30.268028, -97.738990), LatLon(30.268947, -97.738653), LatLon(30.269243, -97.739712),
        LatLon(30.269548, -97.740804), LatLon(30.269918, -97.742130), LatLon(30.268999, -97.742471),
    ]

    static func seedStreetRuns(into ctx: ModelContext) {
        let now = Date()
        for (i, r) in streetRuns.enumerated() where r.path.count > 1 {
            let dense = densify(r.path, step: r.speed * 3)
            let start = Calendar.current.date(byAdding: .day, value: -r.daysAgo, to: now)!.addingTimeInterval(-7200 - Double(i) * 300)
            let dist = Geo.length(r.path)
            let moving = Int(dist / r.speed)
            let nets = Int(dist / 8)
            let run = RunRecord(sessionName: ProtocolJSON.sessionName(for: start), title: r.title, startTime: start,
                                endTime: start.addingTimeInterval(Double(moving) + 60), stepsCounted: Int(dist * 1.35),
                                stepSource: .healthKit, apDiscovered: nets, wifi24: nets / 2, wifi5: nets / 4, wifi6: nets / 20,
                                ble: nets - nets / 2 - nets / 4 - nets / 20, newToYou: nets / 4, rowsLogged: nets * 3,
                                distanceMeters: dist, movingSeconds: moving, elevationGain: 12,
                                routePoints: RouteCodec.encode(RouteCodec.downsample(dense.map { (lat: $0.lat, lon: $0.lon) }, maxPoints: 300)),
                                scannerName: "WarWalker-3F2A", scannerModel: "pi-zero-2w")
            run.wigleTransId = "20261020-1000\(i)"
            ctx.insert(run)
            for (j, p) in dense.enumerated() {
                let tp = TrackPoint(timestamp: start.addingTimeInterval(Double(j) * 3), lat: p.lat, lon: p.lon,
                                    alt: 150 + 6 * sin(Double(j) / 40), horizontalAccuracy: 5, speed: r.speed)
                tp.run = run
                ctx.insert(tp)
            }
        }
    }

    /// Points every `step` meters along `path`.
    static func densify(_ path: [LatLon], step: Double) -> [LatLon] {
        let total = Geo.length(path)
        guard total > 0, step > 0 else { return path }
        return stride(from: 0.0, through: total, by: step).map { Geo.pointAlong(path, $0) }
    }

    /// Invented WiGLE density around `center`: busier toward downtown's west side.
    static func wigleCells(around center: LatLon) -> [String: WigleCell] {
        var rng = SeededRandom(seed: 7)
        var out: [String: WigleCell] = [:]
        let today = Freshness.epochDay(Date())
        for dy in -5...5 {
            for dx in -5...5 {
                let p = LatLon(center.lat + Double(dy) * WigleGrid.cellDeg, center.lon + Double(dx) * WigleGrid.cellDeg)
                let k = WigleGrid.key(p)
                let westness = max(0, Double(-dx + 5)) / 10
                let total = Int(30 + 900 * westness * westness * (0.4 + rng.nextDouble()))
                out[k] = WigleCell(key: k, total: total, medianLastSeenEpochDay: today - Int64(rng.nextDouble() * 900), fetchedAt: Date())
            }
        }
        return out
    }

    /// Invented heart rate following the run's speed (demo Training screen only).
    static func heartRate(for points: [TrainingPoint]) -> [HrSample] {
        guard points.count > 1 else { return [] }
        var out: [HrSample] = []
        var i = 0
        while i < points.count {
            let j = min(i + 3, points.count - 1)
            let d = Geo.distance(points[i].latLon, points[j].latLon)
            let dt = max(Double(points[j].timeMs - points[i].timeMs) / 1000, 1)
            let speed = d / dt
            let bpm = Int(105 + 18 * speed + 6 * sin(Double(i) / 25))
            out.append(HrSample(timeMs: points[i].timeMs, bpm: min(bpm, 185)))
            i += max(1, Int(5000 / max(Double(points[min(i + 1, points.count - 1)].timeMs - points[i].timeMs), 1)))
        }
        return out
    }
}
