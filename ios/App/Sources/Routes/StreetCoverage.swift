import Foundation
import SwiftData

extension Notification.Name {
    /// Posted on the main queue when coverage changed (a run finished) or the active route changed.
    static let wwCoverageChanged = Notification.Name("WarWalkerCoverageChanged")
}

/// A route the user picked on the Routes tab, kept across launches.
struct SavedRoute: Codable, Equatable, Sendable {
    var name: String
    var mode: RouteMode
    var points: [LatLon]
    var turns: [RouteTurn]
    var turnOffsets: [Double]
    var length: Double
    var freshFraction: Double
    var createdAt: Date

    init(name: String, mode: RouteMode, route: LoopRoute, createdAt: Date = Date()) {
        self.name = name
        self.mode = mode
        points = route.points
        turns = route.turns
        turnOffsets = route.turnOffsets
        length = route.length
        freshFraction = route.freshFraction
        self.createdAt = createdAt
    }

    /// What goes to the scanner (`route` command) and the watch: at most 400 points, like Android.
    var planned: PlannedRoute {
        PlannedRoute(name: name, points: Geo.thin(points, max: 400).map(\.pair), turns: turns)
    }
}

/// The routes pass's `CoverageProvider`: street coverage from the OSM street
/// cache (Overpass) and every past run's track. During a run it loads the
/// streets around you once (from the 30-day cache when it can), then keeps
/// `% fresh` and the next turn of the active route up to date.
final class StreetCoverage: CoverageProvider {
    let container: ModelContainer
    let repo: RoutesRepository
    private let defaults: UserDefaults
    static let routeKey = "routes.activeRoute"

    /// Streets loaded around the run, with coverage from runs before this one.
    private struct Area {
        var center: LatLon
        var network: StreetNetwork
        var coverage: [SegmentCoverage]
        var index: SegmentIndex
    }

    private let lock = NSLock()
    private var area: Area?
    private var loadingArea = false
    private var lastLoadAttempt: Date?
    private var tally = FreshTally()
    private var processed = 0
    private var runKey: Date?
    private var follower: RouteFollower?
    private(set) var savedRoute: SavedRoute?

    /// Streets around a run: radius loaded and how far you can go before reloading.
    static let areaRadius = 1500.0
    static let reloadDistance = 1100.0

    init(container: ModelContainer, repo: RoutesRepository = RoutesRepository(), defaults: UserDefaults = .standard) {
        self.container = container
        self.repo = repo
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.routeKey) { savedRoute = try? JSONDecoder().decode(SavedRoute.self, from: d) }
        follower = savedRoute.map { RouteFollower(points: $0.points, turns: $0.turns, turnOffsets: $0.turnOffsets) }
    }

    // MARK: Active route

    var activeRoute: PlannedRoute? { lock.withLock { savedRoute?.planned } }

    func setActiveRoute(_ route: SavedRoute?) {
        lock.withLock {
            savedRoute = route
            follower = route.map { RouteFollower(points: $0.points, turns: $0.turns, turnOffsets: $0.turnOffsets) }
        }
        if let route, let d = try? JSONEncoder().encode(route) { defaults.set(d, forKey: Self.routeKey) }
        else { defaults.removeObject(forKey: Self.routeKey) }
        NotificationCenter.default.post(name: .wwCoverageChanged, object: nil)
    }

    // MARK: CoverageProvider

    func freshFraction(track: [PhoneFix]) -> Double? {
        guard let first = track.first else { return nil }
        lock.lock()
        if runKey != first.timestamp {
            // A new run: start counting again and follow the route from its start.
            runKey = first.timestamp
            tally = FreshTally()
            processed = 0
            follower = savedRoute.map { RouteFollower(points: $0.points, turns: $0.turns, turnOffsets: $0.turnOffsets) }
        }
        let current = area
        lock.unlock()
        let lastFix = LatLon(track[track.count - 1].lat, track[track.count - 1].lon)
        if current == nil || Geo.distance(current!.center, lastFix) > Self.reloadDistance { loadArea(around: lastFix) }
        guard let a = current else { return nil }
        return lock.withLock {
            if processed < track.count {
                for f in track[processed...] {
                    tally.add(LatLon(f.lat, f.lon), index: a.index, coveredBefore: a.coverage)
                }
                processed = track.count
            }
            return tally.fraction
        }
    }

    func nextTurn(at fix: PhoneFix) -> (turn: RouteTurn, distance: Double)? {
        lock.withLock { follower?.update(LatLon(fix.lat, fix.lon)) }
    }

    func prepareArea(near p: LatLon) {
        let current = lock.withLock { area }
        if current == nil || Geo.distance(current!.center, p) > Self.reloadDistance { loadArea(around: p) }
    }

    func streets(near fix: PhoneFix) -> (scanned: [Polyline], fresh: [Polyline])? {
        guard let a = lock.withLock({ area }) else { return nil }
        return Self.streetLines(network: a.network, coverage: a.coverage, near: LatLon(fix.lat, fix.lon))
    }

    /// Nearby streets split scanned / fresh, nearest first, each thinned to 6 points,
    /// at most 250 of each (Android's rule). RunEngine then fits them into one
    /// `streets` message under the line budget (StreetsBudget).
    static func streetLines(network: StreetNetwork, coverage: [SegmentCoverage], near p: LatLon,
                            radius: Double = 700) -> (scanned: [Polyline], fresh: [Polyline]) {
        var scanned: [(Double, Polyline)] = [], fresh: [(Double, Polyline)] = []
        for (i, s) in network.segments.enumerated() {
            let d = s.points.reduce(Double.infinity) { min($0, Geo.distance(p, $1)) }
            guard d < radius else { continue }
            let line = Geo.thin(s.points, max: 6).map(\.pair)
            if i < coverage.count && coverage[i].covered { scanned.append((d, line)) } else { fresh.append((d, line)) }
        }
        func nearest(_ l: [(Double, Polyline)]) -> [Polyline] {
            l.sorted { $0.0 < $1.0 }.prefix(250).map(\.1)
        }
        return (nearest(scanned), nearest(fresh))
    }

    func runDidFinish(_ run: RunRecord) {
        let fraction = lock.withLock { () -> Double? in
            let f = tally.fraction
            runKey = nil
            return f
        }
        if let fraction, run.freshFraction == nil {
            run.freshFraction = fraction
            try? run.modelContext?.save()
        }
        // The new track changes coverage: recompute the loaded area in the background.
        if let a = lock.withLock({ area }) { loadArea(around: a.center, force: true) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: .wwCoverageChanged, object: nil) }
    }

    // MARK: Loading

    private func loadArea(around p: LatLon, force: Bool = false) {
        let go = lock.withLock { () -> Bool in
            if loadingArea { return false }
            // Offline or Overpass busy: try again in a minute, not every second.
            if !force, let t = lastLoadAttempt, Date().timeIntervalSince(t) < 60 { return false }
            loadingArea = true
            lastLoadAttempt = Date()
            return true
        }
        guard go else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let container = self.container
            let repo = self.repo
            let result = await Task.detached(priority: .utility) { () -> Area? in
                let tracks = RoutesRepository.scannedTracks(container: container)
                guard let network = try? await repo.networkAround(p, radius: Self.areaRadius),
                      !network.segments.isEmpty else { return nil }
                let coverage = Coverage.compute(network, tracks: tracks)
                return Area(center: p, network: network, coverage: coverage, index: SegmentIndex(network: network))
            }.value
            self.lock.withLock {
                if let result { self.area = result }
                self.loadingArea = false
            }
        }
    }
}
