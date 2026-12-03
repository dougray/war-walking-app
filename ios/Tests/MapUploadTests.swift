import XCTest
@testable import WarWalker

final class CoordinateFormatTests: XCTestCase {
    func testMatchesEinkFormat() {
        // Same values as the Pi's test_heading_nav.py.
        XCTAssertEqual(Coordinates.dmm(30.27903, isLat: true), "N 30°16.742'")
        XCTAssertEqual(Coordinates.dmm(-97.73863, isLat: false), "W097°44.318'")
        XCTAssertEqual(Coordinates.format(lat: 30.27903, lon: -97.73863, as: .dmm), "N 30°16.742' W097°44.318'")
    }

    func testSouthEastAndPadding() {
        XCTAssertEqual(Coordinates.dmm(-33.5, isLat: true), "S 33°30.000'")
        XCTAssertEqual(Coordinates.dmm(2.05, isLat: false), "E002°03.000'")
        XCTAssertEqual(Coordinates.dmm(0, isLat: true), "N 00°00.000'")
    }

    func testMinuteRollover() {
        // 59.99995 minutes rounds to 60.000: carry into the degrees.
        XCTAssertEqual(Coordinates.dmm(10.9999999, isLat: true), "N 11°00.000'")
    }

    func testDecimal() {
        XCTAssertEqual(Coordinates.format(lat: 30.27903, lon: -97.73863, as: .decimal), "30.27903, -97.73863")
    }
}

final class UploadQueueTests: XCTestCase {
    func inputs(simulated: Bool = false, trans: String? = nil, csv: String? = "a.csv", nets: Int = 10, err: String? = nil,
                progress: Double? = nil, key: Bool = true, wifiBlocked: Bool = false) -> RunUploadState.Inputs {
        .init(simulated: simulated, transId: trans, csvFileName: csv, networks: nets, syncError: err,
              progress: progress, hasKey: key, wifiBlocked: wifiBlocked)
    }

    func testStatePriority() {
        XCTAssertEqual(RunUploadState.state(inputs(simulated: true, trans: "x")), .simulated)
        XCTAssertEqual(RunUploadState.state(inputs(trans: "T1", err: "old")), .uploaded(transId: "T1"))
        XCTAssertEqual(RunUploadState.state(inputs(csv: nil)), .nothingToUpload)
        XCTAssertEqual(RunUploadState.state(inputs(nets: 0)), .nothingToUpload)
        XCTAssertEqual(RunUploadState.state(inputs(err: "boom", progress: 0.4)), .uploading(0.4))
        XCTAssertEqual(RunUploadState.state(inputs(err: "boom")), .failed("boom"))
        XCTAssertEqual(RunUploadState.state(inputs(key: false)), .needsKey)
        XCTAssertEqual(RunUploadState.state(inputs(wifiBlocked: true)), .waitingForWiFi)
        XCTAssertEqual(RunUploadState.state(inputs()), .waiting)
    }

    func testSummary() {
        let s = UploadQueueSummary([.waiting, .failed("x"), .failed("y"), .uploaded(transId: "t"), .simulated, .waitingForWiFi])
        XCTAssertEqual(s.total, 4)
        XCTAssertEqual(s.failed, 2)
        XCTAssertTrue(s.canUploadAll)
        XCTAssertEqual(s.title, "4 runs waiting for WiGLE")
        XCTAssertEqual(s.detail, "2 failed · 1 ready · 1 waiting for Wi-Fi")
        XCTAssertTrue(UploadQueueSummary([.uploaded(transId: "t"), .nothingToUpload]).isEmpty)
        let busy = UploadQueueSummary([.uploading(0.2), .waiting])
        XCTAssertFalse(busy.canUploadAll)
        XCTAssertEqual(busy.title, "Uploading 1 run...")
        XCTAssertFalse(UploadQueueSummary([.needsKey]).canUploadAll)
    }

    func testQueuedStates() {
        XCTAssertTrue(RunUploadState.failed("x").isQueued)
        XCTAssertFalse(RunUploadState.uploaded(transId: "t").isQueued)
        XCTAssertFalse(RunUploadState.simulated.isQueued)
    }
}

final class WigleFollowUpTests: XCTestCase {
    func testParsesLenientNumbers() throws {
        let json = """
        {"success":true,"results":[
          {"transid":"20261109-00001","status":"D","percentDone":100,"discoveredGps":"41","btDiscoveredGps":7.0,"total":512},
          {"transid":"20261109-00002","status":"P","percentDone":"35"},
          {"transid":"20261109-00003","status":3}
        ]}
        """
        let r = try JSONDecoder().decode(WigleTransactionsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.results?.count, 3)
        XCTAssertEqual(r.results?[0].discoveredGps, 41)
        XCTAssertEqual(r.results?[0].btDiscoveredGps, 7)
        XCTAssertEqual(r.results?[1].percentDone, 35)
        XCTAssertEqual(r.results?[2].status, "3")
    }

    func testUpdates() {
        let now = Date()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        let pending = [
            WigleFollowUp.Pending(id: a, transId: "T-done", endTime: now),
            WigleFollowUp.Pending(id: b, transId: "T-busy", endTime: now),
            WigleFollowUp.Pending(id: c, transId: "T-missing", endTime: now),
            WigleFollowUp.Pending(id: d, transId: "T-done", endTime: now.addingTimeInterval(-30 * 86_400)),
            WigleFollowUp.Pending(id: e, transId: "UPLOADED", endTime: now),
        ]
        let log = [WigleTransLog(transid: "T-done", status: "D", percentDone: 100, discoveredGps: 30, btDiscoveredGps: 12),
                   WigleTransLog(transid: "T-busy", status: "P", percentDone: 60, discoveredGps: 5),
                   WigleTransLog(transid: "UPLOADED", percentDone: 100, discoveredGps: 1)]
        let u = WigleFollowUp.updates(pending: pending, log: log, now: now)
        XCTAssertEqual(u, [
            .init(id: a, status: "D", percentDone: 100, newToWigle: 42),
            .init(id: b, status: "P", percentDone: 60, newToWigle: nil),
        ])
    }

    func testStatusText() {
        XCTAssertEqual(WigleFollowUp.statusText(percentDone: 40, newToWigle: nil), "WiGLE is processing it (40%)")
        XCTAssertEqual(WigleFollowUp.statusText(percentDone: 100, newToWigle: 1), "WiGLE processed it: 1 network new to WiGLE")
        XCTAssertNil(WigleFollowUp.statusText(percentDone: nil, newToWigle: nil))
    }

    func testStravaDescriptionGetsNewToWigle() {
        XCTAssertTrue(StravaText.description(networks: 100, newToWigle: 42, newToMe: 10).contains("42 new to WiGLE"))
    }
}

final class MapDataTests: XCTestCase {
    func dot(_ k: String, _ lat: Double, _ lon: Double, band: RadioBand = .ghz24, rssi: Int = -70, new: Bool = false) -> NetworkDot {
        NetworkDot(key: k, lat: lat, lon: lon, band: band, rssi: rssi, isNew: new)
    }

    func testDecimateKeepsOnePerCellPreferringNewThenStrong() {
        let dots = [dot("a", 30.0, -97.0, rssi: -50), dot("b", 30.000001, -97.000001, rssi: -80, new: true),
                    dot("c", 30.000002, -97.0, rssi: -40),
                    dot("d", 30.0, -97.0, band: .ble), // other band: own slot
                    dot("e", 30.01, -97.0)]
        let out = MapDecimator.decimate(dots, cellMeters: 6)
        XCTAssertEqual(out.map(\.key), ["b", "d", "e"])
    }

    func testCapAndScale() {
        var dots: [NetworkDot] = []
        for i in 0..<5000 { dots.append(dot("k\(i)", 30 + Double(i) * 0.0001, -97, rssi: -90 + i % 50, new: i % 100 == 0)) }
        let out = MapDecimator.decimate(dots, cap: 1000)
        XCTAssertEqual(out.count, 1000)
        XCTAssertEqual(out.filter(\.isNew).count, 50, "every new-to-you dot survives the cap")
        XCTAssertEqual(out.map(\.key), out.map(\.key).sorted(), "stable order")
        XCTAssertTrue(MapDecimator.decimate([], cap: 10).isEmpty)
    }

    func testThin() {
        let pts = (0..<1000).map { LatLon(Double($0), 0) }
        let t = MapDecimator.thin(pts, max: 100)
        XCTAssertEqual(t.count, 100)
        XCTAssertEqual(t.first, pts.first)
        XCTAssertEqual(t.last, pts.last)
        XCTAssertEqual(MapDecimator.thin(Array(pts.prefix(5)), max: 100).count, 5)
    }

    func testEstimatePullsTowardLoud() {
        let t = Date()
        let obs = [TargetObservation(lat: 30.0, lon: -97.0, rssi: -40, t: t),
                   TargetObservation(lat: 30.001, lon: -97.0, rssi: -80, t: t)]
        let e = TargetEstimator.estimate(obs)!
        XCTAssertEqual(e.lat, 30.0, accuracy: 0.00002, "a 40 dB louder sighting weighs 100x")
        XCTAssertNil(TargetEstimator.estimate([]))
        let even = TargetEstimator.estimate([obs[0], TargetObservation(lat: 30.002, lon: -97.0, rssi: -40, t: t)])!
        XCTAssertEqual(even.lat, 30.001, accuracy: 1e-9)
    }

    func testObservationCapKeepsSpanAndLoudest() {
        var list: [TargetObservation] = []
        // Whole seconds: encode/decode keeps millisecond precision, so Date() made this flaky.
        let t0 = Date(timeIntervalSince1970: 1_793_975_400)
        for i in 0..<500 {
            TargetEstimator.add(TargetObservation(lat: 30, lon: -97, rssi: i == 123 ? -20 : -70, t: t0.addingTimeInterval(Double(i) * 6)), to: &list)
        }
        XCTAssertLessThanOrEqual(list.count, TargetEstimator.maxObservations)
        XCTAssertEqual(list.first?.t, t0)
        XCTAssertTrue(list.contains { $0.rssi == -20 })
        // Too soon and not louder: skipped.
        var l2: [TargetObservation] = []
        TargetEstimator.add(TargetObservation(lat: 0, lon: 0, rssi: -60, t: t0), to: &l2)
        TargetEstimator.add(TargetObservation(lat: 0, lon: 0, rssi: -70, t: t0.addingTimeInterval(1)), to: &l2)
        TargetEstimator.add(TargetObservation(lat: 0, lon: 0, rssi: -50, t: t0.addingTimeInterval(2)), to: &l2)
        XCTAssertEqual(l2.map(\.rssi), [-60, -50])
        XCTAssertEqual(TargetEstimator.decode(TargetEstimator.encode(l2)), l2)
    }

    func testHexBinning() {
        let s = [SignalHex.Sample(lat: 30.2672, lon: -97.7431, rssi: -70, band: .ghz24, key: "a"),
                 SignalHex.Sample(lat: 30.26721, lon: -97.74311, rssi: -50, band: .ghz24, key: "b"),
                 SignalHex.Sample(lat: 30.26721, lon: -97.74311, rssi: -40, band: .ble, key: "c"),
                 SignalHex.Sample(lat: 30.2700, lon: -97.7431, rssi: -90, band: .ghz5, key: "a")]
        let cells = SignalHex.cells(s, bands: [.ghz24, .ghz5])
        XCTAssertEqual(cells.count, 2)
        let busy = cells.first { $0.count == 2 }!
        XCTAssertEqual(busy.bestRSSI, -50)
        XCTAssertEqual(busy.networks, 2)
        XCTAssertEqual(busy.corners.count, 6)
        // Centre round-trips into its own hexagon.
        let c = busy.center
        XCTAssertTrue(SignalHex.hex(latitude: c.lat, longitude: c.lon) == (busy.q, busy.r))
    }

    func testAuth() {
        XCTAssertTrue(AuthMode.isOpen("[ESS]", band: .ghz24))
        XCTAssertFalse(AuthMode.isOpen("[WPA2-PSK-CCMP][ESS]", band: .ghz5))
        XCTAssertFalse(AuthMode.isOpen("[ESS]", band: .ble))
        XCTAssertEqual(AuthMode.short("[WPA2-PSK-CCMP][ESS]", band: .ghz24), "WPA2-PSK-CCMP")
        XCTAssertEqual(AuthMode.short("[ESS]", band: .ghz24), "Open")
    }
}

final class TargetTests: XCTestCase {
    func row(_ key: String, name: String = "", band: RadioBand = .ghz24, rssi: Int = -70, first: TimeInterval = 0,
             new: Bool = false, at: LatLon = LatLon(30, -97), obs: [TargetObservation] = []) -> TargetSummary.Row {
        TargetSummary.Row(key: key, mac: key, name: name, auth: "[ESS]", band: band, channel: 6, bestRSSI: rssi, count: 3,
                          firstSeen: Date(timeIntervalSince1970: first), lastSeen: Date(timeIntervalSince1970: first + 60),
                          isNew: new, position: at, observations: obs)
    }

    func testAggregateMergesRuns() {
        let t = Date(timeIntervalSince1970: 0)
        let rows = [row("a", name: "Old", rssi: -80, first: 0, new: true, obs: [TargetObservation(lat: 30, lon: -97, rssi: -80, t: t)]),
                    row("a", name: "New", rssi: -50, first: 1000, obs: [TargetObservation(lat: 30.001, lon: -97, rssi: -50, t: t.addingTimeInterval(1000))]),
                    row("b")]
        let out = TargetSummary.aggregate(rows).sorted { $0.key < $1.key }
        XCTAssertEqual(out.count, 2)
        let a = out[0]
        XCTAssertEqual(a.runs, 2)
        XCTAssertEqual(a.sightings, 6)
        XCTAssertEqual(a.name, "New")
        XCTAssertEqual(a.bestRSSI, -50)
        XCTAssertTrue(a.isNewToYou)
        XCTAssertEqual(a.firstSeen, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(a.lastSeen, Date(timeIntervalSince1970: 1060))
        XCTAssertGreaterThan(a.estimate.lat, 30.0009)
        // No observations stored (older runs): the stored position is used.
        XCTAssertEqual(out[1].estimate, LatLon(30, -97))
    }

    func testQuery() {
        let ts = TargetSummary.aggregate([
            row("a", name: "Cafe", band: .ghz24, rssi: -60, first: 10, new: true, at: LatLon(30.01, -97)),
            row("b", name: "Home", band: .ghz5, rssi: -40, first: 20, at: LatLon(30.001, -97)),
            row("c", name: "Buds", band: .ble, rssi: -80, first: 30, at: LatLon(30.1, -97)),
        ])
        var f = TargetQuery.Filter()
        XCTAssertEqual(TargetQuery.apply(ts, filter: f, sort: .newest, from: nil).map(\.key), ["c", "b", "a"])
        XCTAssertEqual(TargetQuery.apply(ts, filter: f, sort: .strongest, from: nil).map(\.key), ["b", "a", "c"])
        XCTAssertEqual(TargetQuery.apply(ts, filter: f, sort: .nearest, from: LatLon(30, -97)).map(\.key), ["b", "a", "c"])
        f.bands = [.ghz24, .ghz5]
        XCTAssertEqual(TargetQuery.apply(ts, filter: f, sort: .newest, from: nil).map(\.key), ["b", "a"])
        f.newOnly = true
        XCTAssertEqual(TargetQuery.apply(ts, filter: f, sort: .newest, from: nil).map(\.key), ["a"])
        var g = TargetQuery.Filter()
        g.search = "hom"
        XCTAssertEqual(TargetQuery.apply(ts, filter: g, sort: .newest, from: nil).map(\.key), ["b"])
        g.search = ""
        g.openOnly = true
        XCTAssertEqual(TargetQuery.apply(ts, filter: g, sort: .newest, from: nil).map(\.key), ["b", "a"], "BLE is never 'open Wi-Fi'")
    }
}

final class GPSPreferenceTests: XCTestCase {
    let phone = PhoneFix(timestamp: Date(), lat: 1, lon: 1, alt: 0, accuracy: 5)

    func testPreferences() {
        let best = RunAccumulator.resolve(lat: 2, lon: 2, alt: 0, acc: 10, phone: phone, preference: .best)
        XCTAssertEqual(best?.source, .phone, "phone is tighter")
        let scanner = RunAccumulator.resolve(lat: 2, lon: 2, alt: 0, acc: 10, phone: phone, preference: .scanner)
        XCTAssertEqual(scanner?.source, .scanner)
        let ph = RunAccumulator.resolve(lat: 2, lon: 2, alt: 0, acc: 3, phone: phone, preference: .phone)
        XCTAssertEqual(ph?.source, .phone)
        let gap = RunAccumulator.resolve(lat: nil, lon: nil, alt: nil, acc: nil, phone: phone, preference: .scanner)
        XCTAssertEqual(gap?.source, .phone, "phone fills scanner gaps")
        let none = RunAccumulator.resolve(lat: 2, lon: 2, alt: 0, acc: 3, phone: nil, preference: .phone)
        XCTAssertEqual(none?.source, .scanner, "scanner fills phone gaps")
    }

    func testAccumulatorCountsSourcesAndObservations() {
        var a = RunAccumulator(knownBefore: [])
        a.gpsPreference = .scanner
        let t0: Int64 = 1_793_975_400_000
        for i in 1...3 {
            let e = ScannerEvent.wifi(WifiEvent(seq: i, ts: t0 + Int64(i) * 6000, bssid: "aa:00:00:00:00:01", ssid: "X", auth: "[ESS]",
                                                freq: 2437, ch: 0, rssi: -60 + i, lat: 30 + Double(i) * 0.0001, lon: -97, alt: 0, acc: 10))
            _ = a.ingest(e, phoneFixAt: { _ in self.phone })
        }
        XCTAssertEqual(a.rowsByScannerFix, 3)
        XCTAssertEqual(a.lastFixSource, .scanner)
        let s = a.sightings.values.first!
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.observations.count, 3)
        XCTAssertGreaterThan(s.estimate.lat, 30.0001)
    }

    func testMapTrackChoice() {
        let p = [phone]
        let sc = [PhoneFix(timestamp: Date(), lat: 9, lon: 9, alt: 0, accuracy: 5)]
        XCTAssertEqual(RunEngine.chooseTrack(phone: p, scanner: sc, simulated: true, preference: .best), sc)
        XCTAssertEqual(RunEngine.chooseTrack(phone: p, scanner: sc, simulated: false, preference: .best), p)
        XCTAssertEqual(RunEngine.chooseTrack(phone: p, scanner: sc, simulated: false, preference: .scanner), sc)
        XCTAssertEqual(RunEngine.chooseTrack(phone: [], scanner: sc, simulated: false, preference: .phone), sc)
        XCTAssertEqual(RunEngine.chooseTrack(phone: p, scanner: [], simulated: true, preference: .scanner), p)
    }

    func testFixSidecarRoundTrip() {
        let f = PhoneFix(timestamp: Date(timeIntervalSince1970: 1_793_975_400.25), lat: 30.2672123, lon: -97.7431456, alt: 160.5, accuracy: 4.5)
        let back = ActiveRunMarker.parse(ActiveRunMarker.line(f) + "garbage\n" + ActiveRunMarker.line(f))
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back[0].lat, f.lat, accuracy: 1e-7)
        XCTAssertEqual(back[0].timestamp.timeIntervalSince1970, f.timestamp.timeIntervalSince1970, accuracy: 0.001)
    }

    func testActiveRunMarker() {
        let d = UserDefaults(suiteName: "ww-test-marker")!
        d.removePersistentDomain(forName: "ww-test-marker")
        ActiveRunMarker.save(session: "s1", startedAt: Date(timeIntervalSince1970: 5), defaults: d)
        XCTAssertEqual(ActiveRunMarker.load(defaults: d)?.session, "s1")
        ActiveRunMarker.clear(session: "other", defaults: d)
        XCTAssertNotNil(ActiveRunMarker.load(defaults: d), "only its own run clears it")
        ActiveRunMarker.clear(session: "s1", defaults: d)
        XCTAssertNil(ActiveRunMarker.load(defaults: d))
    }
}
