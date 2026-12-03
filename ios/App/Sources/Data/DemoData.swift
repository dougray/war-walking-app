import Foundation
import SwiftData

/// Sample runs for screenshots and UI checks. Only used with the
/// `-WWDemoData` launch argument, which also keeps the store in memory, so it
/// never mixes with real runs.
enum DemoData {
    static func seed(into ctx: ModelContext) {
        let cal = Calendar.current
        let now = Date()
        let specs: [(daysAgo: Int, km: Double, nets: Int, title: String?, uploaded: Bool)] = [
            (0, 5.2, 412, "Fresh 5k", true),
            (1, 3.1, 238, nil, false),
            (2, 7.8, 655, "Long loop east", true),
            (5, 4.0, 301, nil, false),
        ]
        for (i, s) in specs.enumerated() {
            let start = cal.date(byAdding: .day, value: -s.daysAgo, to: now)!.addingTimeInterval(-3600 - Double(i) * 600)
            let moving = Int(s.km * 345)
            let end = start.addingTimeInterval(Double(moving) + 120)
            let loop = loopPoints(centerLat: 30.2672 + Double(i) * 0.004, centerLon: -97.7431 - Double(i) * 0.003,
                                  km: s.km, count: 80)
            let steps = Int(s.km * 1350)
            let run = RunRecord(sessionName: ProtocolJSON.sessionName(for: start), title: s.title,
                                startTime: start, endTime: end, stepsCounted: steps, stepSource: .healthKit,
                                sensorSteps: steps, apDiscovered: s.nets, wifi24: s.nets * 45 / 100,
                                wifi5: s.nets * 30 / 100, wifi6: s.nets * 5 / 100,
                                ble: s.nets - s.nets * 80 / 100, newToYou: s.nets / 3, rowsLogged: s.nets * 4,
                                rowsDropped: 3, distanceMeters: s.km * 1000, movingSeconds: moving,
                                elevationGain: 38, routePoints: RouteCodec.encode(loop),
                                csvFileName: nil, scannerName: "WarWalker-3F2A", scannerModel: "pi-zero-2w")
            run.freshFraction = [0.71, 0.42, 0.55, 0.18][i]
            if s.uploaded { run.wigleTransId = "20261106-0000\(i)" }
            switch i {
            case 0: run.newToWigle = 57; run.wiglePercentDone = 100; run.wigleStatus = "D"
            case 1: run.csvFileName = "WigleWifi_demo1.csv"
            case 2: run.wiglePercentDone = 40; run.wigleStatus = "P"
            default:
                run.csvFileName = "WigleWifi_demo3.csv"
                run.syncError = WigleError.network.friendlyMessage
            }
            ctx.insert(run)
            seedSightings(run: run, loop: loop, count: min(s.nets, 220), seed: i, ctx: ctx)
            for (j, p) in loop.enumerated() {
                let tp = TrackPoint(timestamp: start.addingTimeInterval(Double(moving) * Double(j) / Double(loop.count)),
                                    lat: p.lat, lon: p.lon, alt: 160, horizontalAccuracy: 5, speed: 2.9)
                tp.run = run
                ctx.insert(tp)
            }
        }
        seedStreetRuns(into: ctx)
        try? ctx.save()
    }

    /// Made-up networks along a demo loop, each heard 2-6 times a little off the line.
    static func seedSightings(run: RunRecord, loop: [(lat: Double, lon: Double)], count: Int, seed: Int, ctx: ModelContext) {
        var rng = SeededRandom(seed: UInt64(seed + 11))
        let names = ["NETGEAR-5G", "Starbucks WiFi", "ATT8kQ2r", "Spectrum-Home", "xfinitywifi", "Tacos & Code",
                     "eduroam", "DIRECT-HP-Print", "Linksys0042", "ORBI77", "Google Nest", "", "TP-Link_6E", "Galaxy Buds", "Tile"]
        let bands: [RadioBand] = [.ghz24, .ghz24, .ghz24, .ghz5, .ghz5, .ghz6, .ble, .ble]
        for k in 0..<count {
            let band = bands[Int(rng.nextDouble() * Double(bands.count))]
            let at = Int(rng.nextDouble() * Double(loop.count - 1))
            let off = (lat: (rng.nextDouble() - 0.5) * 70 / 111_320, lon: (rng.nextDouble() - 0.5) * 70 / 96_000)
            let truth = (lat: loop[at].lat + off.lat, lon: loop[at].lon + off.lon)
            var obs: [TargetObservation] = []
            let heard = 2 + Int(rng.nextDouble() * 5)
            for h in 0..<heard {
                let j = min(max(at + h - heard / 2, 0), loop.count - 1)
                let d = Geo.distance(LatLon(truth.lat, truth.lon), LatLon(loop[j].lat, loop[j].lon))
                let rssi = Int(-38 - min(d, 120) * 0.45 - rng.nextDouble() * 8)
                obs.append(TargetObservation(lat: loop[j].lat, lon: loop[j].lon, rssi: rssi,
                                             t: run.startTime.addingTimeInterval(Double(j) / Double(loop.count) * Double(run.movingSeconds) + Double(h))))
            }
            let mac = String(format: "%02x:%02x:%02x:%02x:%02x:%02x", 0xa4 + seed, k >> 8, k & 0xff, (k * 7) & 0xff, (k * 13) & 0xff, seed)
            let best = obs.max { $0.rssi < $1.rssi }!
            let n = NetworkSighting(key: band == .ble ? NetworkKey.ble(mac) : NetworkKey.wifi(mac), mac: mac,
                                    name: names[k % names.count], band: band, bestRSSI: best.rssi, lat: best.lat, lon: best.lon,
                                    firstSeen: obs[0].t, authMode: band == .ble ? WigleCSV.bleAuthMode : (k % 9 == 0 ? "[ESS]" : "[WPA2-PSK-CCMP][ESS]"),
                                    channel: band == .ghz24 ? [1, 6, 11][k % 3] : (band == .ble ? 0 : 36 + 4 * (k % 8)), isNewToYou: k % 3 == 0)
            let est = TargetEstimator.estimate(obs)!
            n.estLat = est.lat; n.estLon = est.lon
            n.lastSeen = obs.last!.t
            n.sightingCount = heard * 3
            n.observationsData = TargetEstimator.encode(obs)
            n.run = run
            ctx.insert(n)
        }
    }

    static func loopPoints(centerLat: Double, centerLon: Double, km: Double, count: Int) -> [(lat: Double, lon: Double)] {
        let r = km * 1000 / (2 * .pi)
        return (0...count).map { k in
            let a = Double(k) / Double(count) * 2 * .pi
            let wobble = 1 + 0.18 * sin(a * 3)
            let dLat = r * wobble * sin(a) / 111_320
            let dLon = r * wobble * cos(a) / (111_320 * cos(centerLat * .pi / 180))
            return (centerLat + dLat, centerLon + dLon)
        }
    }
}
