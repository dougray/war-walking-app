import Foundation
import SwiftData

/// Where run CSVs live: Application Support/Runs (backed up with the phone's
/// own backup only if the user allows it; never sent anywhere but WiGLE).
enum RunFiles {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Runs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(for fileName: String) -> URL { directory.appendingPathComponent(fileName) }

    static func csvFileName(session: String) -> String { "WigleWifi_\(session).csv" }
}

enum UploadOutcome: Equatable {
    case uploaded(transId: String)
    case noCredentials
    case noScanFile
    case simulated
    case waitingForWiFi
    case failed(String)

    /// Sentence for the end-of-run message (Android's service wording).
    func message(networks: Int) -> String {
        switch self {
        case .uploaded: return "Run saved and uploaded to WiGLE: \(Scoring.pluralize(networks, "network"))."
        case .noCredentials:
            return "Run saved. Its scan data is kept on this phone - add your WiGLE API keys in Settings, then upload it from History."
        case .noScanFile: return "Run saved, but its scan file is missing, so it can't be uploaded."
        case .simulated: return "Run saved. It used made-up networks from a simulated scanner, so it is never uploaded to WiGLE or Strava."
        case .waitingForWiFi: return "Run saved. It uploads to WiGLE when the phone is on Wi-Fi (Settings > WiGLE)."
        case .failed(let m):
            return "Run saved, but the WiGLE upload didn't go through. \(m) The scan data is kept; retry from History."
        }
    }
}

/// Uploads one run's CSV. Shared by the end of a run and History's retry
/// (Android's WalkUploader). The CSV is never deleted on failure; on success
/// the run records the transid and keeps the file so it can still be shared.
@MainActor
struct RunUploader {
    var client = WigleClient()

    func upload(_ run: RunRecord, context: ModelContext,
                progress: (@Sendable (Double) -> Void)? = nil) async -> UploadOutcome {
        if run.simulated { return .simulated }
        guard let name = run.csvFileName else { return .noScanFile }
        let url = RunFiles.url(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            run.syncError = "This run's scan file is no longer on the phone."
            try? context.save()
            return .noScanFile
        }
        guard let apiName = WigleCredentials.apiName, let token = WigleCredentials.apiToken,
              !apiName.isEmpty, !token.isEmpty else { return .noCredentials }

        // An earlier attempt failed (often a timeout): WiGLE may have the file already.
        if run.syncError != nil, let t = await client.alreadyUploaded(name, name: apiName, token: token) {
            run.wigleTransId = t
            run.syncError = nil
            run.uploadedAt = Date()
            try? context.save()
            return .uploaded(transId: t)
        }
        switch await client.upload(file: url, name: apiName, token: token, progress: progress) {
        case .success(let r):
            let id = r.transid ?? "UPLOADED"
            run.wigleTransId = id
            run.syncError = nil
            run.uploadedAt = Date()
            try? context.save()
            return .uploaded(transId: id)
        case .failure(let e):
            run.syncError = e.friendlyMessage
            try? context.save()
            return .failed(e.friendlyMessage)
        }
    }

    /// Retries every run that still waits for WiGLE (called on launch / foreground).
    func retryPending(context: ModelContext) async {
        guard WigleCredentials.hasCredentials, AppSettings.shared.autoUpload else { return }
        await UploadCenter.shared.uploadAll(context: context, force: false)
    }

    /// Runs that still wait for WiGLE, oldest first.
    static func pendingRuns(context: ModelContext) -> [RunRecord] {
        let pending = (try? context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate {
            $0.wigleTransId == nil && $0.csvFileName != nil && $0.simulated == false
        }, sortBy: [SortDescriptor(\.startTime)]))) ?? []
        return pending.filter { $0.apDiscovered > 0 }
    }
}
