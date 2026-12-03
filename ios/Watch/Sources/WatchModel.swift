import Foundation
import Observation
import WatchConnectivity
import WatchKit
import HealthKit

/// Everything the watch shows: the phone's latest `RunSnapshot` plus the
/// watch's own workout. Talks to the phone over WatchConnectivity (sendMessage
/// when reachable; transferUserInfo for start/stop/saved, the application
/// context for heart rate when not) and plays the haptics.
@MainActor
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    var snapshot = RunSnapshot()
    var snapshotAt: Date?
    var heartRate: Int?
    var workoutActive = false
    var phoneReachable = false
    var lastError: String?
    /// Elapsed time / distance from the watch's own workout, refreshed by the views' timeline.
    var localDistance: Double = 0

    @ObservationIgnored private let workout = WorkoutManager.shared
    @ObservationIgnored private var lastHRSent = Date.distantPast
    /// The watch asked the phone to start a run that the phone may not have confirmed yet.
    @ObservationIgnored private var startedPhoneRun = false
    /// Start of the last phone run we saw end: a late context with it still "running" is ignored.
    @ObservationIgnored private var endedRunStart: Date?
    @ObservationIgnored private let session: WCSession? = WCSession.isSupported() ? WCSession.default : nil
    @ObservationIgnored let demo: Bool

    let unit: DistanceUnit = Locale.current.measurementSystem == .metric ? .km : .mi

    override init() {
        demo = ProcessInfo.processInfo.arguments.contains("-WWDemoData")
        super.init()
        if demo {
            snapshot = DemoSnapshot.make()
            snapshotAt = Date()
            heartRate = snapshot.heartRate
            workoutActive = true
            return
        }
        workout.onHeartRate = { [weak self] bpm in self?.heartRateChanged(bpm) }
        workout.onStateChange = { [weak self] active in self?.workoutActive = active }
        workout.onSaved = { [weak self] uuid, runStart, start in
            self?.send(.workoutSaved(uuid: uuid, runStart: runStart, workoutStart: start))
        }
        session?.delegate = self
        session?.activate()
    }

    /// The phone has a run going (and told us recently).
    var phoneRunning: Bool {
        snapshot.phase == .running && (snapshotAt.map { Date().timeIntervalSince($0) < 120 } ?? false)
    }

    var isRunning: Bool { phoneRunning || workoutActive }

    var displayHeartRate: Int? { heartRate ?? snapshot.heartRate }

    var elapsedSeconds: Int {
        if phoneRunning, let s = snapshot.startedAt { return Int(Date().timeIntervalSince(s)) }
        return Int(workout.elapsed)
    }

    var distance: Double { phoneRunning ? snapshot.distance : workout.distance }

    var pace: Int? {
        if phoneRunning { return snapshot.pace }
        return RunFormat.paceSecondsPerKm(distance: workout.distance, movingSeconds: Int(workout.elapsed))
    }

    // MARK: Actions

    func start(_ activity: WatchActivity) {
        lastError = nil
        Task {
            do {
                try await workout.start(activity: activity, runStart: phoneRunning ? snapshot.startedAt : nil)
                send(.workoutStarted(at: Date()))
                if !phoneRunning {
                    startedPhoneRun = true
                    send(.startRun(activity: activity, at: Date()))
                }
                WKInterfaceDevice.current().play(.start)
            } catch {
                lastError = "Couldn't start the workout."
            }
        }
    }

    func stop() {
        // Also stop a run this watch started even if the phone hasn't confirmed it yet.
        if phoneRunning || startedPhoneRun { send(.stopRun(at: Date())) }
        startedPhoneRun = false
        workout.stop()
        WKInterfaceDevice.current().play(.stop)
    }

    /// The phone launched us with a workout configuration: follow its run.
    func followPhoneRun(configuration: HKWorkoutConfiguration) {
        guard !demo, !workoutActive else { return }
        workout.start(configuration: configuration, runStart: phoneRunning ? snapshot.startedAt : nil)
        send(.workoutStarted(at: Date()))
    }

    // MARK: Phone -> watch

    private func received(_ message: WatchMessage) {
        guard case .snapshot(let new) = message else { return }
        let old = snapshotAt == nil ? nil : snapshot
        // Out-of-order context deliveries: never step back to an older run's state.
        if Self.isStale(new, endedRunStart: endedRunStart) { return }
        if old?.phase == .running, new.phase != .running, let s = old?.startedAt { endedRunStart = s }
        if new.phase == .running { startedPhoneRun = false }
        snapshot = new
        snapshotAt = Date()
        for alert in WatchAlert.between(old, new) { play(alert) }

        if new.phase == .running, let start = new.startedAt { workout.attach(runStart: start) }
        // The phone stopped the run: end and save the watch's workout too.
        if old?.phase == .running, new.phase != .running, workoutActive { workout.stop() }
        // The phone started a run while the watch app is open: follow it.
        if new.phase == .running, old?.phase != .running, !workoutActive,
           WKApplication.shared().applicationState == .active {
            start(WorkoutPrefsWatch.activity)
        }
    }

    /// A "running" snapshot for a run that already ended (a late application context).
    nonisolated static func isStale(_ new: RunSnapshot, endedRunStart: Date?) -> Bool {
        guard new.phase == .running, let ended = endedRunStart else { return false }
        guard let s = new.startedAt else { return true }
        return s <= ended
    }

    private func play(_ alert: WatchAlert) {
        let device = WKInterfaceDevice.current()
        switch alert {
        case .turnApproaching: device.play(.notification)
        case .turnNow: device.play(.directionUp)
        case .scannerDisconnected: device.play(.failure)
        case .gpsLost: device.play(.retry)
        case .milestone: device.play(.success)
        }
    }

    // MARK: Watch -> phone

    private func heartRateChanged(_ bpm: Int) {
        heartRate = bpm
        let now = Date()
        guard now.timeIntervalSince(lastHRSent) >= 2 else { return }
        lastHRSent = now
        send(.heartRate(bpm: bpm, at: now))
    }

    func send(_ message: WatchMessage) {
        guard let session, session.activationState == .activated, let payload = try? message.encoded() else { return }
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil) { _ in
                // Lost on the way: fall back to the queued / latest-wins channels.
                if message.needsGuaranteedDelivery { session.transferUserInfo(payload) }
                else { try? session.updateApplicationContext(payload) }
            }
        } else if message.needsGuaranteedDelivery {
            session.transferUserInfo(payload)
        } else {
            try? session.updateApplicationContext(payload)
        }
    }

    nonisolated private func decodeAndReceive(_ dict: [String: Any]) {
        guard let m = try? WatchMessage.decode(dict) else { return }
        Task { @MainActor in self.received(m) }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        let context = session.receivedApplicationContext
        Task { @MainActor in self.phoneReachable = reachable }
        if !context.isEmpty { decodeAndReceive(context) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in self.phoneReachable = reachable }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { decodeAndReceive(message) }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        decodeAndReceive(applicationContext)
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { decodeAndReceive(userInfo) }
}

/// Run vs walk picked on the watch, remembered for next time.
enum WorkoutPrefsWatch {
    static var activity: WatchActivity {
        get { WatchActivity(rawValue: UserDefaults.standard.string(forKey: "activity") ?? "") ?? .running }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "activity") }
    }
}

/// Sample run for screenshots (`-WWDemoData`): mid-run with a route turn ahead.
enum DemoSnapshot {
    static func make() -> RunSnapshot {
        RunSnapshot(phase: .running, startedAt: Date().addingTimeInterval(-1934), distance: 5_340, movingSeconds: 1_872,
                    pace: 351, heartRate: 152, networksTotal: 412, newToYou: 138,
                    perBand: ["2.4": 186, "5": 124, "6": 21, "ble": 81], scannerConnected: true, scannerGPSFix: true,
                    scannerBattery: 78, freshFraction: 0.64,
                    nextTurn: RouteTurn(lat: 30.2672, lon: -97.7431, dir: "left", street: "E 6th St"),
                    nextTurnDistance: 140)
    }
}
