import Foundation
import SwiftData

struct OverpassError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
}

/// Overpass API (OpenStreetMap, keyless). Usage policy: identify the app with
/// a real User-Agent, one request at a time (an actor), and cache results:
/// street data is cached on disk for 30 days in 0.05-degree tiles (~5 km), so
/// re-planning around the same area never re-downloads. Same rules as Android.
actor OverpassClient {
    static let shared = OverpassClient()

    let endpoint: URL
    private let session: URLSession

    init(endpoint: URL = URL(string: "https://overpass-api.de/api/interpreter")!, session: URLSession? = nil) {
        self.endpoint = endpoint
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 200
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
    }

    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        return "WarWalker-iOS/\(version) (open-source war-walking app; OSM data via Overpass)"
    }

    static func request(endpoint: URL, ql: String) -> URLRequest {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = ql.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        req.httpBody = Data("data=\(encoded)".utf8)
        return req
    }

    /// Runs one query; actor isolation keeps it to one request at a time.
    func query(_ ql: String) async throws -> Data {
        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: Self.request(endpoint: endpoint, ql: ql))
        } catch {
            throw OverpassError(message: "Can't reach OpenStreetMap's Overpass server. Check your connection.")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300:
            guard !data.isEmpty else { throw OverpassError(message: "Empty reply from OpenStreetMap.") }
            return data
        case 429: throw OverpassError(message: "OpenStreetMap's Overpass server is busy (rate limit). Try again in a minute.")
        case 504: throw OverpassError(message: "OpenStreetMap's Overpass server timed out. Try a smaller area.")
        case 502, 503: throw OverpassError(message: "OpenStreetMap's Overpass server is overloaded right now (HTTP \(code)). Try again in a few minutes.")
        default: throw OverpassError(message: "OpenStreetMap download failed (HTTP \(code)).")
        }
    }
}

/// Files under Application Support/osm, 30-day freshness by modification date.
struct OSMDiskCache {
    static let maxAge: TimeInterval = 30 * 24 * 3600
    let directory: URL

    static var standard: OSMDiskCache {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return OSMDiskCache(directory: base.appendingPathComponent("osm", isDirectory: true))
    }

    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    func fresh(_ name: String, now: Date = Date()) -> Data? {
        let u = url(name)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
              let mod = attrs[.modificationDate] as? Date, now.timeIntervalSince(mod) < Self.maxAge else { return nil }
        return try? Data(contentsOf: u)
    }

    func store(_ data: Data, as name: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(name), options: .atomic)
    }
}

/// Street networks (Overpass, disk-cached), the user's scanned tracks, and the WiGLE density cache.
final class RoutesRepository: @unchecked Sendable {
    static let tileDeg = 0.05
    static let wigleDailyBudget = 25

    let overpass: OverpassClient
    let cache: OSMDiskCache
    let defaults: UserDefaults

    init(overpass: OverpassClient = .shared, cache: OSMDiskCache = .standard, defaults: UserDefaults = .standard) {
        self.overpass = overpass
        self.cache = cache
        self.defaults = defaults
    }

    private func cached(_ name: String, _ ql: () -> String) async throws -> Data {
        if let d = cache.fresh(name) { return d }
        let data = try await overpass.query(ql())
        cache.store(data, as: name)
        return data
    }

    /// The 0.05-degree tiles a circle touches, as (row, column).
    static func tiles(around center: LatLon, radius: Double) -> [(Int64, Int64)] {
        let box = BBox.around(center, radius: radius)
        var out: [(Int64, Int64)] = []
        for ty in Int64(floor(box.south / tileDeg))...Int64(floor(box.north / tileDeg)) {
            for tx in Int64(floor(box.west / tileDeg))...Int64(floor(box.east / tileDeg)) { out.append((ty, tx)) }
        }
        return out
    }

    /// True when every tile for this circle is already on disk (no download needed).
    func isCached(around center: LatLon, radius: Double) -> Bool {
        Self.tiles(around: center, radius: radius).allSatisfy { cache.fresh("tile_\($0.0)_\($0.1).json") != nil }
    }

    /// Walkable network covering a circle around `center`.
    func networkAround(_ center: LatLon, radius: Double, progress: (String) -> Void = { _ in }) async throws -> StreetNetwork {
        let tiles = Self.tiles(around: center, radius: radius)
        var ways: [OsmWay] = []
        for (i, (ty, tx)) in tiles.enumerated() {
            progress("Loading OpenStreetMap streets (\(i + 1)/\(tiles.count))...")
            let box = BBox(south: Double(ty) * Self.tileDeg, west: Double(tx) * Self.tileDeg,
                           north: Double(ty + 1) * Self.tileDeg, east: Double(tx + 1) * Self.tileDeg)
            let json = try await cached("tile_\(ty)_\(tx).json") { OverpassQueries.walkableWays(box) }
            ways += try OverpassParser.parseWays(json)
        }
        return StreetNetwork.build(ways)
    }

    func cityNetwork(_ area: OsmArea) async throws -> StreetNetwork {
        let json = try await cached("city_\(area.areaId).json") { OverpassQueries.walkableWaysInArea(area.areaId) }
        return StreetNetwork.build(try OverpassParser.parseWays(json))
    }

    func citiesAt(_ p: LatLon) async throws -> [OsmArea] {
        try OverpassParser.parseAreas(try await overpass.query(OverpassQueries.areasAt(p)))
    }

    func citiesNamed(_ name: String) async throws -> [OsmArea] {
        try OverpassParser.parseAreas(try await overpass.query(OverpassQueries.areasNamed(name)))
    }

    /// Every run's track (scanning was on for the whole run). Runs with no
    /// networks or from the Mac's simulated walk don't count as scanned.
    /// Older runs without a stored track use their route sketch.
    /// Off the main thread: its own context, so loading every TrackPoint of
    /// every run never stalls the UI (or a run in progress).
    nonisolated static func scannedTracks(container: ModelContainer) -> [[TrackSample]] {
        scannedTracks(context: ModelContext(container))
    }

    nonisolated static func scannedTracks(context: ModelContext) -> [[TrackSample]] {
        let runs = (try? context.fetch(FetchDescriptor<RunRecord>())) ?? []
        return runs.compactMap { run in
            guard run.apDiscovered > 0, !run.simulated else { return nil }
            let pts = run.track.sorted { $0.timestamp < $1.timestamp }
            let samples: [TrackSample]
            if !pts.isEmpty {
                samples = pts.map { TrackSample(lat: $0.lat, lon: $0.lon, timeMs: Int64($0.timestamp.timeIntervalSince1970 * 1000)) }
            } else {
                let end = Int64(run.endTime.timeIntervalSince1970 * 1000)
                samples = RouteCodec.decode(run.routePoints).map { TrackSample(lat: $0.lat, lon: $0.lon, timeMs: end) }
            }
            return samples.isEmpty ? nil : samples
        }
    }

    // MARK: WiGLE density (user's own key, free tier, cached)

    private var wigleCacheURL: URL { cache.url("wigle_cells.json") }

    func loadWigleCells() -> [String: WigleCell] {
        guard let d = try? Data(contentsOf: wigleCacheURL),
              let list = try? JSONDecoder().decode([WigleCell].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func saveWigleCells(_ cells: [String: WigleCell]) {
        guard let d = try? JSONEncoder().encode(Array(cells.values)) else { return }
        cache.store(d, as: "wigle_cells.json")
    }

    func wigleBudgetLeft(today: Date = Date()) -> Int {
        let day = Self.dayString(today)
        if defaults.string(forKey: "routes.wigleDay") != day {
            defaults.set(day, forKey: "routes.wigleDay")
            defaults.set(0, forKey: "routes.wigleUsed")
        }
        return Self.wigleDailyBudget - defaults.integer(forKey: "routes.wigleUsed")
    }

    private func spend(all: Bool = false) {
        defaults.set(all ? Self.wigleDailyBudget : defaults.integer(forKey: "routes.wigleUsed") + 1, forKey: "routes.wigleUsed")
    }

    private static func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// Cell keys a network's segments fall in.
    static func wigleKeys(_ network: StreetNetwork) -> [String] {
        var seen = Set<String>()
        return network.segments.compactMap { s in
            let k = WigleGrid.key(Geo.pointAlong(s.points, s.length / 2))
            return seen.insert(k).inserted ? k : nil
        }
    }

    /// Cached WiGLE cells for `network`'s area; fetches up to the daily budget
    /// of missing cells nearest `center` (stops on HTTP 429). Returns (cells, note for the user).
    func wigleCells(_ network: StreetNetwork, center: LatLon, client: WigleClient = WigleClient(),
                    name: String?, token: String?) async -> (cells: [String: WigleCell], note: String?) {
        let keys = Self.wigleKeys(network)
        var all = loadWigleCells()
        var note: String?
        let missing = keys.filter { all[$0] == nil }.sorted { a, b in
            Geo.distance(center, WigleGrid.center(a) ?? center) < Geo.distance(center, WigleGrid.center(b) ?? center)
        }
        if !missing.isEmpty {
            if let name, let token, !name.isEmpty, !token.isEmpty {
                for k in missing {
                    if wigleBudgetLeft() <= 0 { note = "WiGLE lookups for today are used up; the map fills in more tomorrow."; break }
                    guard let b = WigleGrid.bounds(k) else { continue }
                    let result = await client.searchArea(name: name, token: token, south: b.sw.lat, west: b.sw.lon,
                                                         north: b.ne.lat, east: b.ne.lon)
                    spend()
                    switch result {
                    case .success(let body):
                        let days = (body.results ?? []).compactMap { Self.parseDay($0.lastupdt ?? $0.lasttime) }.sorted()
                        let cell = WigleCell(key: k, total: body.totalResults ?? 0,
                                             medianLastSeenEpochDay: days.isEmpty ? nil : days[days.count / 2], fetchedAt: Date())
                        all[k] = cell
                        saveWigleCells(all)
                    case .failure(let e):
                        if e == .http(code: 429) { spend(all: true); note = "WiGLE's daily search limit was reached." }
                        else { note = e.friendlyMessage }
                    }
                    if case .failure = result { break }
                }
            } else {
                note = "Add your WiGLE API key in Settings to use WiGLE density."
            }
            let known = keys.filter { all[$0] != nil }.count
            if note == nil && known < keys.count { note = "WiGLE density known for \(known) of \(keys.count) areas." }
        }
        return (all.filter { keys.contains($0.key) }, note)
    }

    static func parseDay(_ s: String?) -> Int64? {
        guard let s, s.count >= 10 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: String(s.prefix(10))) else { return nil }
        return Int64(floor(d.timeIntervalSince1970 / 86_400))
    }
}

// MARK: - WiGLE network search (free tier; daily limits apply, HTTP 429 when used up)

struct WigleSearchResponse: Decodable {
    var success: Bool?
    var totalResults: Int?
    var results: [WigleSearchNetwork]?
}

struct WigleSearchNetwork: Decodable {
    var lastupdt: String?
    var lasttime: String?
}

extension WigleClient {
    static func searchURL(base: URL, south: Double, west: Double, north: Double, east: Double) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("api/v2/network/search"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "latrange1", value: OverpassQueries.fmt(south)),
            URLQueryItem(name: "latrange2", value: OverpassQueries.fmt(north)),
            URLQueryItem(name: "longrange1", value: OverpassQueries.fmt(west)),
            URLQueryItem(name: "longrange2", value: OverpassQueries.fmt(east)),
            URLQueryItem(name: "resultsPerPage", value: "100"),
        ]
        return c.url!
    }

    func searchArea(name: String, token: String, south: Double, west: Double, north: Double, east: Double) async
        -> Result<WigleSearchResponse, WigleError> {
        var req = URLRequest(url: Self.searchURL(base: baseURL, south: south, west: west, north: north, east: east))
        req.timeoutInterval = 30
        req.setValue(Self.basicAuth(name: name, token: token), forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { return .failure(.http(code: code)) }
            guard let body = try? JSONDecoder().decode(WigleSearchResponse.self, from: data) else { return .failure(.decoding) }
            return .success(body)
        } catch {
            return .failure(.network)
        }
    }
}
