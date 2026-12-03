import Foundation

// Street coverage, ported from Android's routes/Coverage.kt.

/// A position from a run recorded while scanning.
struct TrackSample: Equatable, Sendable {
    var lat: Double
    var lon: Double
    /// Epoch milliseconds.
    var timeMs: Int64
}

struct SegmentCoverage: Equatable, Sendable {
    var fraction: Double
    var covered: Bool
    var lastCoveredAtMs: Int64?
}

struct Completion: Equatable, Sendable {
    var totalM: Double
    var coveredM: Double
    var coveredSegments: Int
    var totalSegments: Int
    var fraction: Double { totalM <= 0 ? 0 : coveredM / totalM }
}

/// Spatial index of run tracks (projected to meters, bucketed in a grid) so
/// "is this point within 25 m of anywhere I ran while scanning?" is fast.
/// Consecutive track points more than `maxJump` apart are not joined: that's
/// a GPS gap, not a path walked.
final class TrackIndex {
    private let proj: LocalProjection
    private let radius: Double
    private let cell: Double

    private struct Seg { var ax, ay, bx, by: Double; var timeMs: Int64 }
    private var grid: [Int64: [Seg]] = [:]

    private static func key(_ cx: Int, _ cy: Int) -> Int64 { (Int64(cx) << 32) | (Int64(cy) & 0xffff_ffff) }

    init(tracks: [[TrackSample]], origin: LatLon, radius: Double = Coverage.radius, maxJump: Double = 150) {
        proj = LocalProjection(origin: origin)
        self.radius = radius
        cell = max(radius, 25)
        for track in tracks {
            for i in track.indices {
                let a = track[i]
                let b = i + 1 < track.count ? track[i + 1] : a
                let ax = proj.x(a.lon), ay = proj.y(a.lat)
                var bx = proj.x(b.lon), by = proj.y(b.lat)
                if hypot(bx - ax, by - ay) > maxJump { bx = ax; by = ay }
                let seg = Seg(ax: ax, ay: ay, bx: bx, by: by, timeMs: max(a.timeMs, b.timeMs))
                let x0 = Int(floor(min(ax, bx) / cell)), x1 = Int(floor(max(ax, bx) / cell))
                let y0 = Int(floor(min(ay, by) / cell)), y1 = Int(floor(max(ay, by) / cell))
                for cx in x0...x1 { for cy in y0...y1 { grid[Self.key(cx, cy), default: []].append(seg) } }
            }
        }
    }

    var isEmpty: Bool { grid.isEmpty }

    /// Latest time any track passed within the radius of p, or nil.
    func coveredAt(_ p: LatLon) -> Int64? {
        let px = proj.x(p.lon), py = proj.y(p.lat)
        let cx = Int(floor(px / cell)), cy = Int(floor(py / cell))
        var best: Int64?
        for dx in -1...1 {
            for dy in -1...1 {
                guard let list = grid[Self.key(cx + dx, cy + dy)] else { continue }
                for s in list where LocalProjection.pointSegmentDistance(px, py, s.ax, s.ay, s.bx, s.by) <= radius {
                    if best == nil || s.timeMs > best! { best = s.timeMs }
                }
            }
        }
        return best
    }
}

/// Street coverage: a segment counts as scanned once runs (with the scanner
/// running) passed within 25 m of most (> 50%) of its length.
enum Coverage {
    static let radius = 25.0
    static let coveredFraction = 0.5
    private static let sampleStep = 10.0

    static func segment(_ seg: StreetSegment, index: TrackIndex) -> SegmentCoverage {
        if index.isEmpty { return SegmentCoverage(fraction: 0, covered: false, lastCoveredAtMs: nil) }
        let n = max(2, Int(seg.length / sampleStep) + 1)
        var hits = 0
        var last: Int64?
        for i in 0..<n {
            let p = Geo.pointAlong(seg.points, seg.length * Double(i) / Double(n - 1))
            if let t = index.coveredAt(p) {
                hits += 1
                if last == nil || t > last! { last = t }
            }
        }
        let fraction = Double(hits) / Double(n)
        return SegmentCoverage(fraction: fraction, covered: fraction > coveredFraction, lastCoveredAtMs: hits > 0 ? last : nil)
    }

    /// Coverage of every segment of `network`, indexed like network.segments.
    static func compute(_ network: StreetNetwork, tracks: [[TrackSample]]) -> [SegmentCoverage] {
        guard let box = BBox.of(network.nodes.values) else { return [] }
        let margin = box.expand(radius * 2)
        // Only track points near this area matter.
        let nearby = tracks.map { $0.filter { margin.contains(LatLon($0.lat, $0.lon)) } }.filter { !$0.isEmpty }
        let index = TrackIndex(tracks: nearby, origin: box.center)
        return network.segments.map { segment($0, index: index) }
    }

    static func completion(_ network: StreetNetwork, _ coverage: [SegmentCoverage]) -> Completion {
        var covered = 0.0
        var count = 0
        for (i, s) in network.segments.enumerated() where i < coverage.count && coverage[i].covered {
            covered += s.length
            count += 1
        }
        return Completion(totalM: network.totalLength, coveredM: covered, coveredSegments: count,
                          totalSegments: network.segments.count)
    }
}

/// Grid index of street segments, for "which street is this GPS fix on?"
/// during a run (live % fresh). Not in Android, which has no live % fresh yet.
final class SegmentIndex {
    private let proj: LocalProjection
    private let cell = 50.0
    private struct Piece { var segment: Int; var ax, ay, bx, by: Double }
    private var grid: [Int64: [Piece]] = [:]

    private static func key(_ cx: Int, _ cy: Int) -> Int64 { (Int64(cx) << 32) | (Int64(cy) & 0xffff_ffff) }

    init(network: StreetNetwork) {
        proj = LocalProjection(origin: BBox.of(network.nodes.values)?.center ?? LatLon(0, 0))
        for (si, s) in network.segments.enumerated() {
            for i in 1..<s.points.count {
                let a = s.points[i - 1], b = s.points[i]
                let p = Piece(segment: si, ax: proj.x(a.lon), ay: proj.y(a.lat), bx: proj.x(b.lon), by: proj.y(b.lat))
                let x0 = Int(floor(min(p.ax, p.bx) / cell)), x1 = Int(floor(max(p.ax, p.bx) / cell))
                let y0 = Int(floor(min(p.ay, p.by) / cell)), y1 = Int(floor(max(p.ay, p.by) / cell))
                for cx in x0...x1 { for cy in y0...y1 { grid[Self.key(cx, cy), default: []].append(p) } }
            }
        }
    }

    /// The closest segment within `radius` meters of `p`, if any.
    func nearest(_ p: LatLon, radius: Double = Coverage.radius) -> Int? {
        let px = proj.x(p.lon), py = proj.y(p.lat)
        let cx = Int(floor(px / cell)), cy = Int(floor(py / cell))
        var best: Int?
        var bestD = radius
        for dx in -1...1 {
            for dy in -1...1 {
                for piece in grid[Self.key(cx + dx, cy + dy)] ?? [] {
                    let d = LocalProjection.pointSegmentDistance(px, py, piece.ax, piece.ay, piece.bx, piece.by)
                    if d <= bestD { bestD = d; best = piece.segment }
                }
            }
        }
        return best
    }
}

/// Live "% fresh" for a run in progress: the share of the run's distance
/// whose legs lie on (within 25 m of) a street segment you hadn't scanned
/// before this run. Legs off any mapped street count toward the total only.
struct FreshTally {
    private(set) var freshM = 0.0
    private(set) var totalM = 0.0
    private var last: LatLon?

    var fraction: Double? { totalM < 20 ? nil : min(max(freshM / totalM, 0), 1) }

    /// Adds the leg from the previous point to `p`.
    mutating func add(_ p: LatLon, index: SegmentIndex, coveredBefore: [SegmentCoverage], maxJump: Double = 150) {
        defer { last = p }
        guard let a = last else { return }
        let d = Geo.distance(a, p)
        guard d > 0, d <= maxJump else { return }
        totalM += d
        let mid = LatLon((a.lat + p.lat) / 2, (a.lon + p.lon) / 2)
        if let s = index.nearest(mid), s < coveredBefore.count, !coveredBefore[s].covered { freshM += d }
    }
}
