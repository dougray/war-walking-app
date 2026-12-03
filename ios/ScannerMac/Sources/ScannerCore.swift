import Foundation
import Observation
import CoreLocation

/// The stand-in scanner's brain: protocol v1 sessions (seq, event log,
/// replay), real CoreWLAN scans or a simulated walk, `status` every 2 s,
/// the phone's commands, a per-session WigleWifi CSV + JSONL event log, and
/// the state the e-ink preview draws.
@Observable
final class ScannerCore {
    enum Mode: String, CaseIterable, Identifiable {
        case real = "Real Wi-Fi scan"
        case simulate = "Simulate walk"
        var id: String { rawValue }
    }

    enum Page: String, CaseIterable, Identifiable {
        case compass, map, trip, radios
        var id: String { rawValue }
        var title: String {
            switch self {
            case .compass: return "Compass"
            case .map: return "Map"
            case .trip: return "Trip computer"
            case .radios: return "Satellites & radios"
            }
        }
    }

    struct RowLog: Identifiable {
        let id = UUID()
        var kind: String
        var mac: String
        var name: String
        var detail: String
        var rssi: Int
        var located: Bool
    }

    static let firmware = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"

    var mode: Mode = .simulate { didSet { modeChanged(from: oldValue) } }
    var page: Page = .compass
    private(set) var log: ScannerSessionLog?
    private(set) var gps = GPSFix(fix: 0, sats: 0)
    private(set) var heading: Double?
    private(set) var battery: Int?
    private(set) var charging = false
    private(set) var recentRows: [RowLog] = []
    private(set) var commandLog: [String] = []
    private(set) var wifiNote: String?
    private(set) var linkText = ""
    private(set) var subscribers = 0
    private(set) var lastCSV: URL?

    // From the phone
    private(set) var stats: StatsCommand?
    private(set) var route: (name: String, points: Polyline, turns: [RouteTurn])?
    private(set) var streets: (scanned: [Polyline], fresh: [Polyline])?
    private(set) var eink = EinkSettings.default
    private(set) var clockOffset: TimeInterval = 0
    private(set) var track: [(lat: Double, lon: Double)] = []

    // For the e-ink map and radios page (like the Pi's app.py)
    /// Networks found with a fix in the last 90 s: where, and whether new this session.
    private(set) var recentNets: [(t: Date, lat: Double, lon: Double, new: Bool)] = []
    /// Networks heard in the latest scan cycle, per band.
    private(set) var lastScan: [String: Int] = ["2.4": 0, "5": 0, "6": 0, "ble": 0]

    @ObservationIgnored let server: PeripheralServer
    @ObservationIgnored private let location = MacLocation()
    @ObservationIgnored private var simulator = WalkSimulator()
    @ObservationIgnored private var csv: WigleCSVWriter?
    @ObservationIgnored private var eventFile: FileHandle?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var scanning = false
    /// Last emitted row per network: emit again only on first sighting, after
    /// moving >= 25 m, a >= 6 dB stronger signal, or first gaining a fix (Pi rule).
    @ObservationIgnored private var lastRow: [String: (lat: Double?, lon: Double?, rssi: Int)] = [:]

    init() {
        let suffix = Self.stableSuffix()
        server = PeripheralServer(localName: ScannerUUID.localNamePrefix + suffix)
        server.helloProvider = { [unowned self] in self.hello }
        server.onCommand = { [unowned self] in self.handle($0) }
        server.onSubscribe = { [unowned self] in self.server.send(.hello(self.hello)) }
        server.onStateChange = { [unowned self] in self.linkText = self.server.stateText; self.subscribers = self.server.subscriberCount }
        location.onChange = { [unowned self] in self.updateRealFix() }
        startSession(ProtocolJSON.sessionName(for: Date())) // like the Pi at boot
        timers.append(Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.sendStatus() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() })
        timers.append(Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in self?.realScan() })
        modeChanged(from: .real)
    }

    var localName: String { server.localName }
    var now: Date { Date().addingTimeInterval(clockOffset) }

    var hello: HelloEvent {
        HelloEvent(fw: Self.firmware, model: "mac-standin",
                   bands: mode == .simulate ? ["2.4", "5", "6", "ble"] : ["2.4", "5", "6"],
                   gps: true, compass: false, session: log?.session, sim: mode == .simulate ? true : nil)
    }

    private static func stableSuffix() -> String {
        let key = "scannerSuffix"
        if let s = UserDefaults.standard.string(forKey: key) { return s }
        let s = String(format: "%04X", Int.random(in: 0...0xFFFF))
        UserDefaults.standard.set(s, forKey: key)
        return s
    }

    // MARK: Sessions

    static var sessionsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("WarWalkerScannerMac/sessions", isDirectory: true)
    }

    func startSession(_ name: String) {
        closeFiles()
        log = ScannerSessionLog(session: name, startedAt: now)
        lastRow = [:]
        track = []
        recentRows = []
        recentNets = []
        let dir = Self.sessionsDirectory.appendingPathComponent(name, isDirectory: true)
        let header = WigleCSV.header(appRelease: "WarWalker-MacScanner-\(Self.firmware)", model: "Mac", release: ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: ",", with: " "),
                                     device: localName, display: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: ",", with: " "))",
                                     board: "mac-standin", brand: "Apple")
        csv = try? WigleCSVWriter(url: dir.appendingPathComponent("WigleWifi_\(name).csv"), header: header)
        lastCSV = csv?.url
        let events = dir.appendingPathComponent("events.jsonl")
        FileManager.default.createFile(atPath: events.path, contents: nil)
        eventFile = try? FileHandle(forWritingTo: events)
        sendStatus() // tells the phone which session we're on now
    }

    func stopSession() {
        guard var l = log else { return }
        let ended = l.append(.ended(EndedEvent(seq: 0, session: l.session, rows: l.rows, file: csv?.url.lastPathComponent)))
        log = l
        persist(ended)
        server.send(ended)
        closeFiles()
        log = nil
    }

    private func closeFiles() {
        csv?.close(); csv = nil
        try? eventFile?.close(); eventFile = nil
    }

    private func persist(_ e: ScannerEvent) {
        guard let f = eventFile, var data = try? ProtocolJSON.encode(e) else { return }
        data.append(LineFraming.newline)
        f.write(data)
    }

    /// Logs (stamps seq), persists, writes CSV and notifies one row/mark/ended.
    private func emit(_ event: ScannerEvent) {
        guard var l = log else { return }
        let e = l.append(event)
        log = l
        persist(e)
        server.send(e)
    }

    // MARK: Commands from the phone

    private func handle(_ cmd: ScannerCommand) {
        commandLog.insert("\(Self.timeFormatter.string(from: Date()))  \(Self.describe(cmd))", at: 0)
        if commandLog.count > 60 { commandLog.removeLast() }
        switch cmd {
        case .start(let s):
            if log?.session != s { startSession(s) } // roll over to the phone's session (no `ended` for the old one)
            else { sendStatus() } // already on it: confirm anyway so the phone stops holding rows
        case .stop:
            stopSession()
        case .replay(let from):
            for e in log?.replay(from: from) ?? [] { server.send(e) }
        case .route(let n, let p, let t):
            route = (n, p, t)
            page = .map
        case .streets(let s, let f):
            streets = (s, f)
        case .stats(let s):
            stats = s
        case .settings(let s):
            eink = s
        case .time(let ts):
            clockOffset = Date(timeIntervalSince1970: TimeInterval(ts) / 1000).timeIntervalSince(Date())
            if abs(clockOffset) < 2 { clockOffset = 0 }
        }
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    static func describe(_ c: ScannerCommand) -> String {
        switch c {
        case .start(let s): return "start \(s)"
        case .stop: return "stop"
        case .replay(let f): return "replay from \(f)"
        case .route(let n, let p, let t): return "route \"\(n)\" (\(p.count) points, \(t.count) turns)"
        case .streets(let s, let f): return "streets (\(s.count) scanned, \(f.count) fresh)"
        case .stats(let s): return "stats \(Int(s.dist)) m, \(s.moving) s, new \(s.newNets)"
        case .settings(let s): return "settings flip=\(s.flip) units=\(s.units ?? "-") fields=\(s.fields.count)"
        case .time(let ts): return "time \(ts)"
        }
    }

    // MARK: Status

    private func sendStatus() {
        let b = MacBattery.read()
        if mode == .real { battery = b.percent; charging = b.charging }
        let status = StatusEvent(seq: 0, ts: ProtocolJSON.epochMillis(now), bat: battery, charging: charging, gps: gps,
                                 heading: heading, radios: log?.radios ?? [:], adapter: true, rows: log?.rows ?? 0,
                                 session: log?.session, page: page.rawValue)
        if var l = log {
            let stamped = l.stampUnlogged(.status(status)) // seq, but not logged or replayed
            log = l
            server.send(stamped)
        } else {
            server.send(.status(status))
        }
        subscribers = server.subscriberCount
        linkText = server.stateText
    }

    // MARK: Modes

    private func modeChanged(from old: Mode) {
        lastRow = [:]
        if mode == .real {
            location.start()
            wifiNote = nil
            updateRealFix()
            realScan()
        } else {
            location.stop()
            battery = 87; charging = false
        }
        // Tell a connected phone right away (it marks the run as simulated).
        server.send(.hello(hello))
    }

    private func updateRealFix() {
        guard mode == .real else { return }
        if let l = location.latest, Date().timeIntervalSince(l.timestamp) < 120 {
            gps = GPSFix(fix: l.verticalAccuracy > 0 ? 3 : 2, sats: 0, lat: l.coordinate.latitude, lon: l.coordinate.longitude,
                         alt: l.altitude, acc: l.horizontalAccuracy, hdop: nil,
                         speed: l.speed >= 0 ? l.speed : nil, course: l.course >= 0 ? l.course : nil)
            heading = l.course >= 0 ? l.course : heading
            appendTrack(l.coordinate.latitude, l.coordinate.longitude)
        } else {
            gps = GPSFix(fix: 0, sats: 0)
        }
        if location.denied {
            wifiNote = "Location is off for this app, so macOS hides BSSIDs. Allow it in System Settings > Privacy & Security > Location Services, or use Simulate walk."
        }
    }

    private func appendTrack(_ lat: Double, _ lon: Double) {
        if let last = track.last, WalkSimulator.distance(last, (lat, lon)) < 5 { return }
        track.append((lat, lon))
        if track.count > 2000 { track.removeFirst(track.count - 2000) }
    }

    private func tick() {
        guard mode == .simulate else { return }
        simulator.advance(seconds: 1)
        let p = simulator.current
        heading = simulator.course
        gps = GPSFix(fix: 3, sats: 9, lat: p.lat, lon: p.lon, alt: 162, acc: 4, hdop: 0.9, speed: simulator.speed,
                     course: heading)
        appendTrack(p.lat, p.lon)
        if Int(Date().timeIntervalSince1970) % 120 == 0, let b = battery, b > 5 { battery = b - 1 }
        guard log != nil, Int(Date().timeIntervalSince1970) % 3 == 0 else { return } // a scan cycle every 3 s
        let heard = simulator.audible()
        let enabled = eink
        var scan: [String: Int] = ["2.4": 0, "5": 0, "6": 0, "ble": 0]
        for (ap, _) in heard.aps where enabled.bandEnabled(ap.band) { scan[ap.band.rawValue, default: 0] += 1 }
        if enabled.bandEnabled(.ble) { scan["ble"] = heard.bles.count }
        lastScan = scan
        for (ap, rssi) in heard.aps where enabled.bandEnabled(ap.band) {
            emitWifi(ScannedNetwork(bssid: ap.bssid, ssid: ap.ssid, auth: ap.auth,
                                    freq: WifiChannel.frequency(channel: ap.channel, band: ap.band),
                                    channel: ap.channel, rssi: rssi))
        }
        if enabled.bandEnabled(.ble) {
            for (dev, rssi) in heard.bles { emitBle(mac: dev.mac, name: dev.name, rssi: rssi, mfr: dev.mfr) }
        }
    }

    private func realScan() {
        guard mode == .real, log != nil, !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = WifiScanner.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                guard self.mode == .real else { return }
                var scan: [String: Int] = ["2.4": 0, "5": 0, "6": 0, "ble": 0]
                for n in result.networks { if let b = RadioBand.wifi(freq: n.freq) { scan[b.rawValue, default: 0] += 1 } }
                self.lastScan = scan
                if let e = result.error { self.wifiNote = "Wi-Fi scan failed: \(e)" }
                else if result.networks.isEmpty && result.hiddenBSSIDs > 0 {
                    self.wifiNote = "Saw \(result.hiddenBSSIDs) networks but macOS hid their BSSIDs. Allow Location for this app, or use Simulate walk."
                } else if !self.location.denied { self.wifiNote = nil }
                for n in result.networks {
                    guard let band = RadioBand.wifi(freq: n.freq), self.eink.bandEnabled(band) else { continue }
                    self.emitWifi(n)
                }
            }
        }
    }

    // MARK: Rows

    private var fixFields: (lat: Double?, lon: Double?, alt: Double?, acc: Double?) {
        gps.hasFix ? (gps.lat, gps.lon, gps.alt, gps.acc) : (nil, nil, nil, nil)
    }

    private func shouldEmit(key: String, rssi: Int) -> Bool {
        let f = fixFields
        guard let prev = lastRow[key] else { return true }
        if prev.lat == nil && f.lat != nil { return true }
        if let a = prev.lat, let b = prev.lon, let c = f.lat, let d = f.lon,
           WalkSimulator.distance((a, b), (c, d)) >= 25 { return true }
        return rssi >= prev.rssi + 6
    }

    private func emitWifi(_ n: ScannedNetwork) {
        let key = "w|" + n.bssid
        guard shouldEmit(key: key, rssi: n.rssi) else { return }
        let f = fixFields
        let isNew = lastRow[key] == nil
        lastRow[key] = (f.lat, f.lon, n.rssi)
        if let lat = f.lat, let lon = f.lon {
            let cutoff = Date().addingTimeInterval(-90)
            recentNets.removeAll { $0.t < cutoff }
            recentNets.append((Date(), lat, lon, isNew))
            if recentNets.count > 40 { recentNets.removeFirst(recentNets.count - 40) }
        }
        let ts = ProtocolJSON.epochMillis(now)
        emit(.wifi(WifiEvent(seq: 0, ts: ts, bssid: n.bssid, ssid: n.ssid, auth: n.auth, freq: n.freq, ch: n.channel,
                             rssi: n.rssi, lat: f.lat, lon: f.lon, alt: f.alt, acc: f.acc)))
        if let lat = f.lat, let lon = f.lon {
            csv?.append(WigleRow(mac: n.bssid, ssid: n.ssid, authMode: n.auth, firstSeen: now, channel: n.channel,
                                 rssi: n.rssi, lat: lat, lon: lon, alt: f.alt ?? 0, accuracy: f.acc ?? 0, type: .wifi, frequency: n.freq))
        }
        addRecent(RowLog(kind: RadioBand.wifi(freq: n.freq)?.label ?? "Wi-Fi", mac: n.bssid, name: n.ssid,
                         detail: "ch \(n.channel) \(n.auth)", rssi: n.rssi, located: f.lat != nil))
    }

    private func emitBle(mac: String, name: String, rssi: Int, mfr: Int?) {
        let key = "b|" + mac
        guard shouldEmit(key: key, rssi: rssi) else { return }
        let f = fixFields
        lastRow[key] = (f.lat, f.lon, rssi)
        emit(.ble(BleEvent(seq: 0, ts: ProtocolJSON.epochMillis(now), mac: mac, name: name, rssi: rssi, mfr: mfr,
                           lat: f.lat, lon: f.lon, alt: f.alt, acc: f.acc)))
        if let lat = f.lat, let lon = f.lon {
            csv?.append(WigleRow(mac: mac, ssid: name, authMode: WigleCSV.bleAuthMode, firstSeen: now, channel: 0,
                                 rssi: rssi, lat: lat, lon: lon, alt: f.alt ?? 0, accuracy: f.acc ?? 0, type: .ble, mfgrId: mfr))
        }
        addRecent(RowLog(kind: "BLE", mac: mac, name: name, detail: mfr.map { "mfr \($0)" } ?? "", rssi: rssi, located: f.lat != nil))
    }

    private func addRecent(_ r: RowLog) {
        recentRows.insert(r, at: 0)
        if recentRows.count > 150 { recentRows.removeLast(recentRows.count - 150) }
    }

    /// The scanner's MARK button.
    func mark() {
        emit(.mark(MarkEvent(seq: 0, ts: ProtocolJSON.epochMillis(now), lat: gps.lat, lon: gps.lon)))
    }

    func newSession() { startSession(ProtocolJSON.sessionName(for: now)) }

    func nextPage(_ step: Int) {
        let all = Page.allCases
        let i = all.firstIndex(of: page) ?? 0
        page = all[(i + step + all.count) % all.count]
    }

    /// Next turn on the phone's route (straight-line distance, like the Pi).
    var nextTurn: (turn: RouteTurn, meters: Double)? {
        guard let turns = route?.turns, let lat = gps.lat, let lon = gps.lon else { return nil }
        return turns.map { ($0, WalkSimulator.distance((lat, lon), ($0.lat, $0.lon))) }.min { $0.1 < $1.1 }
    }
}
