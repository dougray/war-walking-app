import Foundation
import CoreLocation

/// Settings > Scanner > "Try a demo scanner": a scanner built into the app, for
/// trying WarWalker (and for App Review) without the Raspberry Pi. It is the Mac
/// stand-in's "Simulate walk" (`WalkSimulator`: a block loop in downtown Austin,
/// ~420 made-up access points and ~160 BLE devices, all with locally
/// administered MACs) speaking protocol v1: `hello` with `sim: true`, a session
/// log with seqs and `replay`, `status` every 2 s with the walk's GPS, rows on a
/// 3 s scan cycle, `ended` on `stop`.
///
/// Because `hello.sim` is true, every run made with it is Simulated: never
/// uploaded to WiGLE or Strava, never saved to Apple Health, never counted in
/// streaks, points, street coverage or known networks.
///
/// This struct is the scanner's brain (pure, testable); `ScannerManager` runs it
/// on a timer and moves its events and the phone's commands through the same
/// newline-JSON framing the Bluetooth link uses.
struct DemoScannerCore {
    static let model = "demo"
    static let displayName = "Demo scanner"

    private(set) var simulator = WalkSimulator()
    private(set) var log: ScannerSessionLog?
    private(set) var eink = EinkSettings.default
    private(set) var battery = 92
    private var clockOffset: TimeInterval = 0
    private var ticks = 0
    /// Last emitted row per network (Pi rule: again only after moving >= 25 m or a >= 6 dB stronger signal).
    private var lastRow: [String: (lat: Double, lon: Double, rssi: Int)] = [:]

    init(now: Date = Date()) {
        log = ScannerSessionLog(session: ProtocolJSON.sessionName(for: now), startedAt: now) // like the Pi at boot
    }

    var hello: HelloEvent {
        HelloEvent(fw: "demo", model: Self.model, bands: ["2.4", "5", "6", "ble"], gps: true, compass: false,
                   session: log?.session, sim: true)
    }

    var gps: GPSFix {
        let p = simulator.current
        return GPSFix(fix: 3, sats: 9, lat: p.lat, lon: p.lon, alt: 162, acc: 4, hdop: 0.9,
                      speed: simulator.speed, course: simulator.course)
    }

    /// The walk's position as a phone fix (the phone's GPS follows the demo walk while it is on).
    func location(at date: Date) -> CLLocation {
        let p = simulator.current
        return CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), altitude: 162,
                          horizontalAccuracy: 4, verticalAccuracy: 4, course: simulator.course, courseAccuracy: 5,
                          speed: simulator.speed, speedAccuracy: 0.3, timestamp: date)
    }

    // MARK: Commands from the phone

    mutating func handle(_ cmd: ScannerCommand, now: Date = Date()) -> [ScannerEvent] {
        switch cmd {
        case .start(let s):
            if log?.session != s { log = ScannerSessionLog(session: s, startedAt: now); lastRow = [:] }
            return [status(now: now)] // confirms the session so the phone stops holding rows
        case .stop:
            guard var l = log else { return [] }
            let ended = l.append(.ended(EndedEvent(seq: 0, session: l.session, rows: l.rows, file: nil)))
            log = nil
            return [ended]
        case .replay(let from):
            return log?.replay(from: from) ?? []
        case .settings(let s):
            eink = s
            return []
        case .time(let ts):
            clockOffset = Date(timeIntervalSince1970: TimeInterval(ts) / 1000).timeIntervalSince(now)
            if abs(clockOffset) < 2 { clockOffset = 0 }
            return []
        case .route, .streets, .stats:
            return [] // drawn on the Pi's e-ink screen; the demo has none
        }
    }

    // MARK: Time passing

    mutating func status(now: Date = Date()) -> ScannerEvent {
        let s = StatusEvent(seq: 0, ts: ProtocolJSON.epochMillis(now.addingTimeInterval(clockOffset)), bat: battery,
                            charging: false, gps: gps, heading: simulator.course, radios: log?.radios ?? [:],
                            adapter: true, rows: log?.rows ?? 0, session: log?.session, page: "compass")
        guard var l = log else { return .status(s) }
        let stamped = l.stampUnlogged(.status(s)) // a seq, but never logged or replayed
        log = l
        return stamped
    }

    /// Walks `seconds` further; every third tick is a scan cycle that returns rows.
    mutating func tick(seconds: Double = 1, now: Date = Date()) -> [ScannerEvent] {
        simulator.advance(seconds: seconds)
        ticks += 1
        if ticks % 180 == 0, battery > 20 { battery -= 1 }
        guard log != nil, ticks % 3 == 0 else { return [] }
        let heard = simulator.audible()
        let fix = gps
        guard let lat = fix.lat, let lon = fix.lon else { return [] }
        let ts = ProtocolJSON.epochMillis(now.addingTimeInterval(clockOffset))
        var out: [ScannerEvent] = []
        for (ap, rssi) in heard.aps where eink.bandEnabled(ap.band) && shouldEmit("w|" + ap.bssid, lat, lon, rssi) {
            out.append(emit(.wifi(WifiEvent(seq: 0, ts: ts, bssid: ap.bssid, ssid: ap.ssid, auth: ap.auth,
                                           freq: WifiChannel.frequency(channel: ap.channel, band: ap.band), ch: ap.channel,
                                           rssi: rssi, lat: lat, lon: lon, alt: fix.alt, acc: fix.acc))))
        }
        if eink.bandEnabled(.ble) {
            for (dev, rssi) in heard.bles where shouldEmit("b|" + dev.mac, lat, lon, rssi) {
                out.append(emit(.ble(BleEvent(seq: 0, ts: ts, mac: dev.mac, name: dev.name, rssi: rssi, mfr: dev.mfr,
                                              lat: lat, lon: lon, alt: fix.alt, acc: fix.acc))))
            }
        }
        return out
    }

    private mutating func emit(_ e: ScannerEvent) -> ScannerEvent {
        guard var l = log else { return e }
        let stamped = l.append(e)
        log = l
        return stamped
    }

    private mutating func shouldEmit(_ key: String, _ lat: Double, _ lon: Double, _ rssi: Int) -> Bool {
        if let prev = lastRow[key], WalkSimulator.distance((prev.lat, prev.lon), (lat, lon)) < 25, rssi < prev.rssi + 6 {
            return false
        }
        lastRow[key] = (lat, lon, rssi)
        return true
    }
}
