import Foundation

// Loop route finder, freshness modes and turn list, ported from Android's
// routes/RouteFinder.kt so both platforms plan the same kind of loops.

enum RouteMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case freshForMe, freshForEveryone, stale

    var id: String { rawValue }

    var label: String {
        switch self {
        case .freshForMe: return "Fresh for me"
        case .freshForEveryone: return "Fresh for everyone"
        case .stale: return "Stale"
        }
    }

    var explanation: String {
        switch self {
        case .freshForMe: return "Streets you haven't scanned yet."
        case .freshForEveryone: return "Areas with few networks on WiGLE (uses your WiGLE key; fills in over a few days)."
        case .stale: return "Areas WiGLE hasn't seen updated in a long time."
        }
    }
}

/// WiGLE context for one grid cell (see `WigleGrid`).
struct WigleCell: Codable, Equatable, Sendable {
    var key: String
    var total: Int
    /// Days since 1970-01-01 of the median "last updated" of the networks WiGLE returned.
    var medianLastSeenEpochDay: Int64?
    var fetchedAt: Date?
}

/// ~250 m grid used to cache WiGLE density lookups.
enum WigleGrid {
    static let cellDeg = 0.0025

    static func key(_ p: LatLon) -> String {
        "\(Int64(floor(p.lat / cellDeg))):\(Int64(floor(p.lon / cellDeg)))"
    }

    /// South-west and north-east corners of a cell key.
    static func bounds(_ key: String) -> (sw: LatLon, ne: LatLon)? {
        let parts = key.split(separator: ":").compactMap { Int64($0) }
        guard parts.count == 2 else { return nil }
        let a = Double(parts[0]), b = Double(parts[1])
        return (LatLon(a * cellDeg, b * cellDeg), LatLon((a + 1) * cellDeg, (b + 1) * cellDeg))
    }

    static func center(_ key: String) -> LatLon? {
        bounds(key).map { LatLon(($0.sw.lat + $0.ne.lat) / 2, ($0.sw.lon + $0.ne.lon) / 2) }
    }
}

/// How valuable walking each segment is (0...1) for a route mode.
/// - Fresh for me: 1 if you haven't scanned it, else 0.
/// - Fresh for everyone: low WiGLE density -> high value; scanned-by-you streets count less.
/// - Stale: the older WiGLE's last sighting in that area, the higher the value.
/// Cells with no WiGLE data yet count as 0.5 (the grid fills in gradually).
enum Freshness {
    static func scores(_ network: StreetNetwork, coverage: [SegmentCoverage], mode: RouteMode,
                       wigle: [String: WigleCell] = [:], todayEpochDay: Int64 = 0) -> [Double] {
        let maxTotal = wigle.values.map(\.total).max() ?? 0
        return network.segments.enumerated().map { i, seg in
            let mine = i < coverage.count && coverage[i].covered
            switch mode {
            case .freshForMe:
                return mine ? 0 : 1
            case .freshForEveryone:
                let cell = wigle[WigleGrid.key(Geo.pointAlong(seg.points, seg.length / 2))]
                let density: Double
                if cell == nil { density = 0.5 }
                else if maxTotal <= 0 { density = 0 }
                else { density = log(1 + Double(cell!.total)) / log(1 + Double(maxTotal)) }
                return (1 - density) * (mine ? 0.3 : 1)
            case .stale:
                guard let cell = wigle[WigleGrid.key(Geo.pointAlong(seg.points, seg.length / 2))] else { return 0.5 }
                guard cell.total > 0, let last = cell.medianLastSeenEpochDay else { return 1 }
                return min(max(Double(todayEpochDay - last) / 730, 0), 1)
            }
        }
    }

    static func epochDay(_ date: Date, calendar: Calendar = .current) -> Int64 {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let d = utc.date(from: c) ?? date
        return Int64(floor(d.timeIntervalSince1970 / 86_400))
    }
}

/// A planned loop (Android's PlannedRoute; the seam's `PlannedRoute` is what is sent to the scanner/watch).
struct LoopRoute: Equatable, Sendable {
    var edges: [Edge]
    var points: [LatLon]
    var length: Double
    /// Length of distinct segments weighted by their freshness score.
    var freshM: Double
    var turns: [RouteTurn]
    /// Meters along `points` at which each turn happens (same order as `turns`).
    var turnOffsets: [Double]

    var freshFraction: Double { length <= 0 ? 0 : min(max(freshM / length, 0), 1) }
}

/// Builds a loop of roughly `target` meters from a start point that maximizes fresh
/// length. Randomized greedy search, many attempts, best score wins:
/// 1. Shortest-path tree from the start (so we always know the way home).
/// 2. Walk outward picking edges at random, weighted toward fresh, unused
///    segments, never taking an edge that would make the loop too long to close.
/// 3. Close the loop along the shortest path home.
/// Score = fresh length of distinct segments - penalties for repeated
/// segments and for missing the target distance.
struct RouteFinder {
    let network: StreetNetwork
    let freshness: [Double]

    func find(start: LatLon, target: Double, attempts: Int = 250, seed: UInt64 = 42) -> LoopRoute? {
        var rng = SeededRandom(seed: seed)
        guard let startNode = network.nearestNode(start) else { return nil }
        let (dist, prev) = network.dijkstra(from: startNode)
        var best: LoopRoute?
        var bestScore = -Double.greatestFiniteMagnitude
        for _ in 0..<attempts {
            guard let edges = attempt(start: startNode, target: target, dist: dist, prev: prev, rng: &rng) else { continue }
            let route = assemble(edges)
            let s = score(route, target: target)
            if s > bestScore { bestScore = s; best = route }
        }
        return best
    }

    private func attempt(start: Int64, target: Double, dist: [Int64: Double], prev: [Int64: Edge],
                         rng: inout SeededRandom) -> [Edge]? {
        var used: [Int: Int] = [:]
        var path: [Edge] = []
        var cur = start
        var t = 0.0
        var last: Edge?
        for _ in 0..<5_000 {
            guard let home = dist[cur] else { return nil }
            if t >= target * 0.5 && t + home >= target * 0.92 { break }
            let out = network.edgesFrom(cur)
            let options = out.filter { e in
                let len = network.segments[e.segment].length
                guard let back = dist[e.to] else { return false }
                return t + len + back <= target * 1.08 && !(last != nil && e.segment == last!.segment && out.count > 1)
            }
            if options.isEmpty { break }
            let weights = options.map { e -> Double in
                let f = freshness[e.segment]
                let reuse = used[e.segment] ?? 0
                var w = (0.15 + 2.0 * f) * (reuse > 0 ? 0.04 : 1.0)
                if t < target * 0.45 && (dist[e.to] ?? 0) > home { w *= 1.6 } // head out first
                return w * (0.5 + rng.nextDouble())
            }
            let pick = options[Self.weightedIndex(weights, rng: &rng)]
            path.append(pick)
            used[pick.segment, default: 0] += 1
            t += network.segments[pick.segment].length
            cur = pick.to
            last = pick
        }
        // Close the loop: follow the shortest-path tree home.
        var homeward: [Edge] = []
        var node = cur
        while node != start {
            guard let arrive = prev[node] else { return nil }
            // `arrive` goes (parent -> node); walk it backwards.
            let parent = network.fromNode(of: arrive)
            homeward.append(Edge(segment: arrive.segment, to: parent, forward: !arrive.forward))
            node = parent
        }
        let all = path + homeward
        return all.isEmpty ? nil : all
    }

    static func weightedIndex(_ weights: [Double], rng: inout SeededRandom) -> Int {
        let total = weights.reduce(0, +)
        var r = rng.nextDouble() * total
        for (i, w) in weights.enumerated() {
            r -= w
            if r <= 0 { return i }
        }
        return weights.count - 1
    }

    func assemble(_ edges: [Edge]) -> LoopRoute {
        var points: [LatLon] = []
        var length = 0.0
        var seen = Set<Int>()
        var fresh = 0.0
        for e in edges {
            let pts = network.points(of: e)
            if points.isEmpty { points += pts } else { points += pts.dropFirst() }
            let seg = network.segments[e.segment]
            length += seg.length
            if seen.insert(e.segment).inserted { fresh += seg.length * freshness[e.segment] }
        }
        let built = TurnList.build(network, edges: edges)
        return LoopRoute(edges: edges, points: points, length: length, freshM: fresh,
                         turns: built.map(\.turn), turnOffsets: built.map(\.offset))
    }

    private func score(_ r: LoopRoute, target: Double) -> Double {
        let distinct = Set(r.edges.map(\.segment)).reduce(0.0) { $0 + network.segments[$1].length }
        let repeated = r.length - distinct
        return r.freshM - 0.3 * repeated - 0.8 * abs(r.length - target)
    }
}

/// Turn-by-turn list for a route: one entry at each junction where the
/// direction changes by 20 degrees or more, or the street name changes, plus "arrive".
/// Directions use the same vocabulary as the scanner/watch:
/// left, right, slight-left, slight-right, sharp-left, sharp-right, straight, u-turn, arrive.
enum TurnList {
    private static let bearingSample = 20.0

    static func direction(_ angle: Double) -> String {
        let a = abs(angle)
        let side = angle > 0 ? "right" : "left"
        switch a {
        case ..<20: return "straight"
        case ..<45: return "slight-\(side)"
        case ..<135: return side
        case ..<165: return "sharp-\(side)"
        default: return "u-turn"
        }
    }

    /// Turns plus the distance along the route at which each one happens.
    static func build(_ network: StreetNetwork, edges: [Edge]) -> [(turn: RouteTurn, offset: Double)] {
        var turns: [(turn: RouteTurn, offset: Double)] = []
        var along = edges.isEmpty ? 0 : network.segments[edges[0].segment].length
        if edges.count > 1 {
            for i in 1..<edges.count {
                let inPts = network.points(of: edges[i - 1])
                let outPts = network.points(of: edges[i])
                let inLen = Geo.length(inPts), outLen = Geo.length(outPts)
                let inBearing = Geo.bearing(Geo.pointAlong(inPts, max(0, inLen - bearingSample)), inPts[inPts.count - 1])
                let outBearing = Geo.bearing(outPts[0], Geo.pointAlong(outPts, min(outLen, bearingSample)))
                let angle = Geo.turnAngle(from: inBearing, to: outBearing)
                let inName = network.segments[edges[i - 1].segment].name
                let outName = network.segments[edges[i].segment].name
                let dir = direction(angle)
                if dir != "straight" || inName != outName {
                    let at = outPts[0]
                    turns.append((RouteTurn(lat: at.lat, lon: at.lon, dir: dir, street: outName), along))
                }
                along += network.segments[edges[i].segment].length
            }
        }
        if let lastEdge = edges.last {
            let end = network.points(of: lastEdge).last!
            turns.append((RouteTurn(lat: end.lat, lon: end.lon, dir: "arrive", street: "start"), along))
        }
        return turns
    }

    /// Human text for a turn, e.g. "Turn right onto Elm St".
    static func describe(_ t: RouteTurn) -> String {
        let street = t.street ?? "the street"
        switch t.dir {
        case "arrive": return "Arrive back at the start"
        case "straight": return "Continue onto \(street)"
        case "u-turn": return "Make a U-turn onto \(street)"
        default: return "Turn \(t.dir.replacingOccurrences(of: "-", with: " ")) onto \(street)"
        }
    }

    /// SF Symbol for a turn direction.
    static func symbol(_ dir: String) -> String {
        switch dir {
        case "left": return "arrow.turn.up.left"
        case "right": return "arrow.turn.up.right"
        case "slight-left": return "arrow.up.left"
        case "slight-right": return "arrow.up.right"
        case "sharp-left": return "arrow.down.left"
        case "sharp-right": return "arrow.down.right"
        case "u-turn": return "arrow.uturn.down"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }
}

/// Follows a planned route during a run: which turn is next and how far it is.
/// Progress only moves forward along the route (so a loop's shared start/end
/// or an out-and-back doesn't jump ahead), searching a window just behind and
/// ahead of the last known position.
struct RouteFollower {
    let points: [LatLon]
    let turns: [RouteTurn]
    let turnOffsets: [Double]
    private let cumulative: [Double]
    private let proj: LocalProjection
    private(set) var along = 0.0
    private(set) var nextIndex = 0

    /// A fix this far from the route doesn't move progress.
    static let onRouteRadius = 40.0
    /// A turn counts as passed once you're this close to it, or past it along the route.
    static let passRadius = 15.0

    init(points: [LatLon], turns: [RouteTurn], turnOffsets: [Double]) {
        self.points = points
        self.turns = turns
        self.turnOffsets = turnOffsets.count == turns.count ? turnOffsets : Self.offsets(of: turns, on: points)
        var cum = [0.0]
        if points.count > 1 { for i in 1..<points.count { cum.append(cum[i - 1] + Geo.distance(points[i - 1], points[i])) } }
        cumulative = cum
        proj = LocalProjection(origin: points.first ?? LatLon(0, 0))
    }

    /// Turn offsets recovered from geometry (for a route restored without them): each
    /// turn is matched to the nearest vertex at or after the previous turn's.
    static func offsets(of turns: [RouteTurn], on points: [LatLon]) -> [Double] {
        var cum = [0.0]
        if points.count > 1 { for i in 1..<points.count { cum.append(cum[i - 1] + Geo.distance(points[i - 1], points[i])) } }
        var from = 0
        return turns.map { t in
            let p = LatLon(t.lat, t.lon)
            var best = from, bestD = Double.greatestFiniteMagnitude
            for i in from..<points.count {
                let d = Geo.distance(p, points[i])
                if d < bestD - 0.01 { bestD = d; best = i }
                if bestD < 1, d > 200 { break }
            }
            from = best
            return points.isEmpty ? 0 : cum[best]
        }
    }

    /// Updates progress with a new fix and returns the next turn and its distance (m).
    mutating func update(_ fix: LatLon) -> (turn: RouteTurn, distance: Double)? {
        guard points.count > 1, !turns.isEmpty else { return nil }
        let px = proj.x(fix.lon), py = proj.y(fix.lat)
        // Search the route window [along - 50, along + 400] for the closest point.
        var bestD = Double.greatestFiniteMagnitude
        var bestAlong = along
        for i in 1..<points.count {
            if cumulative[i] < along - 50 { continue }
            if cumulative[i - 1] > along + 400 { break }
            let ax = proj.x(points[i - 1].lon), ay = proj.y(points[i - 1].lat)
            let bx = proj.x(points[i].lon), by = proj.y(points[i].lat)
            let d = LocalProjection.pointSegmentDistance(px, py, ax, ay, bx, by)
            if d < bestD {
                bestD = d
                let t = LocalProjection.projectT(px, py, ax, ay, bx, by)
                bestAlong = cumulative[i - 1] + t * (cumulative[i] - cumulative[i - 1])
            }
        }
        if bestD <= Self.onRouteRadius, bestAlong > along { along = bestAlong }
        // Pass turns that are behind us or that we're standing on.
        while nextIndex < turns.count - 1 {
            let t = turns[nextIndex]
            let close = Geo.distance(fix, LatLon(t.lat, t.lon)) <= Self.passRadius
            if turnOffsets[nextIndex] <= along + 2 || close { nextIndex += 1 } else { break }
        }
        let t = turns[nextIndex]
        let straight = Geo.distance(fix, LatLon(t.lat, t.lon))
        let byRoute = turnOffsets[nextIndex] - along
        let distance = bestD <= Self.onRouteRadius && byRoute >= 0 ? byRoute : straight
        return (t, max(0, distance))
    }
}
