import Foundation
import HealthKit
import CoreMotion
import SwiftData
import UIKit

/// Anti-cheat step check at the end of a run, the iOS twin of Android's
/// HealthConnectManager: points only ever come from steps Apple Health
/// recorded for the run window, with hand-entered samples excluded. The
/// phone's own pedometer figure is kept for display only.
final class StepVerifier {
    static let shared = StepVerifier()

    private let store = HKHealthStore()
    private let pedometer = CMPedometer()
    private var pedometerStart: Date?
    private(set) var liveSteps: Int?

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var stepType: HKQuantityType { HKQuantityType(.stepCount) }

    /// Asks for read access to steps (and lets the workout pass add its own types).
    func requestAuthorization(extraShare: Set<HKSampleType> = [], extraRead: Set<HKObjectType> = []) async {
        guard isAvailable else { return }
        try? await store.requestAuthorization(toShare: extraShare, read: extraRead.union([stepType]))
    }

    /// What the end-of-run step check found.
    enum Check: Equatable {
        case steps(Int)
        /// Health unavailable, no access, or nothing recorded.
        case none
        /// The phone is locked and Health's store is encrypted (a run stopped from
        /// the watch): ask again once the phone is unlocked.
        case locked
    }

    /// Health's data is readable only while the phone is unlocked (and for a short while after).
    static func isLockedError(_ error: Error?) -> Bool {
        (error as? HKError)?.code == .errorDatabaseInaccessible
    }

    /// Asks for step access once, the first time a run starts (the system sheet
    /// carries the app's Health usage text). Later starts do nothing.
    func requestOnFirstRun() async {
        guard isAvailable else { return }
        let all = HealthWorkoutHook.shareTypes
        let status = try? await store.statusForAuthorizationRequest(toShare: all,
                                                                     read: HealthWorkoutHook.readTypes.union([stepType]))
        guard status == .shouldRequest else { return }
        await HealthWorkoutHook.requestAuthorization()
    }

    /// The step check for [start, end], telling "locked" apart from "no steps".
    @MainActor
    func check(from start: Date, to end: Date, protectedDataAvailable: Bool) async -> Check {
        guard isAvailable else { return .none }
        if !protectedDataAvailable { return .locked }
        return await query(from: start, to: end)
    }

    /// Verified steps for [start, end]. Nil when Health is unavailable, access
    /// was not given, nothing was recorded (iOS hides read denial, so "no
    /// samples" is treated as "not verified", same as Android without permission),
    /// or the phone is locked.
    func verifiedSteps(from start: Date, to end: Date) async -> Int? {
        if case .steps(let n) = await query(from: start, to: end) { return n }
        return nil
    }

    private func query(from start: Date, to end: Date) async -> Check {
        guard isAvailable else { return .none }
        let time = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let notManual = NSPredicate(format: "metadata.%K != YES", HKMetadataKeyWasUserEntered)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [time, notManual])
        return await withCheckedContinuation { cont in
            let q = HKStatisticsQuery(quantityType: stepType, quantitySamplePredicate: predicate,
                                      options: .cumulativeSum) { _, stats, error in
                if Self.isLockedError(error) { cont.resume(returning: .locked); return }
                let n = stats?.sumQuantity()?.doubleValue(for: .count()) ?? 0
                cont.resume(returning: n > 0 ? .steps(Int(n.rounded())) : .none)
            }
            store.execute(q)
        }
    }

    // MARK: Live (unverified) pedometer

    func startLive(onUpdate: @escaping (Int) -> Void) {
        guard CMPedometer.isStepCountingAvailable() else { return }
        let start = Date()
        pedometerStart = start
        liveSteps = 0
        pedometer.startUpdates(from: start) { [weak self] data, _ in
            guard let n = data?.numberOfSteps.intValue else { return }
            DispatchQueue.main.async {
                self?.liveSteps = n
                onUpdate(n)
            }
        }
    }

    func stopLive() -> Int? {
        pedometer.stopUpdates()
        defer { pedometerStart = nil }
        return pedometerStart == nil ? nil : liveSteps
    }
}

// MARK: - Steps the phone couldn't read while locked

extension StepVerifier {
    /// Reads the steps of runs saved while Health was locked (call on unlock / foreground).
    @MainActor
    func recheckPending(context: ModelContext) async {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        let pending = (try? context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate { $0.stepsPending }))) ?? []
        guard !pending.isEmpty else { return }
        for run in pending {
            switch await check(from: run.startTime, to: run.endTime, protectedDataAvailable: true) {
            case .steps(let n):
                run.stepsCounted = n
                run.stepSourceRaw = StepSource.healthKit.rawValue
                run.stepsPending = false
            case .none:
                run.stepsPending = false
            case .locked:
                // Still locked; a week on, stop asking.
                if Date().timeIntervalSince(run.endTime) > 7 * 86_400 { run.stepsPending = false }
            }
        }
        try? context.save()
    }
}
