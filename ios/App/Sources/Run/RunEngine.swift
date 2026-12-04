import Foundation
import CoreLocation
import Observation
import SwiftData
import UIKit

/// Owns one run from Start to saved: phone GPS track, scanner rows merged and
/// geotagged, live counts, the CSV, `stats` to the scanner every 5 s, and the
/// end-of-run steps check, save and WiGLE upload (Android's WarWalkingService).
@MainActor
@Observable
final class RunEngine {
    static let shared = RunEngine()

    enum Phase: Equatable { case idle, running, saving }

    private(set) var phase: Phase = .idle
    private(set) var startedAt: Date?
    private(set) var sessionName: String?
    private(set) var accumulator: RunAccumulator?
    private(set) var track = TrackMath()
    private(set) var liveSteps: Int?
    private(set) var lastFix: PhoneFix?
    /// Sticky for the run: once a scanner says `hello.sim` (the Mac stand-in's
    /// walk or the built-in demo scanner), the whole run is Simulated.
    private(set) var simulatedScanner = false {
        didSet {
            accumulator?.simulated = simulatedScanner
            if simulatedScanner, !oldValue, phase == .running, let s = sessionName, let t = startedAt {
                ActiveRunMarker.save(session: s, startedAt: t, simulated: true)
            }
        }
    }
    private(set) var marks = 0
    /// End-of-run sentence (Android's result message), shown on the Run tab.
    var lastMessage: String?
    private(set) var lastFinishedRunID: UUID?
    /// The end-of-run sheet is up (set on Stop, cleared when the user closes it).
    var showsSummary = false
    /// The run was picked back up after iOS closed the app mid-run.
    private(set) var resumedAfterRelaunch = false
    /// The run started while the app was in the background with only While Using
    /// location: no phone GPS until the app is opened (shown on the watch too).
    private(set) var needsAppOpen = false
    /// Ask once, during the first run in front, to upgrade location to Always.
    var showsAlwaysPrompt = false

    @ObservationIgnored private var fixes: [PhoneFix] = []
    /// The scanner's own GPS track (from `status`), for simulated walks and "prefer scanner".
    @ObservationIgnored private var scannerFixes: [PhoneFix] = []
    @ObservationIgnored private var trackSidecar: FileHandle?
    @ObservationIgnored private var seqSidecar: FileHandle?
    /// The scanner session the seq tracker belongs to.
    @ObservationIgnored private var seqSession: String?
    @ObservationIgnored private var statsTicks = 0
    @ObservationIgnored private var lastScannerLinked: Bool?
    @ObservationIgnored private var lastScannerGPS: Bool?
    @ObservationIgnored private var markEvents: [MarkEvent] = []
    @ObservationIgnored private var csv: WigleCSVWriter?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private var snapshotTimer: Timer?
    @ObservationIgnored private var scannerSession: String?
    @ObservationIgnored private var awaitingSession = false
    @ObservationIgnored private var awaitingSince = Date.distantPast
    @ObservationIgnored private var lastStreetsSent: Date?
    @ObservationIgnored var container: ModelContainer?

    private let scanner: ScannerManager
    private let location: LocationTracker
    private let settings: AppSettings

    init(scanner: ScannerManager = .shared, location: LocationTracker = .shared, settings: AppSettings = .shared) {
        self.scanner = scanner
        self.location = location
        self.settings = settings
        scanner.onEvent = { [weak self] e in MainActor.assumeIsolated { self?.handle(e) } }
        scanner.onReady = { [weak self] h in MainActor.assumeIsolated { self?.scannerReady(h) } }
        location.onFix = { [weak self] loc in MainActor.assumeIsolated { self?.addFix(loc.phoneFix) } }
    }

    func attachWatch() {
        Integrations.watch.onStartRequested = { [weak self] in Task { @MainActor in self?.start(fromWatch: true) } }
        Integrations.watch.onStopRequested = { [weak self] in Task { @MainActor in await self?.stop() } }
    }

    // MARK: Derived

    var distance: Double { track.distance }
    var movingSeconds: Int { Int(track.movingSeconds) }
    var pace: Int? { RunFormat.paceSecondsPerKm(distance: distance, movingSeconds: movingSeconds) }
    var heartRate: Int? { Integrations.watch.heartRate }
    var networksTotal: Int { accumulator?.totalUnique ?? 0 }
    var newToYou: Int { accumulator?.newToYou ?? 0 }
    var liveNetworks: [LiveNetwork] { accumulator?.live ?? [] }
    func count(_ band: RadioBand) -> Int { accumulator?.count(band) ?? 0 }
    var freshFraction: Double? { phase == .running ? Integrations.coverage.freshFraction(track: fixes) : nil }

    // MARK: Map feeds (read about once a second by the maps)

    var phoneTrack: [PhoneFix] { fixes }
    var scannerTrack: [PhoneFix] { scannerFixes }
    /// The track the maps draw: the scanner's when the run is simulated (the
    /// phone isn't on the simulated walk), when you prefer the scanner's GPS,
    /// or when the phone has no fixes; else the phone's.
    var mapTrack: [PhoneFix] {
        Self.chooseTrack(phone: fixes, scanner: scannerFixes, simulated: simulatedScanner, preference: settings.gpsPreference)
    }

    nonisolated static func chooseTrack(phone: [PhoneFix], scanner: [PhoneFix], simulated: Bool,
                                        preference: GPSPreference) -> [PhoneFix] {
        guard !scanner.isEmpty else { return phone }
        if simulated || phone.isEmpty || preference == .scanner { return scanner }
        return phone
    }

    var sightings: [RunAccumulator.Sighting] { accumulator.map { Array($0.sightings.values) } ?? [] }
    /// Which GPS located the latest row.
    var lastFixSource: FixSource? { accumulator?.lastFixSource }
    var rowsByFix: (scanner: Int, phone: Int) { (accumulator?.rowsByScannerFix ?? 0, accumulator?.rowsByPhoneFix ?? 0) }

    var snapshot: RunSnapshot {
        let fresh = freshFraction // first: it notices a new run and resets route following
        let turn = phase == .running ? lastFix.flatMap { Integrations.coverage.nextTurn(at: $0) } : nil
        return RunSnapshot(phase: phase == .idle ? .idle : (phase == .running ? .running : .saving),
                    startedAt: startedAt, distance: distance, movingSeconds: movingSeconds, pace: pace,
                    heartRate: heartRate, networksTotal: networksTotal, newToYou: newToYou,
                    perBand: accumulator?.perBand ?? [:], scannerConnected: scanner.isReady,
                    scannerGPSFix: scanner.lastStatus?.gps.hasFix ?? false,
                    scannerBattery: scanner.lastStatus?.bat, freshFraction: fresh,
                    nextTurn: turn?.turn, nextTurnDistance: turn?.distance,
                    notice: phase == .running && needsAppOpen ? "Open WarWalker on your phone for GPS" : nil)
    }

    // MARK: Start

    func start(fromWatch: Bool = false) {
        guard phase == .idle else { return } // never restart a run in progress
        let now = Date()
        var name = ProtocolJSON.sessionName(for: now)
        // Never reuse a saved run's session (its CSV would be rewritten).
        if let ctx = container?.mainContext {
            var n = 2
            while Self.isSaved(session: name, context: ctx) { name = ProtocolJSON.sessionName(for: now) + "-\(n)"; n += 1 }
        }
        begin(session: name, at: now, resumed: false)
        // Step access is needed for points: ask on the first run, not only from Settings.
        if UIApplication.shared.applicationState == .active, !DemoMode.isOn {
            Task { await StepVerifier.shared.requestOnFirstRun() }
            if Self.shouldOfferAlways(authorization: location.authorization, alreadyAsked: AlwaysPrompt.asked) {
                showsAlwaysPrompt = true
            }
        }
    }

    /// The app came to the front (scene active): restart phone GPS if the run
    /// began in the background, and offer the Always upgrade once.
    func appBecameActive() {
        guard phase == .running else { return }
        if needsAppOpen {
            location.start()
            needsAppOpen = false
            RunLog.note("app opened · phone GPS on (location \(location.authorization.logText))")
            publishSnapshot()
        }
        if Self.shouldOfferAlways(authorization: location.authorization, alreadyAsked: AlwaysPrompt.asked) {
            showsAlwaysPrompt = true
        }
    }

    /// While Using covers runs started in front; Always is needed for runs the
    /// watch starts (or iOS resumes) while the app is in the background.
    nonisolated static func shouldOfferAlways(authorization: CLAuthorizationStatus, alreadyAsked: Bool) -> Bool {
        authorization == .authorizedWhenInUse && !alreadyAsked
    }

    nonisolated static func backgroundStartLacksGPS(authorization: CLAuthorizationStatus, appActive: Bool) -> Bool {
        !appActive && authorization != .authorizedAlways
    }

    private func begin(session name: String, at start: Date, resumed: Bool) {
        let now = Date()
        sessionName = name
        startedAt = start
        lastMessage = nil
        lastFinishedRunID = nil
        resumedAfterRelaunch = resumed
        marks = 0
        markEvents = []
        fixes = []
        scannerFixes = []
        track = TrackMath(splitUnitMeters: settings.unit.metersPerUnit)
        lastFix = nil
        statsTicks = 0
        lastScannerLinked = nil
        lastScannerGPS = nil
        simulatedScanner = scanner.hello?.sim == true || (resumed && ActiveRunMarker.load()?.simulated == true)
        var acc = RunAccumulator(knownBefore: loadKnownKeys())
        acc.enabledBands = settings.enabledBands
        acc.gpsPreference = settings.gpsPreference
        acc.simulated = simulatedScanner
        accumulator = acc
        let csvURL = RunFiles.url(for: RunFiles.csvFileName(session: name))
        scannerSession = nil
        seqSession = nil
        awaitingSession = false
        if resumed {
            // Keep what the CSV already holds and pick its counts back up; the
            // scanner is asked only for the seqs the sidecar doesn't list.
            if let text = try? String(contentsOf: csvURL, encoding: .utf8) {
                accumulator?.restore(WigleCSV.parseRows(text))
            }
            let loaded = ActiveRunMarker.loadSeqs(session: name)
            accumulator?.seqs = loaded.tracker
            seqSession = loaded.scannerSession
            scannerSession = loaded.scannerSession
        }
        csv = try? WigleCSVWriter(url: csvURL, header: csvHeader(), append: resumed)
        RunLog.begin(session: name)
        if resumed {
            for f in ActiveRunMarker.loadFixes(session: name) { fixes.append(f); lastFix = f; track.add(f) }
            RunLog.note("run resumed after iOS closed the app (\(fixes.count) GPS points, \(accumulator?.rowsLogged ?? 0) rows recovered); " +
                        "asking the scanner to replay from seq \(accumulator?.seqs.replayFrom ?? 0)")
        } else {
            RunLog.note("run started" + (scanner.isReady ? " · scanner linked" : " · scanner not linked") +
                        " · location \(location.authorization.logText)")
        }
        ActiveRunMarker.save(session: name, startedAt: start, simulated: simulatedScanner)
        trackSidecar = ActiveRunMarker.openFixLog(session: name, truncate: !resumed)
        seqSidecar = ActiveRunMarker.openSeqLog(session: name, truncate: !resumed)
        needsAppOpen = Self.backgroundStartLacksGPS(authorization: location.authorization,
                                                    appActive: UIApplication.shared.applicationState == .active)
        if needsAppOpen {
            RunLog.note("started with the app in the background and location \(location.authorization.logText): " +
                        "no phone GPS until WarWalker is opened (the watch says so)")
        }
        phase = .running
        UIApplication.shared.isIdleTimerDisabled = settings.keepScreenOn

        location.start()
        if let l = location.latest, now.timeIntervalSince(l.timestamp) < 30 { addFix(l.phoneFix) }
        StepVerifier.shared.startLive { [weak self] n in MainActor.assumeIsolated { self?.liveSteps = n } }

        if scanner.isReady {
            // A resumed run keeps its scanner session and asks only for the missing seqs.
            if resumed { scannerReady(scanner.hello) } else { sendSessionStart() }
        }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendStats() }
        }
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishSnapshot() }
        }
        publishSnapshot()
    }

    /// Picks a run back up after iOS closed the app mid-run (call once at launch).
    /// The track recorded so far comes from the sidecar file; the networks come
    /// back when the scanner reconnects on the same session and replays from seq 0.
    func resumeIfNeeded() {
        guard phase == .idle, let m = ActiveRunMarker.load() else { return }
        // Older than 12 h: not a run anyone is still on. Let it go.
        guard Date().timeIntervalSince(m.startedAt) < 12 * 3600 else { ActiveRunMarker.clear(); return }
        // Already saved (iOS closed the app during the post-save work): never resurrect it.
        if let ctx = container?.mainContext, Self.isSaved(session: m.session, context: ctx) {
            ActiveRunMarker.clear(session: m.session)
            return
        }
        begin(session: m.session, at: m.startedAt, resumed: true)
    }

    static func isSaved(session: String, context: ModelContext) -> Bool {
        var d = FetchDescriptor<RunRecord>(predicate: #Predicate { $0.sessionName == session })
        d.fetchLimit = 1
        return ((try? context.fetchCount(d)) ?? 0) > 0
    }

    private func csvHeader() -> String {
        var sys = utsname()
        uname(&sys)
        let machine = withUnsafeBytes(of: &sys.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        func clean(_ s: String) -> String { s.replacingOccurrences(of: ",", with: " ") }
        return WigleCSV.header(appRelease: "WarWalker-iOS-\(version)", model: clean(machine), release: UIDevice.current.systemVersion,
                               device: clean(scanner.connectedName ?? settings.pairedScannerName ?? "none"),
                               display: "iOS \(UIDevice.current.systemVersion)",
                               board: clean(scanner.hello?.model ?? "none"), brand: "Apple")
    }

    private func loadKnownKeys() -> Set<String> {
        guard let ctx = container?.mainContext else { return [] }
        let all = (try? ctx.fetch(FetchDescriptor<KnownNetwork>())) ?? []
        return Set(all.map(\.key))
    }

    // MARK: Scanner link

    private func sendSessionStart() {
        guard let name = sessionName else { return }
        scanner.send([
            .time(ts: ProtocolJSON.epochMillis()),
            settings.settingsCommand,
            .start(session: name),
        ])
        scannerSession = name
        awaitingSession = true
        awaitingSince = Date()
        if let route = Integrations.coverage.activeRoute {
            scanner.send(.route(name: route.name, points: route.points, turns: route.turns))
        }
    }

    /// Called on every (re)connection once events are subscribed.
    private func scannerReady(_ hello: HelloEvent?) {
        if hello?.sim == true, phase == .running { simulatedScanner = true }
        if phase == .running {
            RunLog.note("scanner linked (\(hello?.model ?? "unknown model"), session \(hello?.session ?? "none"))")
            lastScannerLinked = true
        }
        scanner.send([.time(ts: ProtocolJSON.epochMillis()), settings.settingsCommand])
        guard phase == .running, let name = sessionName, accumulator != nil else { return }
        switch Self.reconnectAction(helloSession: hello?.session, run: name, scannerSession: scannerSession,
                                    seqSession: seqSession, awaitingSession: awaitingSession) {
        case .replay(let hs, let reset):
            // Same session survived the drop: ask for everything we missed. If the
            // drop came before the scanner confirmed a rollover, the seqs seen so
            // far belong to its old session: start over from 0.
            if reset { resetSeqs(for: hs) }
            scannerSession = hs
            awaitingSession = false
            requestReplay()
        case .rollover:
            sendSessionStart()
        }
    }

    enum ReconnectAction: Equatable {
        /// Stay on `session`; `resetSeqs` = forget the seqs seen so far (replay from 0).
        case replay(session: String, resetSeqs: Bool)
        /// The scanner is on some other session (or unknown): send `start`.
        case rollover
    }

    /// What to do when the scanner (re)connects mid-run, from its `hello`.
    nonisolated static func reconnectAction(helloSession: String?, run: String, scannerSession: String?,
                                            seqSession: String?, awaitingSession: Bool) -> ReconnectAction {
        guard let hs = helloSession, hs == run || hs == scannerSession else { return .rollover }
        return .replay(session: hs, resetSeqs: awaitingSession || seqSession != hs)
    }

    /// Seq space restarts (new scanner session): forget the old seqs, mark the sidecar.
    private func resetSeqs(for session: String) {
        accumulator?.resetSeq()
        seqSession = session
        ActiveRunMarker.write(SeqTracker.sessionLine(session), to: seqSidecar)
    }

    private func requestReplay() {
        guard let from = accumulator?.seqs.beginReplay() else { return }
        scanner.send(.replay(from: from))
    }

    /// Records a newly processed seq (dedupe set + sidecar). False for a duplicate.
    private func accept(_ seq: Int) -> Bool {
        guard accumulator?.accept(seq: seq) == true else { return false }
        if seq > 0 { ActiveRunMarker.write(SeqTracker.line(seq: seq), to: seqSidecar) }
        return true
    }

    /// Settings > GPS changed mid-run.
    func pushGPSPreference(_ p: GPSPreference) { accumulator?.gpsPreference = p }

    /// Re-sends the e-ink settings (Settings screen calls this after a change).
    func pushSettings() {
        accumulator?.enabledBands = settings.enabledBands
        scanner.send(settings.settingsCommand)
    }

    /// Seq rules: seq restarts with each scanner session. After `start`, rows
    /// are ignored until a `status` (or `hello`) confirms the scanner is on our
    /// session, so late rows from its previous session can't poison the seq
    /// set used for de-duplication and `replay`.
    private func handle(_ event: ScannerEvent) {
        guard phase == .running, accumulator != nil else { return }
        // Until a session is agreed (a `start` sent, or `hello` on reconnect) the
        // phone can't tell whose seqs these are: wait for scannerReady.
        if scannerSession == nil && !awaitingSession { return }
        switch event {
        case .hello(let h):
            if h.sim == true { simulatedScanner = true }
            if let hs = h.session, hs == sessionName, awaitingSession { awaitingSession = false; resetSeqs(for: hs) }
            return
        case .status(let s):
            if s.gps.hasFix, let la = s.gps.lat, let lo = s.gps.lon {
                let t = Date(timeIntervalSince1970: TimeInterval(s.ts) / 1000)
                if t > (scannerFixes.last?.timestamp ?? .distantPast) {
                    scannerFixes.append(PhoneFix(timestamp: t, lat: la, lon: lo, alt: s.gps.alt ?? 0, accuracy: s.gps.acc ?? 10))
                }
            }
            if lastScannerGPS != s.gps.hasFix {
                if lastScannerGPS != nil { RunLog.note(s.gps.hasFix ? "scanner GPS fix (\(s.gps.sats) sats)" : "scanner GPS lost its fix") }
                lastScannerGPS = s.gps.hasFix
            }
            if awaitingSession {
                if let sess = s.session, sess == sessionName {
                    awaitingSession = false
                    resetSeqs(for: sess)
                } else if Date().timeIntervalSince(awaitingSince) > 10, let sess = s.session {
                    // The scanner keeps its own session (it ignored `start`): follow it
                    // rather than dropping its rows for the whole run, and fetch what it already logged.
                    scannerSession = sess
                    awaitingSession = false
                    resetSeqs(for: sess)
                    _ = accept(s.seq)
                    requestReplay()
                    return
                }
            } else if let sess = s.session, sess != scannerSession {
                // The scanner left our session (e.g. it rebooted): roll it back onto ours.
                sendSessionStart()
                return
            }
            if !awaitingSession {
                // Statuses are never logged or replayed: a received one is present.
                _ = accept(s.seq)
                if let from = accumulator?.seqs.noteStatus() {
                    RunLog.note("replay left gaps (first missing seq \(from + 1)); asking again")
                    scanner.send(.replay(from: from))
                }
            }
            return
        default:
            break
        }
        guard !awaitingSession, let seq = event.seq else { return }
        accumulator?.seqs.noteRow(seq)
        guard accept(seq) else { return }
        switch event {
        case .wifi, .ble:
            let f = fixes
            if let row = accumulator?.ingest(event, phoneFixAt: { Self.nearestFix(f, to: $0) }) {
                csv?.append(row)
            }
        case .mark(let m):
            markEvents.append(m)
            marks += 1
        default:
            break
        }
    }

    /// The phone fix closest in time to `date`, within RunAccumulator.maxFixAge.
    nonisolated static func nearestFix(_ fixes: [PhoneFix], to date: Date) -> PhoneFix? {
        guard !fixes.isEmpty else { return nil }
        var lo = 0, hi = fixes.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if fixes[mid].timestamp < date { lo = mid + 1 } else { hi = mid }
        }
        var best: PhoneFix?
        for i in [lo - 1, lo] where i >= 0 && i < fixes.count {
            let f = fixes[i]
            let dt = abs(f.timestamp.timeIntervalSince(date))
            if dt <= RunAccumulator.maxFixAge, best == nil || dt < abs(best!.timestamp.timeIntervalSince(date)) {
                best = f
            }
        }
        return best
    }

    private func addFix(_ fix: PhoneFix) {
        guard phase == .running else { return }
        if let last = fixes.last, fix.timestamp <= last.timestamp { return }
        fixes.append(fix)
        lastFix = fix
        track.add(fix)
        ActiveRunMarker.append(fix, to: trackSidecar)
    }

    private func sendStats() {
        guard phase == .running else { return }
        statsTicks += 1
        let linked = scanner.isReady
        if lastScannerLinked != nil && lastScannerLinked != linked && !linked { RunLog.note("scanner link lost (\(scanner.state.label))") }
        lastScannerLinked = linked
        // Once a minute: a gap that no replay is filling (a dropped notification) is asked for.
        if statsTicks % 12 == 6, linked, !awaitingSession, let seqs = accumulator?.seqs,
           seqs.replay == nil, Self.gapWorthReplaying(seqs) {
            RunLog.note("missing scanner rows from seq \(seqs.firstMissing); asking for a replay")
            requestReplay()
        }
        if statsTicks % 12 == 0 {
            let age = lastFix.map { Int(Date().timeIntervalSince($0.timestamp)) }
            RunLog.note("heartbeat · \(networksTotal) networks · \(accumulator?.rowsLogged ?? 0) rows · phone GPS " +
                        (age.map { "\($0) s ago" } ?? "none") + " · scanner " + (linked ? "linked" : "not linked") +
                        " · app " + (UIApplication.shared.applicationState == .background ? "in background" : "in front"))
        }
        var stats = StatsCommand(dist: distance.rounded(), moving: movingSeconds, pace: pace, hr: heartRate,
                                 fresh: freshFraction, newNets: newToYou)
        // The phone's fix, for a scanner with no GPS of its own (display only, never in rows).
        stats.setPosition(lat: lastFix?.lat, lon: lastFix?.lon, acc: lastFix?.accuracy,
                          age: lastFix.map { Date().timeIntervalSince($0.timestamp) })
        scanner.send(.stats(stats))
        if let fix = lastFix, lastStreetsSent.map({ Date().timeIntervalSince($0) > 60 }) ?? true,
           let streets = Integrations.coverage.streets(near: fix) {
            let fitted = StreetsBudget.fit(scanned: streets.scanned, fresh: streets.fresh)
            scanner.send(.streets(scanned: fitted.scanned, fresh: fitted.fresh))
            lastStreetsSent = Date()
        }
    }

    /// A gap well behind the newest seq (not just rows still in flight).
    nonisolated static func gapWorthReplaying(_ seqs: SeqTracker) -> Bool {
        seqs.hasGaps && seqs.maxSeen - seqs.firstMissing >= 5
    }

    private func publishSnapshot() {
        Integrations.watch.publish(snapshot)
    }

    // MARK: Stop

    func stop() async {
        guard phase == .running, let start = startedAt, let name = sessionName, let acc = accumulator else { return }
        // The save, upload and Health/Strava hooks can take a while; a watch stop
        // happens with the app in the background, so keep iOS from suspending it.
        var bgTask = UIBackgroundTaskIdentifier.invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "WarWalker save run") {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        defer { if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) } }
        phase = .saving
        showsSummary = true
        UIApplication.shared.isIdleTimerDisabled = false
        RunLog.note("run stopped · \(acc.totalUnique) networks · \(acc.rowsLogged) rows (\(acc.rowsByScannerFix) by scanner GPS, \(acc.rowsByPhoneFix) by phone GPS) · \(acc.rowsDropped) dropped without location")
        try? trackSidecar?.close()
        trackSidecar = nil
        try? seqSidecar?.close()
        seqSidecar = nil
        needsAppOpen = false
        statsTimer?.invalidate(); statsTimer = nil
        snapshotTimer?.invalidate(); snapshotTimer = nil
        scanner.send(.stop)
        location.stop()
        let sensorSteps = StepVerifier.shared.stopLive()
        csv?.close()
        let csvURL = csv?.url
        csv = nil
        publishSnapshot()

        let end = Date()
        let stepCheck = await StepVerifier.shared.check(from: start, to: end,
                                                        protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
        var verified: Int?
        if case .steps(let n) = stepCheck { verified = n }
        if stepCheck == .locked { RunLog.note("Apple Health is locked (phone locked): steps are checked on the next unlock") }
        var message = "Couldn't save this run."
        var finishedID: UUID?

        if let ctx = container?.mainContext {
            let keepCsv = csvURL != nil && acc.totalUnique > 0
            if !keepCsv, let u = csvURL { try? FileManager.default.removeItem(at: u) }
            // A simulated walk happens on the Mac, not where the phone is: keep the scanner's track.
            let savedFixes = simulatedScanner && !scannerFixes.isEmpty && track.distance < 50 ? scannerFixes : fixes
            let sketch = RouteCodec.downsample(savedFixes.map { (lat: $0.lat, lon: $0.lon) }, maxPoints: 300)
            let run = RunRecord(
                sessionName: name, startTime: start, endTime: end,
                stepsCounted: verified ?? 0, stepSource: verified == nil ? .none : .healthKit,
                sensorSteps: sensorSteps, apDiscovered: acc.totalUnique,
                wifi24: acc.count(.ghz24), wifi5: acc.count(.ghz5), wifi6: acc.count(.ghz6), ble: acc.count(.ble),
                newToYou: acc.newToYou, rowsLogged: acc.rowsLogged, rowsDropped: acc.rowsDropped,
                distanceMeters: savedFixes == fixes ? track.distance : TrackMath.distance(of: savedFixes),
                movingSeconds: Int(track.movingSeconds),
                elevationGain: track.elevationGain, routePoints: RouteCodec.encode(sketch),
                csvFileName: keepCsv ? csvURL?.lastPathComponent : nil,
                scannerName: scanner.connectedName ?? settings.pairedScannerName, scannerModel: scanner.hello?.model,
                simulated: simulatedScanner)
            run.logFileName = RunLog.fileName(session: name)
            run.stepsPending = stepCheck == .locked
            ctx.insert(run)
            for f in savedFixes {
                let p = TrackPoint(timestamp: f.timestamp, lat: f.lat, lon: f.lon, alt: f.alt,
                                   horizontalAccuracy: f.accuracy, speed: -1)
                p.run = run
                ctx.insert(p)
            }
            for s in acc.sightings.values {
                let n = NetworkSighting(key: s.key, mac: s.mac, name: s.name, band: s.band, bestRSSI: s.bestRSSI,
                                        lat: s.lat, lon: s.lon, firstSeen: s.firstSeen, authMode: s.authMode,
                                        channel: s.channel, isNewToYou: s.isNew)
                let est = s.estimate
                n.estLat = est.lat
                n.estLon = est.lon
                n.lastSeen = s.lastSeen
                n.sightingCount = s.count
                n.observationsData = TargetEstimator.encode(s.observations)
                n.run = run
                ctx.insert(n)
                // Simulated networks never count as "known": they don't exist.
                if s.isNew && !simulatedScanner { ctx.insert(KnownNetwork(key: s.key, firstSeen: s.firstSeen)) }
            }
            for m in markEvents {
                let mk = RunMark(timestamp: Date(timeIntervalSince1970: TimeInterval(m.ts) / 1000), lat: m.lat, lon: m.lon)
                mk.run = run
                ctx.insert(mk)
            }
            do {
                try ctx.save()
                // Saved: from here on a relaunch must never pick this run back up.
                ActiveRunMarker.clear(session: name)
            } catch {
                RunLog.note("saving the run failed: \(error.localizedDescription)")
            }
            finishedID = run.id
            lastFinishedRunID = run.id

            Integrations.coverage.runDidFinish(run)
            // WiGLE first, so the end-of-run sheet shows the upload right away;
            // the Health and Strava hooks (Health waits up to 20 s for the watch) follow.
            if !keepCsv {
                message = "Run saved. No networks were found, so there was nothing to upload."
            } else if run.simulated {
                message = UploadOutcome.simulated.message(networks: run.apDiscovered)
            } else if settings.autoUpload {
                message = await UploadCenter.shared.upload(run, context: ctx, force: false).message(networks: run.apDiscovered)
            } else {
                message = "Run saved. Upload it to WiGLE from History when you're ready."
            }
            var extras: [String] = []
            let points = run.track.sorted { $0.timestamp < $1.timestamp }
            for hook in Integrations.finishHooks {
                if let s = await hook.runDidFinish(run, track: points, context: ctx) { extras.append(s) }
            }
            if !extras.isEmpty { message += " " + extras.joined(separator: " ") }
            if run.stepsPending { message += " Steps are checked with Apple Health when you unlock your phone." }
        }

        if container == nil { ActiveRunMarker.clear(session: name) }
        lastFinishedRunID = finishedID
        lastMessage = message
        RunLog.note("saved: " + message)
        RunLog.end()
        resumedAfterRelaunch = false
        phase = .idle
        accumulator = nil
        startedAt = nil
        sessionName = nil
        fixes = []
        publishSnapshot()
    }
}

/// The one-time "Always" location explanation (shares its flag with the GPS card's banner).
enum AlwaysPrompt {
    static let key = "askedAlwaysLocation"
    static var asked: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static let title = "Let watch-started runs use GPS?"
    static let message = "Location is set to While Using. That works for runs you start here, but a run started from your watch (or picked back up after iOS closed WarWalker) gets no phone GPS until you open the app. Choose \"Change to Always Allow\" on the next screen so every run records its route."
}

// MARK: - Screenshots only

extension RunEngine {
    /// `-WWDemoSummary`: opens the end-of-run sheet on a sample run.
    func showSummaryForDemo(_ id: UUID) {
        guard DemoMode.isOn else { return }
        lastFinishedRunID = id
        showsSummary = true
    }

    /// `-WWDemoRun` (see DemoRun): makes the run look like it started `seconds`
    /// ago with `steps` counted. Never called outside the demo.
    func backdateStartForDemo(by seconds: TimeInterval, steps: Int) {
        guard phase == .running, DemoRun.isActive else { return }
        startedAt = startedAt?.addingTimeInterval(-seconds)
        liveSteps = steps
        // DemoRun feeds rows straight in, with no scanner to agree a session with:
        // treat the run's own session as agreed so `handle` accepts them.
        scannerSession = sessionName
        awaitingSession = false
    }
}
