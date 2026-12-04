import Foundation
import SwiftData
import SwiftUI
import UIKit

/// Per-run Strava upload state that isn't in the SwiftData model (upload id
/// while Strava processes, last error, the retry queue), in UserDefaults keyed
/// by run id. `RunRecord.stravaActivityId` is the "done" flag.
enum StravaRunState {
    private static let d = UserDefaults.standard
    private static let pendingKey = "stravaPendingRuns"

    static func uploadID(_ run: UUID) -> String? { d.string(forKey: "stravaUpload.\(run.uuidString)") }
    static func setUploadID(_ id: String?, _ run: UUID) { d.set(id, forKey: "stravaUpload.\(run.uuidString)") }
    static func error(_ run: UUID) -> String? { d.string(forKey: "stravaError.\(run.uuidString)") }
    static func setError(_ e: String?, _ run: UUID) { d.set(e, forKey: "stravaError.\(run.uuidString)") }

    static var pending: Set<String> { Set(d.stringArray(forKey: pendingKey) ?? []) }
    static func setPending(_ run: UUID, _ on: Bool) {
        var p = pending
        if on { p.insert(run.uuidString) } else { p.remove(run.uuidString) }
        d.set(Array(p).sorted(), forKey: pendingKey)
    }
}

struct StravaOutcome: Equatable {
    var ok: Bool
    var message: String
    /// Worth trying again later (network, rate limit, still processing).
    var retryable: Bool = false
}

/// Uploads one finished run to Strava as GPX (Android's StravaUploader):
/// retries network errors, 5xx and 429 with backoff, refreshes the token once
/// on 401, then polls the upload until Strava reports an activity or an error.
/// "Duplicate of activity N" counts as done.
@MainActor
struct StravaUploader {
    /// Poll every 2 s (Strava asks for >= 1 s) for up to ~30 s.
    static let pollInterval: UInt64 = 2_000_000_000
    static let pollAttempts = 15

    func upload(_ run: RunRecord, context: ModelContext) async -> StravaOutcome {
        if let refused = Self.refusal(for: run) { return refused }
        guard StravaStore.isConnected else { return StravaOutcome(ok: false, message: "Strava isn't connected.") }
        if run.stravaActivityId != nil { return StravaOutcome(ok: true, message: "Already on Strava.") }
        let track = run.track.sorted { $0.timestamp < $1.timestamp }
        guard track.count >= 2 else { return StravaOutcome(ok: false, message: "No GPS track to send to Strava.") }

        let sport = StravaStore.sportType
        let name = run.title ?? StravaText.defaultName(start: run.startTime, sport: sport)
        let description = StravaText.description(networks: run.apDiscovered, newToWigle: run.newToWigle, newToMe: run.newToYou)
        var hr = HeartRateLog.load(runStart: run.startTime)
        if hr.isEmpty { hr = await HealthWorkouts.heartRate(from: run.startTime, to: run.endTime) }
        let gpx = GPXWriter.write(name: name, points: track.map {
            GPXPoint(time: $0.timestamp, lat: $0.lat, lon: $0.lon, ele: $0.alt == 0 ? nil : $0.alt)
        }, heartRate: hr)
        let externalID = StravaText.externalID(start: run.startTime)

        do {
            var uploadID = StravaRunState.uploadID(run.id)
            if uploadID == nil {
                let r = try await withRetry { token in
                    try await StravaAPI.upload(token: token, gpx: gpx, fileName: "\(externalID).gpx", name: name,
                                               description: description, externalID: externalID, sportType: sport)
                }
                if r.error != nil { return finish(run, r, context: context) }
                uploadID = r.uploadID
                StravaRunState.setUploadID(uploadID, run.id)
            }
            guard let uploadID else { return record(run, activity: nil, error: "Strava didn't return an upload id.", retry: true, context: context) }
            for _ in 0..<Self.pollAttempts {
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                let r = try await withRetry { token in try await StravaAPI.uploadStatus(token: token, uploadID: uploadID) }
                if r.activity_id != nil || r.error != nil { return finish(run, r, context: context) }
            }
            return record(run, activity: nil, error: "Strava is still processing this run; check again from History.",
                          retry: true, context: context)
        } catch let f as StravaAPI.Failure {
            return record(run, activity: nil, error: f.friendlyMessage, retry: f.isRetryable, context: context)
        } catch {
            return record(run, activity: nil, error: "Strava upload failed.", retry: true, context: context)
        }
    }

    /// Runs Strava must never get, whatever the settings (checked before anything else).
    static func refusal(for run: RunRecord) -> StravaOutcome? {
        run.simulated ? StravaOutcome(ok: false, message: "Simulated runs are never sent to Strava.") : nil
    }

    private func finish(_ run: RunRecord, _ r: StravaAPI.UploadResponse, context: ModelContext) -> StravaOutcome {
        if let activity = r.activity_id.map(String.init) ?? StravaText.duplicateActivityID(r.error) {
            return record(run, activity: activity, error: nil, retry: false, context: context)
        }
        StravaRunState.setUploadID(nil, run.id)
        let cleaned = (r.error ?? "").replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        return record(run, activity: nil, error: "Strava rejected the upload: \(cleaned.prefix(160))", retry: false, context: context)
    }

    private func record(_ run: RunRecord, activity: String?, error: String?, retry: Bool, context: ModelContext) -> StravaOutcome {
        if let activity {
            run.stravaActivityId = activity
            try? context.save()
            StravaRunState.setUploadID(nil, run.id)
            StravaRunState.setError(nil, run.id)
            StravaRunState.setPending(run.id, false)
            return StravaOutcome(ok: true, message: "Posted to Strava.")
        }
        StravaRunState.setError(error, run.id)
        StravaRunState.setPending(run.id, retry)
        return StravaOutcome(ok: false, message: error ?? "Strava upload failed.", retryable: retry)
    }

    private func withRetry<T>(_ block: (String) async throws -> T) async throws -> T {
        var refreshed = false
        var attempt = 0
        while true {
            do {
                return try await block(try await StravaAuth.validToken(force: false))
            } catch StravaAPI.Failure.http(401, _) where !refreshed {
                refreshed = true
                _ = try await StravaAuth.validToken(force: true)
            } catch let f as StravaAPI.Failure where f.isRetryable && attempt < 2 {
                try? await Task.sleep(nanoseconds: attempt == 0 ? 2_000_000_000 : 6_000_000_000)
                attempt += 1
            }
        }
    }

    /// Once WiGLE reports "new to WiGLE", puts it in the Strava activity's
    /// description (best effort; Android's refreshDescription).
    func refreshDescription(_ run: RunRecord) async {
        guard StravaStore.isConnected, let id = run.stravaActivityId, let newToWigle = run.newToWigle else { return }
        let text = StravaText.description(networks: run.apDiscovered, newToWigle: newToWigle, newToMe: run.newToYou)
        _ = try? await withRetry { token in try await StravaAPI.updateDescription(token: token, activityID: id, description: text) }
    }

    /// Retries runs whose upload failed for a passing reason (offline, rate limit, processing).
    func retryPending(context: ModelContext) async {
        guard StravaStore.isConnected else { return }
        let ids = StravaRunState.pending.compactMap(UUID.init(uuidString:))
        for id in ids {
            let runs = (try? context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate { $0.id == id }))) ?? []
            guard let run = runs.first else { StravaRunState.setPending(id, false); continue }
            let outcome = await upload(run, context: context)
            if !outcome.ok && outcome.retryable { break } // still offline: stop for now
        }
    }
}

/// Sends each finished run to Strava when connected (and the toggle is on).
/// Also retries the queue whenever the app comes to the foreground.
final class StravaUploadHook: RunFinishHook {
    let name = "Strava"
    private let container: ModelContainer
    private var observer: NSObjectProtocol?
    private var retrying = false

    init(container: ModelContainer) {
        self.container = container
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.retry() }
        }
    }

    @MainActor
    private func retry() async {
        guard !retrying, !StravaRunState.pending.isEmpty else { return }
        retrying = true
        defer { retrying = false }
        await StravaUploader().retryPending(context: container.mainContext)
    }

    @MainActor
    func runDidFinish(_ run: RunRecord, track: [TrackPoint], context: ModelContext) async -> String? {
        guard StravaStore.isConnected, StravaStore.autoUpload, !run.simulated, track.count >= 2 else { return nil }
        let outcome = await StravaUploader().upload(run, context: context)
        if outcome.ok { return "Posted to Strava." }
        return outcome.retryable ? "Strava will get it later (\(outcome.message))" : outcome.message
    }
}

/// History > run: Strava state and "Send to Strava".
struct StravaRunSection: View {
    @Bindable var run: RunRecord
    @Environment(\.modelContext) private var context
    @State private var sending = false
    @State private var message: String?

    var body: some View {
        if run.simulated {
            EmptyView()
        } else if StravaStore.isConnected || run.stravaActivityId != nil {
            Section("Strava") {
                if let id = run.stravaActivityId {
                    Link(destination: URL(string: "https://www.strava.com/activities/\(id)")!) {
                        Label("On Strava (activity \(id))", systemImage: "checkmark.circle")
                    }
                } else {
                    if let e = StravaRunState.error(run.id), message == nil {
                        Text(e).font(.callout).foregroundStyle(Theme.danger)
                    }
                    Button {
                        Task {
                            sending = true
                            message = await StravaUploader().upload(run, context: context).message
                            sending = false
                        }
                    } label: {
                        if sending { HStack { ProgressView(); Text("Sending to Strava...") } }
                        else { Label("Send to Strava", systemImage: "paperplane") }
                    }
                    .disabled(sending || run.track.count < 2)
                    if run.track.count < 2 { Text("This run has no GPS track to send.").font(.caption).foregroundStyle(.secondary) }
                }
                if let m = message { Text(m).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}
