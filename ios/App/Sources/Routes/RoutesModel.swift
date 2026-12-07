import Foundation
import Observation
import SwiftData

/// Streets of one area or city with your coverage on them.
struct StreetsView {
    var network: StreetNetwork
    var coverage: [SegmentCoverage]
    var completion: Completion
    /// Changes whenever the network or coverage does (keys the map layer).
    var key: String

    var lines: [MapLine] {
        network.segments.enumerated().map { i, s in
            MapLine(points: s.points, kind: i < coverage.count && coverage[i].covered ? "scanned" : "fresh")
        }
    }

    var bbox: BBox? { BBox.of(network.nodes.values) }
}

/// State and actions for the Routes tab (Android's RoutesViewModel).
@MainActor
@Observable
final class RoutesModel {
    enum Target: String, CaseIterable, Identifiable { case distance, time; var id: String { rawValue } }

    var start: LatLon?
    var target: Target = .distance
    /// Distance target in km (the UI converts for miles).
    var targetKm = 5.0
    var targetMinutes = 45.0
    var mode: RouteMode = .freshForMe
    var showWigle = true
    var showCity = false

    private(set) var area: StreetsView?
    private(set) var route: LoopRoute?
    var wigle: [String: WigleCell] = [:]
    private(set) var cities: [OsmArea] = []
    private(set) var city: OsmArea?
    private(set) var cityView: StreetsView?
    private(set) var busy: String?
    var error: String?
    private(set) var note: String?
    private(set) var fitKey = "initial"

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored let repo: RoutesRepository
    @ObservationIgnored var context: ModelContext?

    /// Streets loaded around the start for the map (route planning loads a bigger circle).
    static let viewRadius = 1000.0

    init(repo: RoutesRepository = RoutesRepository()) {
        self.repo = repo
        wigle = repo.loadWigleCells()
    }

    var coverage: StreetCoverage? { Integrations.coverage as? StreetCoverage }
    var activeRoute: SavedRoute? { coverage?.savedRoute }

    var shown: StreetsView? { showCity ? cityView : area }

    var fitBox: BBox? {
        if showCity { return cityView?.bbox }
        if let r = route { return BBox.of(r.points) }
        return start.map { BBox.around($0, radius: 700) }
    }

    /// WiGLE density as heat points (cell centres, weighted by network count).
    var wigleHeat: [HeatPoint] {
        guard showWigle else { return [] }
        return wigle.values.compactMap { c in WigleGrid.center(c.key).map { HeatPoint(at: $0, weight: Double(c.total)) } }
    }

    var wigleMax: Double { Double(max(wigle.values.map(\.total).max() ?? 1, 1)) }

    /// Seconds per meter used for time targets: your average moving pace, else a brisk walk (9:00/km).
    func paceSecondsPerMeter(runs: [RunRecord]) -> Double {
        let dist = runs.reduce(0) { $0 + $1.distanceMeters }
        let secs = runs.reduce(0) { $0 + $1.movingSeconds }
        guard dist > 500, secs > 0 else { return 0.54 }
        return min(max(Double(secs) / dist, 0.15), 1.2)
    }

    func targetMeters(runs: [RunRecord]) -> Double {
        target == .distance ? targetKm * 1000 : targetMinutes * 60 / paceSecondsPerMeter(runs: runs)
    }

    // MARK: Actions

    func setStart(_ p: LatLon) {
        start = p
        route = nil
        error = nil
        loadArea()
    }

    /// One-tap "X-minute loop from here": fresh streets for me, time target, start at my location.
    func quickPick(_ pick: QuickPick, runs: [RunRecord]) {
        target = .time
        targetMinutes = Double(pick.minutes)
        mode = .freshForMe
        showCity = false
        if start == nil { useMyLocation() }
        guard start != nil else { return } // useMyLocation has said why
        findRoute(runs: runs)
    }

    func useMyLocation() {
        let loc = LocationTracker.shared
        if let l = loc.latest {
            setStart(LatLon(l.coordinate.latitude, l.coordinate.longitude))
        } else {
            loc.requestPermission()
            loc.refreshOnce()
            error = "Waiting for your location. Try again in a moment, or press and hold the map to pick a start."
        }
    }

    private func launch(_ label: String, _ body: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        task = Task { @MainActor in
            busy = label
            error = nil
            do { try await body() } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            busy = nil
        }
    }

    private func scannedTracks() -> [[TrackSample]] {
        guard let context else { return [] }
        return RoutesRepository.scannedTracks(context: context)
    }

    private func streetsView(_ network: StreetNetwork) async -> StreetsView {
        let container = context?.container
        let coverage = await Task.detached(priority: .userInitiated) { () -> [SegmentCoverage] in
            let tracks = container.map { RoutesRepository.scannedTracks(container: $0) } ?? []
            return Coverage.compute(network, tracks: tracks)
        }.value
        return StreetsView(network: network, coverage: coverage, completion: Coverage.completion(network, coverage),
                           key: "\(ObjectIdentifier(network).hashValue)-\(coverage.filter(\.covered).count)")
    }

    /// Streets and your coverage around the start (map context before planning).
    func loadArea() {
        guard let start else { return }
        launch("Loading OpenStreetMap streets...") { [self] in
            let network = try await repo.networkAround(start, radius: Self.viewRadius) { msg in
                Task { @MainActor in self.busy = msg }
            }
            busy = "Checking which streets you've scanned..."
            area = await streetsView(network)
            fitKey = "area-\(start.lat),\(start.lon)"
        }
    }

    /// Loads streets around the start, computes your coverage, and plans a loop.
    func findRoute(runs: [RunRecord]) {
        guard let start else { error = "Set a start point first."; return }
        let target = targetMeters(runs: runs)
        let mode = self.mode
        launch("Loading OpenStreetMap streets...") { [self] in
            let network = try await repo.networkAround(start, radius: target / 2 + 400) { msg in
                Task { @MainActor in self.busy = msg }
            }
            guard !network.segments.isEmpty else { throw OverpassError(message: "No walkable streets found here in OpenStreetMap.") }
            busy = "Checking which streets you've scanned..."
            let view = await streetsView(network)
            area = view
            var note: String?
            if mode != .freshForMe || showWigle {
                busy = "Looking up WiGLE density..."
                let r = await repo.wigleCells(network, center: start, name: WigleCredentials.apiName, token: WigleCredentials.apiToken)
                wigle.merge(r.cells) { _, new in new }
                if mode != .freshForMe { note = r.note }
            }
            busy = "Planning a \(String(format: "%.1f", target / 1000)) km loop..."
            let cells = wigle
            let today = Freshness.epochDay(Date())
            let found = await Task.detached(priority: .userInitiated) { () -> LoopRoute? in
                let fresh = Freshness.scores(network, coverage: view.coverage, mode: mode, wigle: cells, todayEpochDay: today)
                return RouteFinder(network: network, freshness: fresh).find(start: start, target: target,
                                                                            seed: UInt64.random(in: 0...UInt64.max))
            }.value
            guard let found else { throw OverpassError(message: "Couldn't build a loop from here. Try another start point or distance.") }
            route = found
            self.note = note
            fitKey = "route-\(found.points.count)-\(found.length)"
        }
    }

    /// Makes the planned route the one the next run follows (scanner map + watch turns).
    func useRoute(unit: DistanceUnit) {
        guard let r = route else { return }
        let name = "\(mode.label) \(RunFormat.distance(r.length, unit: unit, decimals: 1))"
        coverage?.setActiveRoute(SavedRoute(name: name, mode: mode, route: r))
    }

    func clearActiveRoute() { coverage?.setActiveRoute(nil) }
    func clearRoute() { route = nil }

    /// Shows the active route on the map again (e.g. after relaunch).
    func restoreActiveRouteIfNeeded() {
        guard route == nil, let saved = activeRoute, saved.points.count > 1 else { return }
        if start == nil { start = saved.points[0] }
        route = LoopRoute(edges: [], points: saved.points, length: saved.length, freshM: saved.freshFraction * saved.length,
                          turns: saved.turns, turnOffsets: saved.turnOffsets)
        fitKey = "restored-\(saved.createdAt.timeIntervalSince1970)"
    }

    /// Fetches WiGLE density for the loaded area (uses today's free-tier budget).
    func fillWigle() {
        guard let a = area, let start else { return }
        launch("Looking up WiGLE density...") { [self] in
            let r = await repo.wigleCells(a.network, center: start, name: WigleCredentials.apiName, token: WigleCredentials.apiToken)
            wigle.merge(r.cells) { _, new in new }
            note = r.note
        }
    }

    // MARK: City completion

    func findCitiesHere() {
        guard let p = start ?? LocationTracker.shared.latest.map({ LatLon($0.coordinate.latitude, $0.coordinate.longitude) }) else {
            error = "Set a start point (press and hold the map) to find your city."
            return
        }
        launch("Finding the city here...") { [self] in
            cities = try await repo.citiesAt(p)
            if cities.isEmpty { error = "No city boundary found here in OpenStreetMap." }
        }
    }

    func searchCities(_ name: String) {
        let q = name.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        launch("Searching OpenStreetMap for \"\(q)\"...") { [self] in
            cities = try await repo.citiesNamed(q)
            if cities.isEmpty { error = "No city called \"\(q)\" found." }
        }
    }

    func selectCity(_ c: OsmArea) {
        launch("Loading every street in \(c.name) (big cities take a minute)...") { [self] in
            let network = try await repo.cityNetwork(c)
            busy = "Checking which streets you've scanned..."
            cityView = await streetsView(network)
            city = c
            cities = []
            showCity = true
            fitKey = "city-\(c.areaId)"
        }
    }

    /// Coverage changed (a run finished): recompute what's on screen from cache.
    func refreshCoverage() {
        Task { @MainActor in
            if let a = area { area = await streetsView(a.network) }
            if let c = cityView { cityView = await streetsView(c.network) }
        }
    }

    // MARK: Demo (-WWDemoData screenshots)

    /// Plans a loop from a fixed downtown Austin start so the tab has something to show.
    func runDemo(runs: [RunRecord]) {
        guard start == nil else { return }
        start = DemoData.routesStart
        target = .distance
        targetKm = 1.5
        findRoute(runs: runs)
    }
}

/// Quick-pick buttons on the Routes card.
enum QuickPick: Int, CaseIterable, Identifiable {
    case short = 10, medium = 30, long = 60
    var id: Int { rawValue }
    var minutes: Int { rawValue }
    var label: String { "\(rawValue) min" }
}
