import Foundation
import HealthKit
import Observation
import SwiftData

/// Heart rate for a run window, read-only from Apple Health (from the watch's
/// workout or any strap that writes to Health). Access is asked for with
/// StepVerifier's request (one Health sheet for the whole app).
enum TrainingHeartRate {
    private static let store = HKHealthStore()
    static var type: HKQuantityType { HKQuantityType(.heartRate) }

    static func requestAccess() async {
        await StepVerifier.shared.requestAuthorization(extraRead: [type])
    }

    static func samples(from start: Date, to end: Date) async -> [HrSample] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [sort]) { _, results, _ in
                let unit = HKUnit.count().unitDivided(by: .minute())
                let out = (results as? [HKQuantitySample] ?? []).map {
                    HrSample(timeMs: Int64($0.startDate.timeIntervalSince1970 * 1000),
                             bpm: Int($0.quantity.doubleValue(for: unit).rounded()))
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }
}

/// One run, analysed.
struct RunAnalysis: Identifiable {
    var id: UUID
    var title: String
    var start: Date
    var distance: Double
    var movingSeconds: Double
    var splitsKm: [Split]
    var splitsMi: [Split]
    var hrZones: [Double]?
    var avgHr: Int?
    var load: Double
    var loadFromHr: Bool
}

struct BestEffort: Identifiable {
    var label: String
    var seconds: Double?
    var runId: UUID?
    var start: Date?
    var id: String { label }
}

struct TrainingResult {
    var runs: [RunAnalysis] = []
    var fitness: [FitnessDay] = []
    var weeks: [WeekVolume] = []
    var bests: [BestEffort] = []
    var segments: [PersonalSegment] = []
    var heat: [HeatCell] = []
}

/// Everything is computed on this phone from the runs in SwiftData (Android's TrainingViewModel).
@MainActor
@Observable
final class TrainingModel {
    private(set) var loading = true
    private(set) var result = TrainingResult()
    var selectedId: UUID?
    var profile = HrProfile.load() {
        didSet { profile.save() }
    }

    var selected: RunAnalysis? { result.runs.first { $0.id == selectedId } ?? result.runs.first }
    var hasRuns: Bool { !result.runs.isEmpty }

    /// Plain copy of one run's data, so analysis can run off the main thread.
    struct Input: Sendable {
        var id: UUID
        var title: String
        var start: Date
        var distance: Double
        var movingSeconds: Double
        var points: [TrainingPoint]
        var hr: [HrSample]
    }

    func load(runs: [RunRecord], demo: Bool) async {
        loading = true
        var inputs: [Input] = []
        for run in runs.prefix(200) {
            let pts = run.track.sorted { $0.timestamp < $1.timestamp }.map {
                TrainingPoint(timeMs: Int64($0.timestamp.timeIntervalSince1970 * 1000), lat: $0.lat, lon: $0.lon,
                              alt: $0.alt == 0 ? nil : $0.alt)
            }
            guard pts.count >= 2 else { continue }
            inputs.append(Input(id: run.id, title: run.displayTitle, start: run.startTime, distance: run.distanceMeters,
                                movingSeconds: Double(run.movingSeconds), points: pts, hr: []))
        }
        // Heart rate for the most recent runs (Health queries are cheap, but not free).
        for i in inputs.indices.prefix(60) {
            let input = inputs[i]
            let end = Date(timeIntervalSince1970: Double(input.points[input.points.count - 1].timeMs) / 1000)
            inputs[i].hr = demo ? DemoData.heartRate(for: input.points) : await TrainingHeartRate.samples(from: input.start, to: end)
        }
        let profile = self.profile
        result = await Task.detached(priority: .userInitiated) { Self.analyze(inputs, profile: profile) }.value
        loading = false
    }

    nonisolated static func analyze(_ inputs: [Input], profile: HrProfile, now: Date = Date(),
                                    calendar: Calendar = .current) -> TrainingResult {
        let runs = inputs.map { s -> RunAnalysis in
            let moving = s.movingSeconds > 0 ? s.movingSeconds : TrainingTrack.movingSeconds(s.points)
            let hasHr = s.hr.count >= 2
            return RunAnalysis(id: s.id, title: s.title, start: s.start,
                               distance: s.distance > 0 ? s.distance : TrainingTrack.distance(s.points),
                               movingSeconds: moving,
                               splitsKm: Splits.compute(s.points), splitsMi: Splits.compute(s.points, unit: Splits.mile),
                               hrZones: hasHr ? HrAnalysis.timeInZones(s.hr, profile: profile) : nil,
                               avgHr: HrAnalysis.average(s.hr),
                               load: hasHr ? Trimp.banister(s.hr, profile: profile) : Trimp.estimate(movingSeconds: moving),
                               loadFromHr: hasHr)
        }
        let today = calendar.startOfDay(for: now)
        var loads: [Date: Double] = [:]
        for r in runs { loads[calendar.startOfDay(for: r.start), default: 0] += r.load }
        let earliest = calendar.date(byAdding: .day, value: -89, to: today)!
        let first = min(loads.keys.min() ?? earliest, earliest)
        let fitness = Array(FitnessModel.compute(dailyLoads: loads, from: first, to: today, calendar: calendar).suffix(90))

        let pointsById = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.points) })
        let bests = BestEfforts.distances.map { d -> BestEffort in
            var best: (Double, RunAnalysis)?
            for r in runs {
                guard let secs = BestEfforts.fastest(pointsById[r.id] ?? [], distance: d.meters) else { continue }
                if best == nil || secs < best!.0 { best = (secs, r) }
            }
            return BestEffort(label: d.label, seconds: best?.0, runId: best?.1.id, start: best?.1.start)
        }
        return TrainingResult(
            runs: runs,
            fitness: fitness,
            weeks: WeeklyVolume.compute(runs.map { RunSummary(id: $0.id, start: $0.start, distance: $0.distance, movingSeconds: $0.movingSeconds) },
                                        today: now, weeks: 12, calendar: calendar),
            bests: bests,
            segments: PersonalSegments.find(inputs.map { RunTrack(id: $0.id, points: $0.points) }),
            heat: Heatmap.bins(inputs.map(\.points)))
    }
}
