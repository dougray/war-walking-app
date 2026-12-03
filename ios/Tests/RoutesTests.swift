import XCTest
@testable import WarWalker

/// Ports Android's RoutesTest (same grid, same expectations) plus iOS-only
/// pieces: live % fresh, route following, the e-ink street lines, caching.
final class RoutesTests: XCTestCase {
    let lat0 = 30.27
    let lon0 = -97.74
    let step = 0.001 // ~111 m north-south, ~96 m east-west here

    /// n x n street grid: "Row r" ways run east-west, "Col c" ways run north-south.
    func grid(_ n: Int) -> [OsmWay] {
        func nodeId(_ r: Int, _ c: Int) -> Int64 { Int64(r * 100 + c) }
        func pos(_ r: Int, _ c: Int) -> LatLon { LatLon(lat0 + Double(r) * step, lon0 + Double(c) * step) }
        let rows = (0..<n).map { r in
            OsmWay(id: 1000 + Int64(r), nodeIds: (0..<n).map { nodeId(r, $0) }, geometry: (0..<n).map { pos(r, $0) },
                   tags: ["highway": "residential", "name": "Row \(r)"])
        }
        let cols = (0..<n).map { c in
            OsmWay(id: 2000 + Int64(c), nodeIds: (0..<n).map { nodeId($0, c) }, geometry: (0..<n).map { pos($0, c) },
                   tags: ["highway": "residential", "name": "Col \(c)"])
        }
        return rows + cols
    }

    /// Densified to a point every ~5 m, 1 s apart.
    func walk(_ pts: LatLon..., startMs: Int64 = 0) -> [TrackSample] {
        var out: [TrackSample] = []
        var t = startMs
        for i in 1..<pts.count {
            let d = Geo.distance(pts[i - 1], pts[i])
            let n = max(1, Int(d / 5))
            for k in 0..<n {
                let f = Double(k) / Double(n)
                out.append(TrackSample(lat: pts[i - 1].lat + (pts[i].lat - pts[i - 1].lat) * f,
                                       lon: pts[i - 1].lon + (pts[i].lon - pts[i - 1].lon) * f, timeMs: t))
                t += 1000
            }
        }
        out.append(TrackSample(lat: pts[pts.count - 1].lat, lon: pts[pts.count - 1].lon, timeMs: t))
        return out
    }

    // MARK: Ported from Android

    func testParsesOverpassWaysAndAreas() throws {
        let json = """
        {"version":0.6,"elements":[
          {"type":"way","id":42,"bounds":{},"nodes":[1,2,3],"geometry":[{"lat":30.0,"lon":-97.0},{"lat":30.001,"lon":-97.0},{"lat":30.002,"lon":-97.0}],"tags":{"highway":"residential","name":"Elm St"}},
          {"type":"way","id":43,"nodes":[3,4],"geometry":[{"lat":30.002,"lon":-97.0},null]},
          {"type":"node","id":9,"lat":1.0,"lon":2.0}
        ]}
        """
        let ways = try OverpassParser.parseWays(Data(json.utf8))
        XCTAssertEqual(ways.count, 1)
        XCTAssertEqual(ways[0].displayName, "Elm St")
        XCTAssertEqual(ways[0].nodeIds, [1, 2, 3])

        let areas = try OverpassParser.parseAreas(Data("""
        {"elements":[
          {"type":"area","id":3600001111,"tags":{"name":"Travis County","admin_level":"6"}},
          {"type":"area","id":3600113314,"tags":{"name":"Austin","admin_level":"8","boundary":"administrative"}}]}
        """.utf8))
        XCTAssertEqual(areas.map(\.name), ["Austin", "Travis County"])
        XCTAssertEqual(areas[0].areaId, 3_600_113_314)
        XCTAssertThrowsError(try OverpassParser.parseWays(Data("<html>busy</html>".utf8)))
    }

    func testQueriesAreWellFormed() {
        let q = OverpassQueries.walkableWays(BBox(south: 30.0, west: -97.8, north: 30.1, east: -97.7))
        XCTAssertTrue(q.hasPrefix("[out:json]"))
        XCTAssertTrue(q.contains("(30.000000,-97.800000,30.100000,-97.700000)"))
        XCTAssertTrue(q.hasSuffix("out geom;"))
        XCTAssertTrue(OverpassQueries.walkableWaysInArea(3_600_113_314).contains("area(id:3600113314)"))
        XCTAssertTrue(OverpassQueries.areasAt(LatLon(30.27, -97.74)).contains("is_in(30.270000,-97.740000)"))
        XCTAssertFalse(OverpassQueries.areasNamed("Aus\"tin);").contains("\";"))
    }

    func testNetworkSplitsWaysAtJunctions() {
        let net = StreetNetwork.build(grid(3))
        // 3 rows + 3 cols, each split into 2 blocks.
        XCTAssertEqual(net.segments.count, 12)
        XCTAssertEqual(net.nodes.count, 9)
        XCTAssertEqual(net.edgesFrom(101).count, 4) // centre node
        XCTAssertEqual(net.edgesFrom(0).count, 2)   // corner
    }

    func testCoverageNeedsMostOfTheSegmentWithin25m() {
        let net = StreetNetwork.build(grid(3))
        // Walk the whole of Row 0 (two blocks), 10 m off the centreline.
        let off = 10.0 / Geo.metersPerDegLat
        let cov = Coverage.compute(net, tracks: [walk(LatLon(lat0 + off, lon0), LatLon(lat0 + off, lon0 + 2 * step))])
        let coveredNames = Set(net.segments.enumerated().filter { cov[$0.offset].covered }.map(\.element.name))
        XCTAssertEqual(coveredNames, ["Row 0"])

        // 40 m off the street: not covered.
        let far = 40.0 / Geo.metersPerDegLat
        let cov2 = Coverage.compute(net, tracks: [walk(LatLon(lat0 - far, lon0), LatLon(lat0 - far, lon0 + 2 * step))])
        XCTAssertTrue(cov2.allSatisfy { !$0.covered })

        // Only ~10% of one block (+25 m radius ~ 36%): not covered (needs more than half).
        let cov3 = Coverage.compute(net, tracks: [walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + step * 0.1))])
        XCTAssertTrue(cov3.allSatisfy { !$0.covered })
        XCTAssertTrue(cov3.contains { $0.fraction > 0.2 })
    }

    func testCityCompletionIsLengthWeighted() {
        let net = StreetNetwork.build(grid(3))
        let c = Coverage.completion(net, Coverage.compute(net, tracks: [walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))]))
        XCTAssertEqual(c.coveredSegments, 2)
        XCTAssertEqual(c.totalSegments, 12)
        // Rows are ~96 m blocks, cols ~111 m: two row blocks of the total.
        let rowBlock = Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
        XCTAssertEqual(c.fraction, 2 * rowBlock / net.totalLength, accuracy: 0.01)
    }

    func testFreshnessModes() {
        let net = StreetNetwork.build(grid(3))
        let cov = Coverage.compute(net, tracks: [walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))])
        let mine = Freshness.scores(net, coverage: cov, mode: .freshForMe)
        for (i, s) in net.segments.enumerated() { XCTAssertEqual(mine[i], s.name == "Row 0" ? 0 : 1) }

        let dense = WigleCell(key: WigleGrid.key(LatLon(lat0 + 0.0005, lon0 + 0.0005)), total: 500, medianLastSeenEpochDay: 20_000)
        let everyone = Freshness.scores(net, coverage: cov, mode: .freshForEveryone, wigle: [dense.key: dense])
        XCTAssertTrue(everyone.allSatisfy { (0...1).contains($0) })
        XCTAssertTrue(everyone.contains(0)) // in the densest cell
        let stale = Freshness.scores(net, coverage: cov, mode: .stale, wigle: [dense.key: dense], todayEpochDay: 20_000 + 730)
        XCTAssertTrue(stale.contains(1))
    }

    func testRouteFinderBuildsALoopNearTheTarget() throws {
        let net = StreetNetwork.build(grid(8))
        let start = LatLon(lat0 + 3 * step, lon0 + 3 * step)
        let route = try XCTUnwrap(RouteFinder(network: net, freshness: Array(repeating: 1, count: net.segments.count))
            .find(start: start, target: 2_000, seed: 1))
        XCTAssertTrue((1_500...2_500).contains(route.length), "length \(route.length)")
        XCTAssertLessThan(Geo.distance(route.points[0], route.points[route.points.count - 1]), 1)
        XCTAssertEqual(route.turns.last?.dir, "arrive")
        // Consecutive edges connect.
        for i in 1..<route.edges.count { XCTAssertEqual(route.edges[i - 1].to, net.fromNode(of: route.edges[i])) }
        XCTAssertGreaterThan(route.freshFraction, 0.6)
        // Turn offsets line up with the geometry and end at the full length.
        XCTAssertEqual(route.turnOffsets.count, route.turns.count)
        XCTAssertEqual(route.turnOffsets.last!, route.length, accuracy: 0.5)
        XCTAssertEqual(Geo.length(route.points), route.length, accuracy: 1)
    }

    func testRouteFinderPrefersFreshStreets() throws {
        let net = StreetNetwork.build(grid(8))
        // Everything west of column 3.5 already scanned.
        let fresh = net.segments.map { s -> Double in
            Geo.pointAlong(s.points, s.length / 2).lon < lon0 + 3.5 * step ? 0 : 1
        }
        let start = LatLon(lat0 + 3 * step, lon0 + 3.5 * step)
        let route = try XCTUnwrap(RouteFinder(network: net, freshness: fresh).find(start: start, target: 2_000, seed: 7))
        XCTAssertGreaterThan(route.freshFraction, 0.6, "fresh \(route.freshFraction)")
        let allFresh = try XCTUnwrap(RouteFinder(network: net, freshness: Array(repeating: 1, count: net.segments.count))
            .find(start: start, target: 2_000, seed: 7))
        XCTAssertGreaterThan(allFresh.length, 0)
    }

    func testTurnDirections() {
        XCTAssertEqual(TurnList.direction(5), "straight")
        XCTAssertEqual(TurnList.direction(30), "slight-right")
        XCTAssertEqual(TurnList.direction(90), "right")
        XCTAssertEqual(TurnList.direction(-90), "left")
        XCTAssertEqual(TurnList.direction(-150), "sharp-left")
        XCTAssertEqual(TurnList.direction(178), "u-turn")
    }

    func testTurnListForAnLShapedRoute() throws {
        let net = StreetNetwork.build(grid(3))
        // Go east along Row 0 then north up Col 2: a left turn onto Col 2.
        let east1 = try XCTUnwrap(net.edgesFrom(0).first { $0.to == 1 })
        let east2 = try XCTUnwrap(net.edgesFrom(1).first { $0.to == 2 })
        let north = try XCTUnwrap(net.edgesFrom(2).first { $0.to == 102 })
        let turns = TurnList.build(net, edges: [east1, east2, north])
        XCTAssertEqual(turns.map(\.turn.dir), ["left", "arrive"])
        XCTAssertEqual(turns[0].turn.street, "Col 2")
        XCTAssertEqual(TurnList.describe(turns[0].turn), "Turn left onto Col 2")
        // The left turn comes after the two Row 0 blocks.
        let rowBlock = Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
        XCTAssertEqual(turns[0].offset, 2 * rowBlock, accuracy: 1)
    }

    // MARK: iOS-specific

    func testOneWayFootIsNotWalkedBackwards() {
        let way = OsmWay(id: 1, nodeIds: [1, 2], geometry: [LatLon(30, -97), LatLon(30.001, -97)],
                         tags: ["highway": "footway", "oneway:foot": "yes"])
        let net = StreetNetwork.build([way])
        XCTAssertEqual(net.edgesFrom(1).count, 1)
        XCTAssertTrue(net.edgesFrom(2).isEmpty)
        XCTAssertEqual(net.segments[0].name, "path")
    }

    func testDijkstraAndNearestNode() {
        let net = StreetNetwork.build(grid(3))
        XCTAssertEqual(net.nearestNode(LatLon(lat0 + 0.0001, lon0 + 0.0001)), 0)
        let (dist, prev) = net.dijkstra(from: 0)
        let expected = 2 * Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
            + 2 * Geo.distance(LatLon(lat0, lon0), LatLon(lat0 + step, lon0))
        XCTAssertEqual(dist[202]!, expected, accuracy: 1)
        XCTAssertNotNil(prev[202])
    }

    func testFreshTallyCountsDistanceOnUnscannedStreets() {
        let net = StreetNetwork.build(grid(3))
        // Row 0 scanned before this run.
        let before = Coverage.compute(net, tracks: [walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))])
        let index = SegmentIndex(network: net)
        var tally = FreshTally()
        // This run: along Row 0 (old), then up Col 2 (new), equal-ish lengths.
        for s in walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step), LatLon(lat0 + 2 * step, lon0 + 2 * step)) {
            tally.add(LatLon(s.lat, s.lon), index: index, coveredBefore: before)
        }
        let fresh = 2 * Geo.distance(LatLon(lat0, lon0), LatLon(lat0 + step, lon0))
        let old = 2 * Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
        XCTAssertEqual(tally.fraction!, fresh / (fresh + old), accuracy: 0.05)

        // A GPS jump isn't distance; a few metres isn't enough to say anything.
        var t2 = FreshTally()
        t2.add(LatLon(lat0, lon0), index: index, coveredBefore: before)
        t2.add(LatLon(lat0 + 0.01, lon0), index: index, coveredBefore: before)
        XCTAssertNil(t2.fraction)
    }

    func testSegmentIndexFindsStreetWithin25m() {
        let net = StreetNetwork.build(grid(3))
        let index = SegmentIndex(network: net)
        let off = 10.0 / Geo.metersPerDegLat
        let s = index.nearest(LatLon(lat0 + off, lon0 + step / 2))
        XCTAssertEqual(s.map { net.segments[$0].name }, "Row 0")
        XCTAssertNil(index.nearest(LatLon(lat0 + 40 / Geo.metersPerDegLat, lon0 + step / 2)))
    }

    func testRouteFollowerAdvancesTurnsAsPassed() throws {
        let net = StreetNetwork.build(grid(3))
        let edges = [net.edgesFrom(0).first { $0.to == 1 }!, net.edgesFrom(1).first { $0.to == 2 }!,
                     net.edgesFrom(2).first { $0.to == 102 }!, net.edgesFrom(102).first { $0.to == 101 }!]
        let route = RouteFinder(network: net, freshness: Array(repeating: 1, count: net.segments.count)).assemble(edges)
        XCTAssertEqual(route.turns.map(\.dir), ["left", "left", "arrive"])
        var f = RouteFollower(points: route.points, turns: route.turns, turnOffsets: route.turnOffsets)

        let first = try XCTUnwrap(f.update(LatLon(lat0, lon0 + 0.2 * step)))
        XCTAssertEqual(first.turn.street, "Col 2")
        let rowBlock = Geo.distance(LatLon(lat0, lon0), LatLon(lat0, lon0 + step))
        XCTAssertEqual(first.distance, 1.8 * rowBlock, accuracy: 3)

        // Past the corner, heading north up Col 2: next is the turn onto Row 1.
        let second = try XCTUnwrap(f.update(LatLon(lat0 + 0.5 * step, lon0 + 2 * step)))
        XCTAssertEqual(second.turn.street, "Row 1")
        // Progress never goes backwards: a fix back at the start doesn't revive turn 1.
        XCTAssertEqual(f.update(LatLon(lat0, lon0))?.turn.street, "Row 1")
        // Standing on the last corner: arrive is next.
        XCTAssertEqual(f.update(LatLon(lat0 + step, lon0 + 2 * step))?.turn.dir, "arrive")
    }

    func testRouteFollowerRecoversOffsetsFromGeometry() {
        let net = StreetNetwork.build(grid(3))
        let edges = [net.edgesFrom(0).first { $0.to == 1 }!, net.edgesFrom(1).first { $0.to == 2 }!,
                     net.edgesFrom(2).first { $0.to == 102 }!]
        let route = RouteFinder(network: net, freshness: Array(repeating: 1, count: net.segments.count)).assemble(edges)
        let recovered = RouteFollower.offsets(of: route.turns, on: route.points)
        for (a, b) in zip(recovered, route.turnOffsets) { XCTAssertEqual(a, b, accuracy: 0.5) }
    }

    func testStreetLinesForTheEinkMap() {
        let net = StreetNetwork.build(grid(3))
        let cov = Coverage.compute(net, tracks: [walk(LatLon(lat0, lon0), LatLon(lat0, lon0 + 2 * step))])
        let lines = StreetCoverage.streetLines(network: net, coverage: cov, near: LatLon(lat0, lon0))
        XCTAssertEqual(lines.scanned.count, 2)
        XCTAssertEqual(lines.fresh.count, 10)
        XCTAssertTrue((lines.scanned + lines.fresh).allSatisfy { $0.count <= 6 && $0.allSatisfy { $0.count == 2 } })
        let none = StreetCoverage.streetLines(network: net, coverage: cov, near: LatLon(lat0 + 1, lon0))
        XCTAssertTrue(none.scanned.isEmpty && none.fresh.isEmpty)
    }

    func testSavedRouteThinsForScannerAndRoundTrips() throws {
        let pts = (0..<1000).map { LatLon(lat0 + Double($0) * 0.00001, lon0) }
        let loop = LoopRoute(edges: [], points: pts, length: Geo.length(pts), freshM: 50,
                             turns: [RouteTurn(lat: pts.last!.lat, lon: pts.last!.lon, dir: "arrive", street: "start")],
                             turnOffsets: [Geo.length(pts)])
        let saved = SavedRoute(name: "Fresh for me 1.1 km", mode: .freshForMe, route: loop)
        let planned = saved.planned
        XCTAssertEqual(planned.points.count, 400)
        XCTAssertEqual(planned.points.first!, pts.first!.pair)
        XCTAssertEqual(planned.points.last!, pts.last!.pair)
        let back = try JSONDecoder().decode(SavedRoute.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back, saved)
    }

    func testStreetCoverageActiveRoutePersists() throws {
        let suite = "ww-routes-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try WarWalkerSchema.makeContainer(inMemory: true)
        let pts = [LatLon(lat0, lon0), LatLon(lat0, lon0 + step)]
        let loop = LoopRoute(edges: [], points: pts, length: Geo.length(pts), freshM: 0,
                             turns: [RouteTurn(lat: lat0, lon: lon0 + step, dir: "arrive", street: "start")],
                             turnOffsets: [Geo.length(pts)])
        let a = StreetCoverage(container: container, defaults: defaults)
        XCTAssertNil(a.activeRoute)
        a.setActiveRoute(SavedRoute(name: "Test", mode: .stale, route: loop))
        let b = StreetCoverage(container: container, defaults: defaults)
        XCTAssertEqual(b.activeRoute?.name, "Test")
        XCTAssertEqual(b.activeRoute?.turns.count, 1)
        let fix = PhoneFix(timestamp: Date(), lat: lat0, lon: lon0, alt: 0, accuracy: 5)
        XCTAssertEqual(b.nextTurn(at: fix)?.turn.dir, "arrive")
        b.setActiveRoute(nil)
        XCTAssertNil(StreetCoverage(container: container, defaults: defaults).activeRoute)
    }

    func testDiskCacheHonoursThirtyDays() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ww-osm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = OSMDiskCache(directory: dir)
        XCTAssertNil(cache.fresh("tile_1_2.json"))
        cache.store(Data("{}".utf8), as: "tile_1_2.json")
        XCTAssertEqual(cache.fresh("tile_1_2.json"), Data("{}".utf8))
        XCTAssertNil(cache.fresh("tile_1_2.json", now: Date().addingTimeInterval(31 * 24 * 3600)))
    }

    func testTilesAroundAPoint() {
        // A small circle inside one tile, and one that straddles a tile edge.
        XCTAssertEqual(RoutesRepository.tiles(around: LatLon(30.275, -97.725), radius: 500).count, 1)
        XCTAssertEqual(RoutesRepository.tiles(around: LatLon(30.275, -97.7501), radius: 500).count, 2)
        // The demo start + demo loop stays in one tile (one download for screenshots).
        XCTAssertEqual(RoutesRepository.tiles(around: DemoData.routesStart, radius: 1500 / 2 + 400).count, 1)
        XCTAssertEqual(RoutesRepository.tiles(around: DemoData.routesStart, radius: RoutesModel.viewRadius).count, 1)
    }

    func testWigleGridAndDayParsing() throws {
        let k = WigleGrid.key(LatLon(30.2672, -97.7431))
        let b = try XCTUnwrap(WigleGrid.bounds(k))
        XCTAssertTrue(b.sw.lat <= 30.2672 && 30.2672 < b.ne.lat && b.sw.lon <= -97.7431 && -97.7431 < b.ne.lon)
        XCTAssertEqual(b.ne.lat - b.sw.lat, WigleGrid.cellDeg, accuracy: 1e-12)
        XCTAssertEqual(RoutesRepository.parseDay("1970-01-11T00:00:00.000Z"), 10)
        XCTAssertNil(RoutesRepository.parseDay("2026"))
        let url = WigleClient.searchURL(base: URL(string: "https://api.wigle.net/")!, south: 30, west: -97.1, north: 30.1, east: -97)
        XCTAssertEqual(url.path, "/api/v2/network/search")
        XCTAssertTrue(url.query!.contains("latrange1=30.000000"))
        XCTAssertTrue(url.query!.contains("longrange2=-97.000000"))
    }

    func testWigleBudgetResetsDaily() throws {
        let suite = "ww-budget-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = RoutesRepository(defaults: defaults)
        XCTAssertEqual(repo.wigleBudgetLeft(), 25)
        defaults.set(25, forKey: "routes.wigleUsed")
        XCTAssertEqual(repo.wigleBudgetLeft(), 0)
        XCTAssertEqual(repo.wigleBudgetLeft(today: Date().addingTimeInterval(86_400)), 25)
    }

    func testWigleWithoutKeyNeverCallsTheNetwork() async {
        let net = StreetNetwork.build(grid(3))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ww-wigle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = RoutesRepository(cache: OSMDiskCache(directory: dir))
        let r = await repo.wigleCells(net, center: LatLon(lat0, lon0), name: nil, token: nil)
        XCTAssertTrue(r.cells.isEmpty)
        XCTAssertEqual(r.note, "Add your WiGLE API key in Settings to use WiGLE density.")
    }

    func testOverpassRequestIdentifiesTheApp() throws {
        let req = OverpassClient.request(endpoint: URL(string: "https://overpass-api.de/api/interpreter")!,
                                         ql: "[out:json];way[\"name\"~\"^A&B$\"];out;")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertTrue(req.value(forHTTPHeaderField: "User-Agent")!.hasPrefix("WarWalker-iOS/"))
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.hasPrefix("data="))
        XCTAssertFalse(body.dropFirst(5).contains("&"), "the query's & must be encoded")
        XCTAssertEqual(body.dropFirst(5).removingPercentEncoding, "[out:json];way[\"name\"~\"^A&B$\"];out;")
    }

    func testDemoWigleCellsAndStreetRuns() {
        let cells = DemoData.wigleCells(around: DemoData.routesStart)
        XCTAssertEqual(cells.count, 121)
        XCTAssertTrue(DemoData.streetRuns.allSatisfy { $0.path.count > 1 })
    }

    // MARK: Live (opt-in): one small Overpass request

    /// Run with TEST_RUNNER_WW_LIVE_OVERPASS=1. One keyless request for a ~600 m box in downtown Austin.
    func testLiveOverpassSmallAustinArea() async throws {
        guard ProcessInfo.processInfo.environment["WW_LIVE_OVERPASS"] == "1" else {
            throw XCTSkip("Live Overpass test is opt-in (TEST_RUNNER_WW_LIVE_OVERPASS=1)")
        }
        let box = BBox.around(LatLon(30.2685, -97.7410), radius: 300)
        let data = try await OverpassClient.shared.query(OverpassQueries.walkableWays(box))
        let ways = try OverpassParser.parseWays(data)
        let net = StreetNetwork.build(ways)
        print("LIVE-OVERPASS bytes=\(data.count) ways=\(ways.count) segments=\(net.segments.count) nodes=\(net.nodes.count) km=\(String(format: "%.2f", net.totalLength / 1000))")
        let named = Dictionary(grouping: ways.filter { $0.tags["name"] != nil }, by: { $0.tags["name"]! })
        for (name, list) in named.sorted(by: { $0.key < $1.key }) {
            let pts = list.flatMap(\.geometry)
            let b = BBox.of(pts)!
            print(String(format: "LIVE-STREET %@ ways=%d lat %.6f..%.6f lon %.6f..%.6f", name, list.count, b.south, b.north, b.west, b.east))
        }
        XCTAssertGreaterThan(ways.count, 20)
        XCTAssertGreaterThan(net.segments.count, 20)
        let route = RouteFinder(network: net, freshness: Array(repeating: 1, count: net.segments.count))
            .find(start: box.center, target: 1_000, seed: 3)
        XCTAssertNotNil(route)
        print("LIVE-ROUTE \(Int(route?.length ?? 0)) m, \(route?.turns.count ?? 0) turns: " +
              (route?.turns.prefix(4).map { TurnList.describe($0) }.joined(separator: "; ") ?? ""))
    }
}
