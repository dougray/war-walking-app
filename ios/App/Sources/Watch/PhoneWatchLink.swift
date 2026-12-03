import Foundation
import HealthKit
import WatchConnectivity

/// One heart-rate reading from the watch, kept per run for the GPX (Strava).
struct HeartRateSample: Codable, Equatable {
    var at: Date
    var bpm: Int
}

/// The phone's side of the Apple Watch link (WatchConnectivity).
///
/// - Out: `RunSnapshot` via sendMessage when the watch app is reachable, and
///   always the application context (latest wins) so a watch that wakes up later
///   still shows the run.
/// - In: heart rate (to RunEngine, the scanner's `stats.hr` and the snapshot),
///   start/stop requests, and the id of the workout the watch saved.
/// - On a phone-started run it asks HealthKit to launch the watch app with the
///   workout configuration, so the watch follows the run.
///
/// Without a paired watch every call is a cheap no-op and the phone works alone.
final class PhoneWatchLink: NSObject, WatchLink, WCSessionDelegate {
    static let shared = PhoneWatchLink()

    var onStartRequested: (() -> Void)?
    var onStopRequested: (() -> Void)?

    /// Heart rate older than this is treated as gone (watch off the wrist, link lost).
    static let heartRateMaxAge: TimeInterval = 30

    private var latestHeartRate: HeartRateSample?
    private var runStart: Date?
    private var samples: [HeartRateSample] = []
    private var lastPhase: RunSnapshot.Phase = .idle
    private var lastSentMessageAt = Date.distantPast
    private var lastContextAt = Date.distantPast
    /// When the watch's workout session for the current/last run started, if it did.
    private(set) var watchWorkoutStartedAt: Date?
    /// Workouts the watch reported as saved (newest last).
    private(set) var savedWatchWorkouts: [(uuid: String, runStart: Date?, workoutStart: Date)] = []

    private let session: WCSession? = WCSession.isSupported() ? WCSession.default : nil
    private let healthStore = HKHealthStore()

    override init() {
        super.init()
        session?.delegate = self
        session?.activate()
    }

    var heartRate: Int? {
        guard let hr = latestHeartRate, Date().timeIntervalSince(hr.at) < Self.heartRateMaxAge else { return nil }
        return hr.bpm
    }

    var hasWatch: Bool { session?.isPaired == true && session?.isWatchAppInstalled == true }

    // MARK: Out

    func publish(_ snapshot: RunSnapshot) {
        dispatchPrecondition(condition: .onQueue(.main))
        let phaseChanged = snapshot.phase != lastPhase
        if phaseChanged { phaseDidChange(from: lastPhase, to: snapshot) }
        lastPhase = snapshot.phase

        guard let session, session.activationState == .activated, hasWatch,
              let payload = try? WatchMessage.snapshot(snapshot).encoded() else { return }
        let now = Date()
        if session.isReachable, now.timeIntervalSince(lastSentMessageAt) >= 0.9 || phaseChanged {
            lastSentMessageAt = now
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        // The context is rate limited by the system; every 5 s (and on phase changes) is plenty.
        if phaseChanged || now.timeIntervalSince(lastContextAt) >= 5 {
            lastContextAt = now
            try? session.updateApplicationContext(payload)
        }
    }

    private func phaseDidChange(from old: RunSnapshot.Phase, to snapshot: RunSnapshot) {
        switch snapshot.phase {
        case .running:
            runStart = snapshot.startedAt ?? Date()
            samples = []
            if let hr = latestHeartRate, Date().timeIntervalSince(hr.at) < 10 { samples.append(hr) }
            if old == .idle { launchWatchWorkout() }
        case .saving:
            // RunEngine runs the finish hooks after this; they read the file.
            if let start = runStart { HeartRateLog.save(samples, runStart: start) }
        case .idle:
            if old == .running, let start = runStart { HeartRateLog.save(samples, runStart: start) }
            runStart = nil
        }
    }

    /// Wakes the watch app into a workout for a run started on the phone.
    private func launchWatchWorkout() {
        guard hasWatch, HKHealthStore.isHealthDataAvailable(), watchWorkoutStartedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = WorkoutPrefs.activity == .walking ? .walking : .running
        config.locationType = .outdoor
        healthStore.startWatchApp(with: config) { _, _ in }
    }

    // MARK: Finish-hook helpers

    /// The workout the watch saved for a run that started at `start`, waiting up
    /// to `wait` seconds if the watch had a workout going but hasn't reported yet.
    @MainActor
    func watchWorkoutID(forRunStartingAt start: Date, end: Date, wait: TimeInterval = 20) async -> String? {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if let w = savedWatchWorkouts.last(where: { Self.matches($0.runStart, $0.workoutStart, start: start, end: end) }) {
                return w.uuid
            }
            guard let began = watchWorkoutStartedAt, began < end.addingTimeInterval(5),
                  began > start.addingTimeInterval(-600), Date() < deadline else { return nil }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    static func matches(_ runStart: Date?, _ workoutStart: Date, start: Date, end: Date) -> Bool {
        if let r = runStart { return abs(r.timeIntervalSince(start)) < 2 }
        return workoutStart > start.addingTimeInterval(-600) && workoutStart < end
    }

    // MARK: In

    private func handle(_ message: WatchMessage) {
        switch message {
        case .heartRate(let bpm, let at):
            guard bpm > 0, bpm < 260 else { return }
            let s = HeartRateSample(at: at, bpm: bpm)
            if latestHeartRate.map({ at >= $0.at }) ?? true { latestHeartRate = s }
            if lastPhase == .running { samples.append(s) }
        case .startRun(let activity, let at):
            // A start queued while the phone was away can arrive hours later: ignore it.
            guard WatchMessage.startIsFresh(at) else { return }
            WorkoutPrefs.activity = activity
            onStartRequested?()
        case .stopRun(let at):
            guard WatchMessage.stopApplies(at, runStart: runStart) else { return }
            onStopRequested?()
        case .workoutStarted(let at):
            watchWorkoutStartedAt = at
        case .workoutSaved(let uuid, let runStart, let workoutStart):
            savedWatchWorkouts.append((uuid, runStart, workoutStart))
            if savedWatchWorkouts.count > 20 { savedWatchWorkouts.removeFirst() }
        case .snapshot:
            break
        }
    }

    private func receive(_ dict: [String: Any]) {
        guard let m = try? WatchMessage.decode(dict) else { return }
        DispatchQueue.main.async { self.handle(m) }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        receive(message)
        replyHandler([:])
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { receive(userInfo) }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { receive(applicationContext) }
}

/// Per-run heart-rate samples on disk (next to the run CSVs), keyed by start time.
enum HeartRateLog {
    static func url(runStart: Date) -> URL {
        RunFiles.url(for: "HR_\(Int(runStart.timeIntervalSince1970)).json")
    }

    static func save(_ samples: [HeartRateSample], runStart: Date) {
        guard !samples.isEmpty, let data = try? JSONEncoder().encode(samples) else { return }
        try? data.write(to: url(runStart: runStart), options: .atomic)
    }

    static func load(runStart: Date) -> [HeartRateSample] {
        guard let data = try? Data(contentsOf: url(runStart: runStart)) else { return [] }
        return (try? JSONDecoder().decode([HeartRateSample].self, from: data)) ?? []
    }
}

/// Run vs walk for Apple Health workouts (the watch's choice wins when it starts the run).
enum WorkoutPrefs {
    private static let activityKey = "workoutActivity"
    private static let saveKey = "saveWorkoutsToHealth"

    static var activity: WatchActivity {
        get { WatchActivity(rawValue: UserDefaults.standard.string(forKey: activityKey) ?? "") ?? .running }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: activityKey) }
    }

    /// Save each run as an Apple Health workout (default on).
    static var saveToHealth: Bool {
        get { UserDefaults.standard.object(forKey: saveKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: saveKey) }
    }
}
