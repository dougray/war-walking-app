import Foundation
import HealthKit

/// The watch's own workout: an HKWorkoutSession (outdoor running or walking)
/// with an HKLiveWorkoutBuilder. It keeps the app alive on the wrist during a
/// run, measures heart rate (streamed to the phone), distance and energy, and
/// saves the workout to Apple Health at the end so the phone links it instead
/// of saving a second one.
final class WorkoutManager: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = WorkoutManager()

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// The phone run this workout belongs to (its start), when known.
    private var runStart: Date?

    /// Called on the main queue.
    var onHeartRate: ((Int) -> Void)?
    var onStateChange: ((Bool) -> Void)?
    var onSaved: ((_ uuid: String, _ runStart: Date?, _ workoutStart: Date) -> Void)?

    private(set) var isActive = false
    private(set) var startDate: Date?
    private(set) var activity: WatchActivity = .running

    var elapsed: TimeInterval { builder?.elapsedTime ?? 0 }

    var distance: Double {
        builder?.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()?.doubleValue(for: .meter()) ?? 0
    }

    var energyKcal: Double? {
        builder?.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
    }

    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        let share: Set<HKSampleType> = [HKObjectType.workoutType(), HKQuantityType(.heartRate),
                                        HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceWalkingRunning)]
        let read: Set<HKObjectType> = [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned),
                                       HKQuantityType(.distanceWalkingRunning), HKObjectType.workoutType()]
        do { try await store.requestAuthorization(toShare: share, read: read); return true } catch { return false }
    }

    /// Starts the workout. `runStart` is the phone's run start when following a phone run.
    @MainActor
    func start(activity: WatchActivity, runStart: Date?) async throws {
        guard !isActive else { return }
        _ = await requestAuthorization()
        let config = HKWorkoutConfiguration()
        config.activityType = activity == .walking ? .walking : .running
        config.locationType = .outdoor
        try startSession(config, runStart: runStart)
    }

    /// The phone launched the watch app with a workout configuration (HKHealthStore.startWatchApp).
    @MainActor
    func start(configuration: HKWorkoutConfiguration, runStart: Date?) {
        guard !isActive else { return }
        try? startSession(configuration, runStart: runStart)
    }

    @MainActor
    private func startSession(_ config: HKWorkoutConfiguration, runStart: Date?) throws {
        guard !isActive else { return } // the phone's launch and the app's own start can race
        let session = try HKWorkoutSession(healthStore: store, configuration: config)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder
        self.runStart = runStart
        activity = config.activityType == .walking ? .walking : .running
        let now = Date()
        startDate = now
        isActive = true
        session.startActivity(with: now)
        builder.beginCollection(withStart: now) { _, _ in }
        onStateChange?(true)
    }

    /// Links this workout to the phone run once its start is known.
    func attach(runStart: Date) { if self.runStart == nil { self.runStart = runStart } }

    /// Ends and saves the workout.
    @MainActor
    func stop() {
        guard isActive, let session else { return }
        isActive = false
        session.end()
        onStateChange?(false)
    }

    // MARK: HKWorkoutSessionDelegate

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        guard toState == .ended, let builder else { return }
        let runStart = self.runStart, start = startDate ?? date
        builder.endCollection(withEnd: date) { [weak self] _, _ in
            builder.finishWorkout { workout, _ in
                DispatchQueue.main.async {
                    if let workout { self?.onSaved?(workout.uuid.uuidString, runStart, start) }
                    // A new workout may have started while this one was saving: leave it alone.
                    guard let self, self.session === workoutSession else { return }
                    self.session = nil
                    self.builder = nil
                    self.runStart = nil
                }
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.isActive = false
            self.onStateChange?(false)
        }
    }

    // MARK: HKLiveWorkoutBuilderDelegate

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let hrType = HKQuantityType(.heartRate)
        guard collectedTypes.contains(hrType),
              let q = workoutBuilder.statistics(for: hrType)?.mostRecentQuantity() else { return }
        let bpm = Int(q.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
        DispatchQueue.main.async { self.onHeartRate?(bpm) }
    }
}
