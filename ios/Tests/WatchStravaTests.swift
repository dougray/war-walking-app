import XCTest
@testable import WarWalker

final class GPXWriterTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_793_975_400)

    func points(_ n: Int, every: TimeInterval = 5) -> [GPXPoint] {
        (0..<n).map { GPXPoint(time: t0.addingTimeInterval(Double($0) * every), lat: 30.2672 + Double($0) * 0.0001,
                               lon: -97.7431, ele: $0 == 1 ? nil : 160.25) }
    }

    func trkpts(_ gpx: String) -> [String] {
        gpx.components(separatedBy: "\n").filter { $0.contains("<trkpt ") }
    }

    func testEveryPointHasATime() {
        let gpx = GPXWriter.write(name: "Run", points: points(5))
        let pts = trkpts(gpx)
        XCTAssertEqual(pts.count, 5)
        for (i, p) in pts.enumerated() {
            XCTAssertTrue(p.contains("<time>\(GPXWriter.iso(t0.addingTimeInterval(Double(i) * 5)))</time>"), p)
        }
        XCTAssertTrue(GPXWriter.iso(t0).hasSuffix("Z"))
        XCTAssertTrue(gpx.contains("<metadata><time>\(GPXWriter.iso(t0))</time></metadata>"))
    }

    func testHeaderNamespacesAndFormatting() {
        let gpx = GPXWriter.write(name: "A & B <run>", points: points(2))
        XCTAssertTrue(gpx.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"WarWalker\""))
        XCTAssertTrue(gpx.contains("xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\""))
        XCTAssertTrue(gpx.contains("<name>A &amp; B &lt;run&gt;</name>"))
        XCTAssertTrue(gpx.contains("lat=\"30.2672000\" lon=\"-97.7431000\""))
        let pts = trkpts(gpx)
        XCTAssertTrue(pts[0].contains("<ele>160.2</ele>") || pts[0].contains("<ele>160.3</ele>"))
        XCTAssertFalse(pts[1].contains("<ele>"), "no elevation when unknown")
        XCTAssertTrue(gpx.hasSuffix("</trkseg></trk>\n</gpx>\n"))
    }

    func testHeartRateExtensionUsesLatestSampleWithin15s() {
        // Points at 0, 5, 10, ... 45 s. HR at 3 s (120) and 12 s (130); nothing after.
        let hr = [HeartRateSample(at: t0.addingTimeInterval(12), bpm: 130),
                  HeartRateSample(at: t0.addingTimeInterval(3), bpm: 120)]
        let pts = trkpts(GPXWriter.write(name: "Run", points: points(10), heartRate: hr))
        func hrOf(_ s: String) -> String? {
            guard let r = s.range(of: "<gpxtpx:hr>"), let e = s.range(of: "</gpxtpx:hr>") else { return nil }
            return String(s[r.upperBound..<e.lowerBound])
        }
        XCTAssertNil(hrOf(pts[0]), "0 s: no sample yet")
        XCTAssertEqual(hrOf(pts[1]), "120") // 5 s
        XCTAssertEqual(hrOf(pts[2]), "120") // 10 s
        XCTAssertEqual(hrOf(pts[3]), "130") // 15 s
        XCTAssertEqual(hrOf(pts[5]), "130") // 25 s, 13 s old
        XCTAssertNil(hrOf(pts[6]), "30 s: 18 s old, too stale")
        XCTAssertTrue(pts[1].contains("<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>120</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>"))
    }

    func testNoHeartRateNoExtensions() {
        XCTAssertFalse(GPXWriter.write(name: "Run", points: points(3)).contains("extensions"))
    }
}

final class StravaTextTests: XCTestCase {
    func testDescription() {
        XCTAssertEqual(StravaText.description(networks: 412, newToWigle: nil, newToMe: 38), "412 networks, 38 new to me · WarWalker")
        XCTAssertEqual(StravaText.description(networks: 412, newToWigle: 12, newToMe: 38), "412 networks, 12 new to WiGLE · WarWalker")
        XCTAssertEqual(StravaText.description(networks: 1, newToWigle: nil, newToMe: nil), "1 network · WarWalker")
        XCTAssertEqual(StravaText.description(networks: 0, newToWigle: nil, newToMe: 0), "0 networks, 0 new to me · WarWalker")
    }

    func testDuplicateActivityID() {
        XCTAssertEqual(StravaText.duplicateActivityID("file.gpx duplicate of activity 123456789"), "123456789")
        XCTAssertEqual(StravaText.duplicateActivityID("x duplicate of <a href='/activities/42' target='_blank'>42</a>"), "42")
        XCTAssertNil(StravaText.duplicateActivityID("Improperly formatted data."))
        XCTAssertNil(StravaText.duplicateActivityID(nil))
    }

    func testExternalIDAndName() {
        let d = Date(timeIntervalSince1970: 1_793_975_400.25)
        XCTAssertEqual(StravaText.externalID(start: d), "warwalker-1793975400250")
        XCTAssertTrue(StravaText.defaultName(start: d, sport: "Run").hasPrefix("WarWalker run, "))
        XCTAssertTrue(StravaText.defaultName(start: d, sport: "Walk").hasPrefix("WarWalker walk, "))
    }

    func testAuthorizeURL() {
        let url = StravaAPI.authorizeURL(clientID: "12345", state: "abc")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        XCTAssertEqual(url.host, "www.strava.com")
        XCTAssertEqual(url.path, "/oauth/mobile/authorize")
        XCTAssertEqual(q("redirect_uri"), "warwalker://localhost/strava")
        XCTAssertEqual(q("scope"), "read,activity:write")
        XCTAssertEqual(q("response_type"), "code")
        XCTAssertEqual(q("state"), "abc")
    }

    func testCallbackParsing() {
        let ok = URL(string: "warwalker://localhost/strava?state=s1&code=c0de&scope=read,activity:write")!
        XCTAssertEqual(StravaAuth.parseCallback(ok, expectedState: "s1"), .success("c0de"))
        XCTAssertEqual(StravaAuth.parseCallback(ok, expectedState: "other"), .failure(.stateMismatch))
        XCTAssertEqual(StravaAuth.parseCallback(URL(string: "warwalker://localhost/strava?state=s1&error=access_denied")!,
                                                expectedState: "s1"), .failure(.denied))
        XCTAssertEqual(StravaAuth.parseCallback(URL(string: "warwalker://localhost/strava?state=s1&code=c&scope=read")!,
                                                expectedState: "s1"), .failure(.noWriteScope))
        XCTAssertEqual(StravaAuth.parseCallback(nil, expectedState: "s1"), .failure(.cancelled))
    }

    func testMultipartBody() {
        let body = String(decoding: StravaAPI.multipart(boundary: "B", fields: [("data_type", "gpx")],
                                                        file: ("r.gpx", "application/gpx+xml", Data("<gpx/>".utf8))), as: UTF8.self)
        XCTAssertTrue(body.contains("--B\r\nContent-Disposition: form-data; name=\"data_type\"\r\n\r\ngpx\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"r.gpx\"\r\nContent-Type: application/gpx+xml\r\n\r\n<gpx/>\r\n--B--"))
    }

    func testFailureRetryability() {
        XCTAssertTrue(StravaAPI.Failure.network("offline").isRetryable)
        XCTAssertTrue(StravaAPI.Failure.http(429, nil).isRetryable)
        XCTAssertTrue(StravaAPI.Failure.http(503, nil).isRetryable)
        XCTAssertFalse(StravaAPI.Failure.http(401, nil).isRetryable)
        XCTAssertFalse(StravaAPI.Failure.http(400, nil).isRetryable)
    }
}

final class StravaTokenPolicyTests: XCTestCase {
    let now: Int64 = 1_793_975_400

    func testNotConnectedWithoutRefreshToken() {
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: nil, expiresAt: now + 9999, now: now, force: false), .notConnected)
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "", expiresAt: now + 9999, now: now, force: true), .notConnected)
    }

    func testUsesCurrentTokenWellBeforeExpiry() {
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: now + 3600, now: now, force: false), .useCurrent)
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: now + 301, now: now, force: false), .useCurrent)
    }

    func testRefreshesNearOrAfterExpiry() {
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: now + 300, now: now, force: false), .refresh)
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: now - 10, now: now, force: false), .refresh)
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: 0, now: now, force: false), .refresh)
    }

    func testRefreshesWithoutAccessTokenOrWhenForced() {
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: nil, refreshToken: "r", expiresAt: now + 3600, now: now, force: false), .refresh)
        XCTAssertEqual(StravaTokenPolicy.decide(accessToken: "a", refreshToken: "r", expiresAt: now + 3600, now: now, force: true), .refresh)
    }
}

final class WatchMessageTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_793_975_400.123)

    func roundTrip(_ m: WatchMessage, file: StaticString = #filePath, line: UInt = #line) {
        do {
            let dict = try m.encoded()
            XCTAssertNotNil(dict[WatchMessage.payloadKey] as? Data, file: file, line: line)
            XCTAssertEqual(try WatchMessage.decode(dict), m, file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }

    func testRoundTripsEveryCase() {
        let snap = RunSnapshot(phase: .running, startedAt: t, distance: 1234.5, movingSeconds: 400, pace: 330,
                               heartRate: 150, networksTotal: 212, newToYou: 40, perBand: ["2.4": 100, "ble": 12],
                               scannerConnected: true, scannerGPSFix: false, scannerBattery: 80, freshFraction: 0.5,
                               nextTurn: RouteTurn(lat: 30, lon: -97, dir: "left", street: "Main St"), nextTurnDistance: 42)
        roundTrip(.snapshot(snap))
        roundTrip(.snapshot(RunSnapshot()))
        roundTrip(.heartRate(bpm: 151, at: t))
        roundTrip(.startRun(activity: .walking, at: Date(timeIntervalSince1970: 1_793_975_400)))
        roundTrip(.stopRun(at: Date(timeIntervalSince1970: 1_793_975_500)))
        roundTrip(.workoutSaved(uuid: UUID().uuidString, runStart: t, workoutStart: t.addingTimeInterval(2)))
        roundTrip(.workoutSaved(uuid: "x", runStart: nil, workoutStart: t))
        roundTrip(.workoutStarted(at: t))
    }

    func testDecodeErrors() {
        XCTAssertThrowsError(try WatchMessage.decode([:]))
        XCTAssertThrowsError(try WatchMessage.decode([WatchMessage.payloadKey: Data("{}".utf8)]))
        XCTAssertThrowsError(try WatchMessage.decode([WatchMessage.payloadKey: "not data"]))
    }

    func testDeliveryClass() {
        XCTAssertFalse(WatchMessage.snapshot(RunSnapshot()).needsGuaranteedDelivery)
        XCTAssertFalse(WatchMessage.heartRate(bpm: 100, at: t).needsGuaranteedDelivery)
        XCTAssertTrue(WatchMessage.stopRun(at: nil).needsGuaranteedDelivery)
        XCTAssertTrue(WatchMessage.startRun(activity: .running, at: Date()).needsGuaranteedDelivery)
        XCTAssertTrue(WatchMessage.workoutSaved(uuid: "x", runStart: nil, workoutStart: t).needsGuaranteedDelivery)
    }

    func testWorkoutMatchesRun() {
        let start = t, end = t.addingTimeInterval(1800)
        XCTAssertTrue(PhoneWatchLink.matches(start.addingTimeInterval(1), start.addingTimeInterval(-3), start: start, end: end))
        XCTAssertFalse(PhoneWatchLink.matches(start.addingTimeInterval(-3600), start, start: start, end: end))
        XCTAssertTrue(PhoneWatchLink.matches(nil, start.addingTimeInterval(-20), start: start, end: end))
        XCTAssertFalse(PhoneWatchLink.matches(nil, end.addingTimeInterval(10), start: start, end: end))
    }
}

final class WatchAlertTests: XCTestCase {
    func snap(dist: Double? = nil, turn: String? = "left", nets: Int = 10, link: Bool = true, gps: Bool = true,
              phase: RunSnapshot.Phase = .running) -> RunSnapshot {
        RunSnapshot(phase: phase, networksTotal: nets, scannerConnected: link, scannerGPSFix: gps,
                    nextTurn: turn.map { RouteTurn(lat: 30, lon: -97, dir: $0, street: nil) }, nextTurnDistance: dist)
    }

    func testTurnApproachingOnceThenAtTurn() {
        XCTAssertEqual(WatchAlert.between(snap(dist: 80), snap(dist: 49)), [.turnApproaching])
        XCTAssertEqual(WatchAlert.between(snap(dist: 49), snap(dist: 40)), [])
        XCTAssertEqual(WatchAlert.between(snap(dist: 20), snap(dist: 10)), [.turnNow])
        XCTAssertEqual(WatchAlert.between(snap(dist: 10), snap(dist: 5)), [])
        // A new turn appears already close: alert for it.
        XCTAssertEqual(WatchAlert.between(snap(dist: 5, turn: "left"), snap(dist: 45, turn: "right")), [.turnApproaching])
        XCTAssertEqual(WatchAlert.between(snap(turn: nil), snap(dist: 30)), [.turnApproaching])
    }

    func testScannerAndGPS() {
        XCTAssertEqual(WatchAlert.between(snap(link: true), snap(link: false, gps: false)), [.scannerDisconnected])
        XCTAssertEqual(WatchAlert.between(snap(gps: true), snap(gps: false)), [.gpsLost])
        XCTAssertEqual(WatchAlert.between(snap(gps: false), snap(gps: false)), [])
    }

    func testMilestonesEvery100() {
        XCTAssertEqual(WatchAlert.between(snap(nets: 99), snap(nets: 104)), [.milestone(100)])
        XCTAssertEqual(WatchAlert.between(snap(nets: 104), snap(nets: 180)), [])
        XCTAssertEqual(WatchAlert.between(snap(nets: 190), snap(nets: 320)), [.milestone(300)])
    }

    func testNothingOutsideARun() {
        XCTAssertEqual(WatchAlert.between(nil, snap(dist: 10, nets: 500)), [])
        XCTAssertEqual(WatchAlert.between(snap(nets: 99, phase: .idle), snap(nets: 104)), [])
        XCTAssertEqual(WatchAlert.between(snap(link: true), snap(link: false, phase: .saving)), [])
    }
}
