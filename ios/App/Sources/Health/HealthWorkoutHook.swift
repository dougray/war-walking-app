import Foundation
import HealthKit
import CoreLocation
import SwiftData

/// Saves each finished run to Apple Health as an outdoor running (or walking)
/// workout with distance and the GPS route. When the watch already saved a
/// workout for this run (it had a workout session going), that one is linked
/// instead, with the phone's route added to it when Health allows.
struct HealthWorkoutHook: RunFinishHook {
    let name = "Apple Health"

    /// Everything the workout pass writes, for the permission prompt.
    static var shareTypes: Set<HKSampleType> {
        [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.distanceWalkingRunning),
         HKQuantityType(.activeEnergyBurned)]
    }

    /// Read access: workouts (to link the watch's) and heart rate (for the Strava GPX).
    static var readTypes: Set<HKObjectType> {
        [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.heartRate),
         HKQuantityType(.activeEnergyBurned)]
    }

    static func requestAuthorization() async {
        await StepVerifier.shared.requestAuthorization(extraShare: shareTypes, extraRead: readTypes)
    }

    @MainActor
    func runDidFinish(_ run: RunRecord, track: [TrackPoint], context: ModelContext) async -> String? {
        guard HKHealthStore.isHealthDataAvailable(), run.healthWorkoutId == nil else { return nil }
        let link = Integrations.watch as? PhoneWatchLink
        if let id = await link?.watchWorkoutID(forRunStartingAt: run.startTime, end: run.endTime) {
            run.healthWorkoutId = id
            try? context.save()
            if !run.simulated { await HealthWorkouts.addRoute(track, toWorkoutWithID: id) }
            return nil
        }
        guard WorkoutPrefs.saveToHealth, !run.simulated, run.distanceMeters > 0 || track.count > 1 else { return nil }
        do {
            let id = try await HealthWorkouts.save(run: run, track: track, activity: WorkoutPrefs.activity)
            run.healthWorkoutId = id
            try? context.save()
            return nil
        } catch {
            // Usually "not authorized": stay quiet unless the user turned saving on deliberately.
            return HealthWorkouts.isAuthorizationError(error) ? nil : "It couldn't be saved to Apple Health."
        }
    }
}

enum HealthWorkouts {
    private static let store = HKHealthStore()

    static func isAuthorizationError(_ error: Error) -> Bool {
        let code = (error as? HKError)?.code
        return code == .errorAuthorizationDenied || code == .errorAuthorizationNotDetermined
    }

    static func locations(_ track: [TrackPoint]) -> [CLLocation] {
        track.map {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon), altitude: $0.alt,
                       horizontalAccuracy: max($0.horizontalAccuracy, 1), verticalAccuracy: -1,
                       course: -1, speed: $0.speed, timestamp: $0.timestamp)
        }
    }

    /// Saves an outdoor workout with distance and route; returns its UUID string.
    @MainActor
    static func save(run: RunRecord, track: [TrackPoint], activity: WatchActivity) async throws -> String {
        let config = HKWorkoutConfiguration()
        config.activityType = activity == .walking ? .walking : .running
        config.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        try await builder.beginCollection(at: run.startTime)
        if run.distanceMeters > 0 {
            let distance = HKQuantitySample(type: HKQuantityType(.distanceWalkingRunning),
                                            quantity: HKQuantity(unit: .meter(), doubleValue: run.distanceMeters),
                                            start: run.startTime, end: run.endTime)
            try await builder.addSamples([distance])
        }
        try await builder.addMetadata([
            HKMetadataKeyIndoorWorkout: false,
            HKMetadataKeyExternalUUID: run.id.uuidString,
            "WarWalkerNetworks": run.apDiscovered,
        ])
        try await builder.endCollection(at: run.endTime)
        guard let workout = try await builder.finishWorkout() else {
            throw HKError(.errorInvalidArgument)
        }
        await addRoute(track, to: workout)
        return workout.uuid.uuidString
    }

    /// Adds the phone's GPS track to a workout (best effort: Health refuses
    /// workouts this app can't write to, and that's fine).
    static func addRoute(_ track: [TrackPoint], to workout: HKWorkout) async {
        let locs = locations(track)
        guard locs.count > 1 else { return }
        let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
        do {
            for chunk in stride(from: 0, to: locs.count, by: 500) {
                try await route.insertRouteData(Array(locs[chunk..<min(chunk + 500, locs.count)]))
            }
            _ = try await route.finishRoute(with: workout, metadata: nil)
        } catch {}
    }

    static func addRoute(_ track: [TrackPoint], toWorkoutWithID id: String) async {
        guard let workout = await workout(id: id), await !hasRoute(workout) else { return }
        await addRoute(track, to: workout)
    }

    static func workout(id: String) async -> HKWorkout? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: HKQuery.predicateForObject(with: uuid),
                                  limit: 1, sortDescriptors: nil) { _, samples, _ in
                cont.resume(returning: samples?.first as? HKWorkout)
            }
            store.execute(q)
        }
    }

    private static func hasRoute(_ workout: HKWorkout) async -> Bool {
        await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: HKSeriesType.workoutRoute(),
                                  predicate: HKQuery.predicateForObjects(from: workout),
                                  limit: 1, sortDescriptors: nil) { _, samples, _ in
                cont.resume(returning: !(samples ?? []).isEmpty)
            }
            store.execute(q)
        }
    }

    /// Heart rate Apple Health recorded during [start, end] (watch workouts), for the GPX.
    static func heartRate(from start: Date, to end: Date) async -> [HeartRateSample] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: HKQuantityType(.heartRate), predicate: predicate,
                                  limit: HKObjectQueryNoLimit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, samples, _ in
                let bpm = HKUnit.count().unitDivided(by: .minute())
                let out = (samples as? [HKQuantitySample] ?? []).map {
                    HeartRateSample(at: $0.startDate, bpm: Int($0.quantity.doubleValue(for: bpm).rounded()))
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }
}
