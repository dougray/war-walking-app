import Foundation
import SwiftData

// Extension points for the later passes. Each has a do-nothing default so the
// core app runs without them; a later agent registers a real implementation in
// `Integrations` (see WarWalkerApp.init) without touching RunEngine.

// MARK: - Watch (watch pass)

/// The phone's link to the watch app. The watch pass implements this with
/// WatchConnectivity (+ HKWorkoutSession mirroring) and sets
/// `Integrations.watch`.
protocol WatchLink: AnyObject {
    /// Latest heart rate from the watch's workout, nil when none.
    var heartRate: Int? { get }
    /// Called by RunEngine every time the snapshot changes (about once per second during a run).
    func publish(_ snapshot: RunSnapshot)
    /// Set by RunEngine: the watch asked to start / stop the run.
    var onStartRequested: (() -> Void)? { get set }
    var onStopRequested: (() -> Void)? { get set }
}

final class NoWatchLink: WatchLink {
    var heartRate: Int? { nil }
    func publish(_ snapshot: RunSnapshot) {}
    var onStartRequested: (() -> Void)?
    var onStopRequested: (() -> Void)?
}

// MARK: - Routes & coverage (routes pass)

/// A planned route (Routes tab), sent to the scanner (`route` command) and the watch.
struct PlannedRoute: Equatable {
    var name: String
    /// [lat, lon] pairs.
    var points: Polyline
    var turns: [RouteTurn]
}

/// Street coverage ("fresh for me"). The routes pass implements this from the
/// OSM/Overpass street cache and past tracks, and sets `Integrations.coverage`.
protocol CoverageProvider: AnyObject {
    /// Share (0...1) of the run so far that was on streets new to you; nil if unknown.
    func freshFraction(track: [PhoneFix]) -> Double?
    /// Streets around `near` for the scanner's Map page (`streets` command); nil to skip.
    func streets(near: PhoneFix) -> (scanned: [Polyline], fresh: [Polyline])?
    /// The route the user picked to follow on the next run, if any.
    var activeRoute: PlannedRoute? { get }
    /// Called after a run is saved so coverage can be updated from its track.
    func runDidFinish(_ run: RunRecord)
    /// Next turn of the active route from `fix` and the distance to it (m); nil without a route.
    func nextTurn(at fix: PhoneFix) -> (turn: RouteTurn, distance: Double)?
    /// Loads streets around a point ahead of a run (has a do-nothing default).
    func prepareArea(near: LatLon)
}

extension CoverageProvider {
    /// Loads streets around `near` ahead of a run (the Run screen's map while idle). Default: nothing.
    func prepareArea(near: LatLon) {}
}

final class NoCoverage: CoverageProvider {
    func nextTurn(at fix: PhoneFix) -> (turn: RouteTurn, distance: Double)? { nil }
    func freshFraction(track: [PhoneFix]) -> Double? { nil }
    func streets(near: PhoneFix) -> (scanned: [Polyline], fresh: [Polyline])? { nil }
    var activeRoute: PlannedRoute? { nil }
    func runDidFinish(_ run: RunRecord) {}
}

// MARK: - Finished-run hooks (HealthKit workout + Strava pass)

/// Runs after a run is saved and before the WiGLE upload message is shown.
/// The workout pass adds an Apple Health workout hook (with route), the Strava
/// pass a GPX upload hook. Return a short sentence to append to the end-of-run
/// message, or nil.
protocol RunFinishHook {
    var name: String { get }
    @MainActor func runDidFinish(_ run: RunRecord, track: [TrackPoint], context: ModelContext) async -> String?
}

// MARK: - Registry

@MainActor
enum Integrations {
    static var watch: WatchLink = NoWatchLink()
    static var coverage: CoverageProvider = NoCoverage()
    static var finishHooks: [RunFinishHook] = []
}
