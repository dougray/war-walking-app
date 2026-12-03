import Foundation
import SwiftData

/// WiGLE processes uploads in the background, so "new to WiGLE" is only known
/// later. This reads the user's transaction log (GET /api/v2/file/transactions)
/// for recent runs still missing the number, stores WiGLE's progress and, once
/// done, the count of networks the run added to WiGLE, then refreshes that
/// run's Strava description. Port of Android's network/WigleFollowUp.kt.
enum WigleFollowUp {
    static let lookback: TimeInterval = 14 * 24 * 3600

    /// A run waiting for results.
    struct Pending: Equatable {
        var id: UUID
        var transId: String
        var endTime: Date
    }

    /// What to store on a run.
    struct Update: Equatable {
        var id: UUID
        var status: String?
        var percentDone: Int?
        /// Set once WiGLE finished (100%): Wi-Fi + Bluetooth networks with GPS new to WiGLE.
        var newToWigle: Int?
    }

    /// Matches pending runs with the log. Runs not in the log are left alone.
    static func updates(pending: [Pending], log: [WigleTransLog], now: Date = Date()) -> [Update] {
        let cutoff = now.addingTimeInterval(-lookback)
        var out: [Update] = []
        for p in pending where p.endTime > cutoff && p.transId != "UPLOADED" {
            guard let t = log.first(where: { $0.transid == p.transId }) else { continue }
            let pct = t.percentDone ?? 0
            let done = pct >= 100
            out.append(Update(id: p.id, status: t.status, percentDone: pct,
                              newToWigle: done ? (t.discoveredGps ?? 0) + (t.btDiscoveredGps ?? 0) : nil))
        }
        return out
    }

    /// Short text for a run's WiGLE processing state.
    static func statusText(percentDone: Int?, newToWigle: Int?) -> String? {
        if let n = newToWigle { return "WiGLE processed it: \(Scoring.pluralize(n, "network")) new to WiGLE" }
        if let p = percentDone { return p >= 100 ? "WiGLE processed it" : "WiGLE is processing it (\(p)%)" }
        return nil
    }

    /// Checks once. Returns how many runs still wait for results.
    @MainActor
    static func run(context: ModelContext) async -> Int {
        guard let name = WigleCredentials.apiName, let token = WigleCredentials.apiToken,
              !name.isEmpty, !token.isEmpty else { return 0 }
        let cutoff = Date().addingTimeInterval(-lookback)
        let runs = (try? context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate {
            $0.newToWigle == nil && $0.wigleTransId != nil && $0.endTime > cutoff
        }))) ?? []
        let pending = runs.compactMap { r in r.wigleTransId.map { Pending(id: r.id, transId: $0, endTime: r.endTime) } }
        guard !pending.isEmpty else { return 0 }
        guard case .success(let resp) = await WigleClient().transactions(name: name, token: token),
              let log = resp.results else { return pending.count }
        var waiting = pending.count
        for u in updates(pending: pending, log: log) {
            guard let run = runs.first(where: { $0.id == u.id }) else { continue }
            run.wigleStatus = u.status
            run.wiglePercentDone = u.percentDone
            if let n = u.newToWigle {
                run.newToWigle = n
                waiting -= 1
                RunLog.note("WiGLE finished processing: \(n) new to WiGLE", session: run.sessionName)
                try? context.save()
                await StravaUploader().refreshDescription(run)
            }
        }
        try? context.save()
        return waiting
    }
}
