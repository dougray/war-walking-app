import Foundation

// Pure-Swift geometry shared by routes, coverage and training. Ported from
// Android's geo/Geo.kt so both platforms measure the same way.

/// WGS84 decimal degrees.
struct LatLon: Equatable, Hashable, Codable, Sendable {
    var lat: Double
    var lon: Double

    init(_ lat: Double, _ lon: Double) { self.lat = lat; self.lon = lon }
    init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }

    var pair: LatLonPair { [lat, lon] }
}

struct BBox: Equatable, Sendable {
    var south: Double, west: Double, north: Double, east: Double

    func contains(_ p: LatLon) -> Bool { p.lat >= south && p.lat <= north && p.lon >= west && p.lon <= east }

    func expand(_ meters: Double) -> BBox {
        let dLat = meters / Geo.metersPerDegLat
        let dLon = meters / (Geo.metersPerDegLat * max(cos(((south + north) / 2) * .pi / 180), 0.01))
        return BBox(south: south - dLat, west: west - dLon, north: north + dLat, east: east + dLon)
    }

    var center: LatLon { LatLon((south + north) / 2, (west + east) / 2) }

    static func around(_ p: LatLon, radius: Double) -> BBox {
        BBox(south: p.lat, west: p.lon, north: p.lat, east: p.lon).expand(radius)
    }

    static func of<S: Sequence>(_ points: S) -> BBox? where S.Element == LatLon {
        var s = Double.greatestFiniteMagnitude, w = Double.greatestFiniteMagnitude
        var n = -Double.greatestFiniteMagnitude, e = -Double.greatestFiniteMagnitude
        var any = false
        for p in points {
            any = true
            s = min(s, p.lat); n = max(n, p.lat); w = min(w, p.lon); e = max(e, p.lon)
        }
        return any ? BBox(south: s, west: w, north: n, east: e) : nil
    }
}

enum Geo {
    static let earthRadius = 6_371_008.8
    static let metersPerDegLat = 111_320.0

    /// Great-circle distance in meters (haversine).
    static func distance(_ a: LatLon, _ b: LatLon) -> Double { distance(a.lat, a.lon, b.lat, b.lon) }

    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = p2 - p1, dl = (lon2 - lon1) * .pi / 180
        let h = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 2 * earthRadius * asin(sqrt(min(max(h, 0), 1)))
    }

    /// Initial bearing a -> b in degrees, 0 = north, clockwise, 0..<360.
    static func bearing(_ a: LatLon, _ b: LatLon) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Signed smallest difference to - from, in -180...180 (positive = clockwise / right).
    static func turnAngle(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    static func length(_ points: [LatLon]) -> Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<points.count { total += distance(points[i - 1], points[i]) }
        return total
    }

    /// Point at `meters` along `points` (clamped to the ends).
    static func pointAlong(_ points: [LatLon], _ meters: Double) -> LatLon {
        precondition(!points.isEmpty, "empty polyline")
        if meters <= 0 { return points[0] }
        var left = meters
        for i in 1..<points.count {
            let d = distance(points[i - 1], points[i])
            if d >= left && d > 0 {
                let f = left / d
                return LatLon(points[i - 1].lat + (points[i].lat - points[i - 1].lat) * f,
                              points[i - 1].lon + (points[i].lon - points[i - 1].lon) * f)
            }
            left -= d
        }
        return points[points.count - 1]
    }

    /// Keeps at most `max` points, evenly spaced, always the first and last (Android's `thin`).
    static func thin(_ points: [LatLon], max: Int) -> [LatLon] {
        guard points.count > max, max > 1 else { return points }
        let step = Double(points.count) / Double(max - 1)
        return (0..<(max - 1)).map { points[Int(Double($0) * step)] } + [points[points.count - 1]]
    }
}

/// Equirectangular projection to local meters around an origin. Accurate to
/// well under 1% across a city, which is all coverage and segment matching need.
struct LocalProjection: Sendable {
    let lat0: Double, lon0: Double, kx: Double, ky: Double

    init(origin: LatLon) {
        lat0 = origin.lat; lon0 = origin.lon
        kx = Geo.metersPerDegLat * cos(origin.lat * .pi / 180)
        ky = Geo.metersPerDegLat
    }

    func x(_ lon: Double) -> Double { (lon - lon0) * kx }
    func y(_ lat: Double) -> Double { (lat - lat0) * ky }
    func toLatLon(x: Double, y: Double) -> LatLon { LatLon(lat0 + y / ky, lon0 + x / kx) }

    /// Distance from p to segment ab, all in projected meters.
    static func pointSegmentDistance(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        let t = len2 == 0 ? 0 : min(max(((px - ax) * dx + (py - ay) * dy) / len2, 0), 1)
        let cx = ax + t * dx - px, cy = ay + t * dy - py
        return (cx * cx + cy * cy).squareRoot()
    }

    /// Parameter t (0...1) of the closest point on ab to p.
    static func projectT(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        return len2 == 0 ? 0 : min(max(((px - ax) * dx + (py - ay) * dy) / len2, 0), 1)
    }
}

/// Small seedable generator (SplitMix64) so route search is repeatable in tests.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextDouble() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
