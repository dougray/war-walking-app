import Foundation

// OpenStreetMap street graph, ported from Android's routes/StreetNetwork.kt.

/// One OSM way as returned by Overpass `out geom`.
struct OsmWay: Equatable, Sendable {
    var id: Int64
    var nodeIds: [Int64]
    var geometry: [LatLon]
    var tags: [String: String]

    var highway: String? { tags["highway"] }

    /// Street name for turn lists; unnamed footways read as "path".
    var displayName: String {
        if let n = tags["name"] { return n }
        if let r = tags["ref"] { return r }
        switch highway {
        case "footway", "path", "pedestrian", "steps", "cycleway", "track": return "path"
        case "service": return "service road"
        default: return "unnamed street"
        }
    }
}

/// An admin area (city) found via Overpass. Overpass area id = 3600000000 + relation id.
struct OsmArea: Equatable, Hashable, Identifiable, Sendable {
    var areaId: Int64
    var name: String
    var adminLevel: Int?
    var tags: [String: String]

    var id: Int64 { areaId }

    /// "Austin · Texas · level 8"
    var subtitle: String {
        [tags["is_in:state"] ?? tags["is_in"], adminLevel.map { "level \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A street segment: a piece of one way between two junctions (or way ends).
/// Coverage and routing work on these, so "this block of Elm St" is the unit.
struct StreetSegment: Equatable, Sendable {
    var id: String
    var wayId: Int64
    var name: String
    var fromNode: Int64
    var toNode: Int64
    var points: [LatLon]
    var length: Double
}

/// Overpass QL builders. Keyless public API; see OverpassClient for usage-policy handling.
enum OverpassQueries {
    /// Walkable ways; excludes motorways, private/no-foot ways, parking aisles/driveways, and
    /// mapped sidewalks (they duplicate the street). Same filter as Android.
    static let walkableFilter =
        "[\"highway\"~\"^(residential|living_street|pedestrian|footway|path|steps|track|service|unclassified|" +
        "tertiary|tertiary_link|secondary|secondary_link|primary|primary_link|cycleway)$\"]" +
        "[\"access\"!~\"^(private|no)$\"][\"foot\"!~\"^no$\"]" +
        "[\"service\"!~\"^(parking_aisle|driveway|drive-through)$\"]" +
        "[\"footway\"!~\"^(sidewalk|crossing)$\"][\"area\"!=\"yes\"]"

    static func walkableWays(_ b: BBox) -> String {
        "[out:json][timeout:90];way\(walkableFilter)(\(fmt(b.south)),\(fmt(b.west)),\(fmt(b.north)),\(fmt(b.east)));out geom;"
    }

    static func walkableWaysInArea(_ areaId: Int64) -> String {
        "[out:json][timeout:180];area(id:\(areaId))->.a;way\(walkableFilter)(area.a);out geom;"
    }

    /// Admin areas containing a point (city, county...).
    static func areasAt(_ p: LatLon) -> String {
        "[out:json][timeout:25];is_in(\(fmt(p.lat)),\(fmt(p.lon)))->.a;" +
            "area.a[\"boundary\"=\"administrative\"][\"admin_level\"~\"^([5-9]|10)$\"][\"name\"];out tags;"
    }

    /// Admin areas by name (case-insensitive exact match).
    static func areasNamed(_ name: String) -> String {
        var safe = name.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
        safe = safe.replacingOccurrences(of: "[.^$*+?()\\[\\]{}|]", with: "", options: .regularExpression)
        return "[out:json][timeout:25];area[\"boundary\"=\"administrative\"][\"name\"~\"^\(safe)$\",i]" +
            "[\"admin_level\"~\"^([5-9]|10)$\"];out tags 25;"
    }

    static func fmt(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }
}

enum OverpassParser {
    private struct Root: Decodable { var elements: [Element]? }
    private struct Element: Decodable {
        var type: String?
        var id: Int64?
        var nodes: [Int64]?
        var geometry: [Point?]?
        var tags: [String: String]?
    }
    private struct Point: Decodable { var lat: Double; var lon: Double }

    enum ParseError: Error { case badJSON }

    static func parseWays(_ data: Data) throws -> [OsmWay] {
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else { throw ParseError.badJSON }
        return (root.elements ?? []).compactMap { e in
            guard e.type == "way", let id = e.id, let nodes = e.nodes, let geom = e.geometry,
                  geom.count == nodes.count, nodes.count >= 2 else { return nil }
            let pts = geom.compactMap { $0 }
            guard pts.count == geom.count else { return nil }
            return OsmWay(id: id, nodeIds: nodes, geometry: pts.map { LatLon($0.lat, $0.lon) }, tags: e.tags ?? [:])
        }
    }

    static func parseAreas(_ data: Data) throws -> [OsmArea] {
        guard let root = try? JSONDecoder().decode(Root.self, from: data) else { throw ParseError.badJSON }
        return (root.elements ?? []).compactMap { e -> OsmArea? in
            guard e.type == "area", let id = e.id, let tags = e.tags, let name = tags["name"] else { return nil }
            return OsmArea(areaId: id, name: name, adminLevel: tags["admin_level"].flatMap { Int($0) }, tags: tags)
        }
        // Stable sort, most specific (highest admin level) first.
        .enumerated().sorted { a, b in
            let la = a.element.adminLevel ?? 0, lb = b.element.adminLevel ?? 0
            return la != lb ? la > lb : a.offset < b.offset
        }.map(\.element)
    }
}

/// A directed traversal of one segment.
struct Edge: Equatable, Hashable, Sendable {
    var segment: Int
    var to: Int64
    var forward: Bool
}

/// The walkable graph: OSM ways split at junctions into `StreetSegment`s.
/// Built once per area, then shared by coverage, routing and city completion.
final class StreetNetwork: @unchecked Sendable {
    let segments: [StreetSegment]
    let nodes: [Int64: LatLon]
    let adjacency: [Int64: [Edge]]
    let totalLength: Double

    private init(segments: [StreetSegment], nodes: [Int64: LatLon], adjacency: [Int64: [Edge]]) {
        self.segments = segments
        self.nodes = nodes
        self.adjacency = adjacency
        self.totalLength = segments.reduce(0) { $0 + $1.length }
    }

    func edgesFrom(_ node: Int64) -> [Edge] { adjacency[node] ?? [] }

    /// Nearest junction/end node to `p` that has at least one edge.
    func nearestNode(_ p: LatLon) -> Int64? {
        var best: Int64?
        var bestD = Double.greatestFiniteMagnitude
        for id in adjacency.keys {
            guard let n = nodes[id] else { continue }
            let d = Geo.distance(p, n)
            if d < bestD || (d == bestD && id < (best ?? .max)) { bestD = d; best = id }
        }
        return best
    }

    /// Shortest distances from `start` over segment lengths, with the edge used to arrive at each node.
    func dijkstra(from start: Int64) -> (dist: [Int64: Double], prev: [Int64: Edge]) {
        var dist: [Int64: Double] = [start: 0]
        var prev: [Int64: Edge] = [:]
        var heap = MinHeap()
        heap.push(start, 0)
        while let (u, d) = heap.pop() {
            if d > (dist[u] ?? .greatestFiniteMagnitude) { continue }
            for e in edgesFrom(u) {
                let nd = d + segments[e.segment].length
                if nd < (dist[e.to] ?? .greatestFiniteMagnitude) {
                    dist[e.to] = nd
                    prev[e.to] = e
                    heap.push(e.to, nd)
                }
            }
        }
        return (dist, prev)
    }

    /// Segment geometry in travel direction.
    func points(of e: Edge) -> [LatLon] {
        let p = segments[e.segment].points
        return e.forward ? p : p.reversed()
    }

    func fromNode(of e: Edge) -> Int64 {
        let s = segments[e.segment]
        return e.forward ? s.fromNode : s.toNode
    }

    static func build(_ ways: [OsmWay]) -> StreetNetwork {
        var seen = Set<Int64>()
        let unique = ways.filter { seen.insert($0.id).inserted }
        // A node is a junction if it is used by more than one way, or twice by one way (loops).
        var uses: [Int64: Int] = [:]
        for w in unique { for n in w.nodeIds { uses[n, default: 0] += 1 } }
        var segments: [StreetSegment] = []
        var nodes: [Int64: LatLon] = [:]
        var adjacency: [Int64: [Edge]] = [:]
        for w in unique {
            var start = 0
            for i in 1..<w.nodeIds.count {
                let isEnd = i == w.nodeIds.count - 1
                if !isEnd && (uses[w.nodeIds[i]] ?? 0) < 2 { continue }
                let pts = Array(w.geometry[start...i])
                let len = Geo.length(pts)
                if len > 0.5 {
                    let from = w.nodeIds[start], to = w.nodeIds[i]
                    let idx = segments.count
                    segments.append(StreetSegment(id: "\(w.id):\(start)-\(i)", wayId: w.id, name: w.displayName,
                                                  fromNode: from, toNode: to, points: pts, length: len))
                    nodes[from] = pts[0]
                    nodes[to] = pts[pts.count - 1]
                    adjacency[from, default: []].append(Edge(segment: idx, to: to, forward: true))
                    if w.tags["oneway:foot"] != "yes" {
                        adjacency[to, default: []].append(Edge(segment: idx, to: from, forward: false))
                    }
                }
                start = i
            }
        }
        return StreetNetwork(segments: segments, nodes: nodes, adjacency: adjacency)
    }
}

/// Binary min-heap of (node, distance) for Dijkstra.
private struct MinHeap {
    private var items: [(Int64, Double)] = []

    mutating func push(_ n: Int64, _ d: Double) {
        items.append((n, d))
        var i = items.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            if items[p].1 <= items[i].1 { break }
            items.swapAt(p, i); i = p
        }
    }

    mutating func pop() -> (Int64, Double)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < items.count && items[l].1 < items[m].1 { m = l }
                if r < items.count && items[r].1 < items[m].1 { m = r }
                if m == i { break }
                items.swapAt(i, m); i = m
            }
        }
        return top
    }
}
