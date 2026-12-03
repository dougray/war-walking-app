import Foundation
import Network
import Observation
import SwiftData

// MARK: - Pure queue logic (unit tested)

/// What a run's WiGLE upload looks like right now. Shared by the badge, the
/// end-of-run sheet and the Uploads queue.
enum RunUploadState: Equatable {
    case simulated
    case nothingToUpload
    case uploading(Double)
    case uploaded(transId: String)
    case failed(String)
    case waitingForWiFi
    case needsKey
    case waiting

    /// Inputs for `state(...)`, separate from SwiftData so it can be tested.
    struct Inputs: Equatable {
        var simulated: Bool
        var transId: String?
        var csvFileName: String?
        var networks: Int
        var syncError: String?
        var progress: Double?
        var hasKey: Bool
        var wifiBlocked: Bool
    }

    static func state(_ i: Inputs) -> RunUploadState {
        if i.simulated { return .simulated }
        if let t = i.transId { return .uploaded(transId: t) }
        if i.csvFileName == nil || i.networks == 0 { return .nothingToUpload }
        if let p = i.progress { return .uploading(p) }
        if let e = i.syncError { return .failed(e) }
        if !i.hasKey { return .needsKey }
        if i.wifiBlocked { return .waitingForWiFi }
        return .waiting
    }

    /// Still owes WiGLE an upload (shown in the queue).
    var isQueued: Bool {
        switch self {
        case .uploading, .failed, .waitingForWiFi, .needsKey, .waiting: return true
        default: return false
        }
    }
}

/// The Uploads card at the top of History.
struct UploadQueueSummary: Equatable {
    var waiting = 0
    var failed = 0
    var uploading = 0
    var needsKey = 0
    var waitingForWiFi = 0

    init(_ states: [RunUploadState]) {
        for s in states {
            switch s {
            case .waiting: waiting += 1
            case .failed: failed += 1
            case .uploading: uploading += 1
            case .needsKey: needsKey += 1
            case .waitingForWiFi: waitingForWiFi += 1
            default: break
            }
        }
    }

    var total: Int { waiting + failed + uploading + needsKey + waitingForWiFi }
    var isEmpty: Bool { total == 0 }

    var title: String {
        if isEmpty { return "All runs are on WiGLE" }
        if uploading > 0 { return "Uploading \(Scoring.pluralize(uploading, "run"))..." }
        return "\(Scoring.pluralize(total, "run")) waiting for WiGLE"
    }

    var detail: String {
        var parts: [String] = []
        if failed > 0 { parts.append("\(failed) failed") }
        if waiting > 0 { parts.append("\(waiting) ready") }
        if waitingForWiFi > 0 { parts.append("\(waitingForWiFi) waiting for Wi-Fi") }
        if needsKey > 0 { parts.append("\(needsKey) need your WiGLE key") }
        return parts.joined(separator: " · ")
    }

    /// "Upload all now" makes sense: something is queued and a key is saved.
    var canUploadAll: Bool { waiting + failed + waitingForWiFi > 0 && uploading == 0 }
}

// MARK: - Network path (Wi-Fi only uploads)

/// Watches whether the phone is on Wi-Fi/wired or only on cellular.
final class NetworkPath: @unchecked Sendable {
    static let shared = NetworkPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in self?.lock.withLock { self?.path = p } }
        monitor.start(queue: DispatchQueue(label: "ww.netpath"))
    }

    /// True when the only way out is cellular (or another expensive link).
    var cellularOnly: Bool {
        lock.withLock {
            guard let p = path, p.status == .satisfied else { return false }
            return !(p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet)) && (p.usesInterfaceType(.cellular) || p.isExpensive)
        }
    }
}

// MARK: - Upload center

/// Runs every WiGLE upload (end of run, History, Uploads queue, launch retry)
/// so all screens see the same live progress, and follows up on WiGLE's
/// processing results afterwards.
@MainActor
@Observable
final class UploadCenter {
    static let shared = UploadCenter()

    /// Upload progress 0...1 per run id while sending.
    private(set) var progress: [UUID: Double] = [:]
    /// Last outcome per run id (this launch).
    private(set) var outcomes: [UUID: UploadOutcome] = [:]
    private(set) var uploadingAll = false
    private(set) var followUpRunning = false

    var wifiBlocked: Bool { AppSettings.shared.wifiOnlyUpload && NetworkPath.shared.cellularOnly }

    func state(for run: RunRecord) -> RunUploadState {
        RunUploadState.state(.init(simulated: run.simulated, transId: run.wigleTransId, csvFileName: run.csvFileName,
                                   networks: run.apDiscovered, syncError: run.syncError, progress: progress[run.id],
                                   hasKey: WigleCredentials.hasCredentials || DemoMode.isOn, wifiBlocked: wifiBlocked))
    }

    /// Uploads one run. `force` ignores the Wi-Fi-only setting (a tap on Upload now).
    @discardableResult
    func upload(_ run: RunRecord, context: ModelContext, force: Bool = true) async -> UploadOutcome {
        guard progress[run.id] == nil else { return outcomes[run.id] ?? .failed("Already uploading.") }
        if let t = run.wigleTransId { return .uploaded(transId: t) }
        if !force && wifiBlocked && !run.simulated { outcomes[run.id] = .waitingForWiFi; return .waitingForWiFi }
        progress[run.id] = 0
        let id = run.id
        let outcome: UploadOutcome
        if DemoMode.isOn {
            outcome = await demoUpload(run, context: context)
        } else {
            outcome = await RunUploader().upload(run, context: context) { p in
                Task { @MainActor in if UploadCenter.shared.progress[id] != nil { UploadCenter.shared.progress[id] = p } }
            }
        }
        progress[id] = nil
        outcomes[id] = outcome
        RunLog.note("WiGLE upload: " + outcome.logText, session: run.sessionName)
        if case .uploaded = outcome { scheduleFollowUp(context: context) }
        return outcome
    }

    /// Uploads every queued run, oldest first; stops at the first failure (offline).
    func uploadAll(context: ModelContext, force: Bool = true) async {
        guard !uploadingAll else { return }
        uploadingAll = true
        defer { uploadingAll = false }
        for run in RunUploader.pendingRuns(context: context) {
            let o = await upload(run, context: context, force: force)
            switch o {
            case .failed, .noCredentials, .waitingForWiFi: return
            default: continue
            }
        }
    }

    // MARK: Follow-up

    private var followUpTask: Task<Void, Never>?

    /// WiGLE processes uploads in the background: look again in 1, 3 and 10 minutes.
    func scheduleFollowUp(context: ModelContext) {
        followUpTask?.cancel()
        followUpTask = Task { @MainActor in
            for wait in [60, 180, 600] as [UInt64] {
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                if Task.isCancelled { return }
                if await followUp(context: context) == 0 { return }
            }
        }
    }

    /// Checks WiGLE's transaction log once. Returns how many runs still wait for results.
    @discardableResult
    func followUp(context: ModelContext) async -> Int {
        guard !followUpRunning else { return 0 }
        followUpRunning = true
        defer { followUpRunning = false }
        return await WigleFollowUp.run(context: context)
    }

    // MARK: Demo (screenshots only, -WWDemoData)

    private func demoUpload(_ run: RunRecord, context: ModelContext) async -> UploadOutcome {
        for step in 1...10 {
            try? await Task.sleep(nanoseconds: 180_000_000)
            progress[run.id] = Double(step) / 10
        }
        let id = "20261109-\(Int.random(in: 10000...99999))"
        run.wigleTransId = id
        run.syncError = nil
        run.uploadedAt = Date()
        run.wigleStatus = "P"
        run.wiglePercentDone = 35
        try? context.save()
        return .uploaded(transId: id)
    }
}

/// `-WWDemoData`: in-memory sample data for screenshots.
enum DemoMode {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-WWDemoData") }
}

extension UploadOutcome {
    var logText: String {
        switch self {
        case .uploaded(let t): return "uploaded (transaction \(t))"
        case .noCredentials: return "no WiGLE key saved"
        case .noScanFile: return "scan file missing"
        case .simulated: return "simulated run, not uploaded"
        case .waitingForWiFi: return "waiting for Wi-Fi"
        case .failed(let m): return "failed: \(m)"
        }
    }
}

/// Screenshots only: `-WWDemoData -WWScrollTo <id>` scrolls Profile / Settings to a section ("wigle", "gps").
enum DemoScroll {
    static var target: String? {
        guard DemoMode.isOn else { return nil }
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-WWScrollTo"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
}
