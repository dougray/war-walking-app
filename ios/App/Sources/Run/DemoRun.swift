import Foundation
import CoreLocation
import SwiftData

/// Screenshots only: `-WWDemoData -WWDemoRun` starts a made-up run that is
/// already ~31 minutes in and keeps "finding" networks every half second, so the
/// Run tab can be seen while running in the simulator. It needs `-WWDemoData`
/// (in-memory store), so nothing it does ever reaches real runs. It drives the
/// engine through the same callbacks the scanner and GPS use.
@MainActor
enum DemoRun {
    static var isActive: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-WWDemoRun") && args.contains("-WWDemoData")
    }

    private static var timer: Timer?
    private static var seq = 0
    private static var made = 0
    private static var clock = Date()
    private static var runStart = Date()
    private static let backdate: TimeInterval = 1_874
    private static let center = (lat: 30.2672, lon: -97.7431)

    static func start(engine: RunEngine, container: ModelContainer) {
        guard isActive, engine.phase == .idle else { return }
        Integrations.watch = DemoWatchLink()
        Integrations.coverage = DemoCoverage(streets: StreetCoverage(container: container, defaults: UserDefaults(suiteName: "ww-demo") ?? .standard))
        // About two thirds of what this run finds was "seen before".
        let ctx = container.mainContext
        for i in 0..<600 where i % 3 != 0 { ctx.insert(KnownNetwork(key: key(i), firstSeen: .now.addingTimeInterval(-86_400))) }
        try? ctx.save()

        engine.start()
        engine.backdateStartForDemo(by: backdate, steps: 5_412)
        let start = Date().addingTimeInterval(-backdate)
        runStart = start
        // Backfill the track (3 m/s) and the networks found so far.
        let fixes = 360
        for k in 0...fixes {
            let t = start.addingTimeInterval(backdate * Double(k) / Double(fixes))
            feedFix(at: t, progress: Double(k) / Double(fixes) * 0.85)
        }
        clock = Date()
        for _ in 0..<380 { feedNetwork(at: start.addingTimeInterval(Double.random(in: 0..<backdate))) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard engine.phase == .running else { timer?.invalidate(); return }
                feedNetwork(at: Date())
                if Int.random(in: 0..<3) == 0 { feedNetwork(at: Date()) }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            MainActor.assumeIsolated {
                guard engine.phase == .running else { t.invalidate(); return }
                let elapsed = Date().timeIntervalSince(start)
                feedFix(at: Date(), progress: min(0.85 + (elapsed - backdate) / 4000, 1))
            }
        }
    }

    private static func key(_ i: Int) -> String {
        NetworkKey.wifi(mac(i))
    }

    private static func mac(_ i: Int) -> String {
        String(format: "a4:%02x:%02x:%02x:%02x:%02x", (i >> 16) & 0xff, (i >> 8) & 0xff, i & 0xff, (i * 7) & 0xff, (i * 13) & 0xff)
    }

    private static func point(_ progress: Double) -> (lat: Double, lon: Double) {
        let a = progress * 2 * .pi
        let r = 5_400 / (2 * Double.pi)
        let wobble = 1 + 0.18 * sin(a * 3)
        return (center.lat + r * wobble * sin(a) / 111_320,
                center.lon + r * wobble * cos(a) / (111_320 * cos(center.lat * .pi / 180)))
    }

    private static func feedFix(at t: Date, progress: Double) {
        let p = point(progress)
        let next = point(min(progress + 0.002, 1))
        let course = Geo.bearing(LatLon(p.lat, p.lon), LatLon(next.lat, next.lon))
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), altitude: 160,
                             horizontalAccuracy: 5, verticalAccuracy: 5, course: course, courseAccuracy: 5,
                             speed: 2.9, speedAccuracy: 0.5, timestamp: t)
        LocationTracker.shared.onFix?(loc)
        LocationTracker.shared.setDemoFix(loc, heading: course)
    }

    private static let names = ["NETGEAR-5G", "Starbucks WiFi", "ATT8kQ2r", "Spectrum-Home", "xfinitywifi",
                                "Tacos & Code", "eduroam", "DIRECT-HP-Print", "Linksys0042", "Pretty Fly for a WiFi",
                                "Bill Wi the Science Fi", "ORBI77", "CenturyLink9921", "Google Nest", "", "TP-Link_6E"]
    private static let bleNames = ["Galaxy Buds", "Tile", "Apple Watch", "Fitbit", "", "JBL Flip 6", "Govee H6"]

    private static func feedNetwork(at t: Date) {
        made += 1
        seq += 1
        let i = made * 37 % 599 + Int.random(in: 0..<2)
        let ts = Int64(t.timeIntervalSince1970 * 1000)
        let rssi = Int.random(in: -92 ... -38)
        // Heard somewhere along the walk so far, a little off the line (networks are in buildings).
        let progress = min(max(t.timeIntervalSince(runStart) / backdate * 0.85, 0), 1)
        let base = point(progress)
        let jitter = Double((i * 7919) % 61 - 30)
        let p = (lat: base.lat + jitter / 111_320, lon: base.lon + Double((i * 104_729) % 61 - 30) / 96_000)
        let roll = Int.random(in: 0..<100)
        let event: ScannerEvent
        if roll < 20 {
            event = .ble(BleEvent(seq: seq, ts: ts, mac: mac(i + 1000), name: bleNames[i % bleNames.count], rssi: rssi,
                                  mfr: nil, lat: p.lat, lon: p.lon, alt: 160, acc: 6))
        } else {
            let freq = roll < 62 ? 2437 : (roll < 92 ? 5180 : 5975)
            event = .wifi(WifiEvent(seq: seq, ts: ts, bssid: mac(i), ssid: names[i % names.count], auth: "[WPA2-PSK-CCMP][ESS]",
                                    freq: freq, ch: 0, rssi: rssi, lat: p.lat, lon: p.lon, alt: 160, acc: 6))
        }
        ScannerManager.shared.onEvent?(event)
    }
}

private final class DemoWatchLink: WatchLink {
    var heartRate: Int? { 148 + Int(Date().timeIntervalSince1970) % 7 }
    func publish(_ snapshot: RunSnapshot) {}
    var onStartRequested: (() -> Void)?
    var onStopRequested: (() -> Void)?
}

/// Demo coverage: real OSM streets (Overpass) around the demo loop, coloured by
/// the demo store's street runs, a fixed "% fresh", and a planned route.
private final class DemoCoverage: CoverageProvider {
    let real: StreetCoverage
    init(streets: StreetCoverage) { real = streets }

    func nextTurn(at fix: PhoneFix) -> (turn: RouteTurn, distance: Double)? {
        (RouteTurn(lat: 30.2689, lon: -97.7426, dir: "left", street: "W 7th St"), 140)
    }
    func freshFraction(track: [PhoneFix]) -> Double? {
        if let last = track.last { real.prepareArea(near: LatLon(last.lat, last.lon)) }
        return track.isEmpty ? nil : 0.64
    }
    func streets(near: PhoneFix) -> (scanned: [Polyline], fresh: [Polyline])? { real.streets(near: near) }
    func prepareArea(near: LatLon) { real.prepareArea(near: near) }
    var activeRoute: PlannedRoute? {
        PlannedRoute(name: "Downtown loop", points: DemoData.streetPathB.map(\.pair), turns: [])
    }
    func runDidFinish(_ run: RunRecord) {}
}

/// `-WWDemoData -WWDemoSummary`: the end-of-run sheet on a sample run, uploading (made up, nothing is sent).
@MainActor
enum DemoSummary {
    private static var shown = false

    static func showIfAsked(engine: RunEngine) {
        guard !shown, DemoMode.isOn, ProcessInfo.processInfo.arguments.contains("-WWDemoSummary"),
              let ctx = engine.container?.mainContext else { return }
        shown = true
        let runs = (try? ctx.fetch(FetchDescriptor<RunRecord>(sortBy: [SortDescriptor(\.startTime, order: .reverse)]))) ?? []
        guard let run = runs.first(where: { $0.wigleTransId == nil && $0.csvFileName != nil && $0.syncError == nil }) else { return }
        engine.showSummaryForDemo(run.id)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await UploadCenter.shared.upload(run, context: ctx)
        }
    }
}
