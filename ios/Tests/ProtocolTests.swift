import XCTest
@testable import WarWalker

/// Every example from the spec's protocol v1 section must decode.
final class ProtocolTests: XCTestCase {
    private func event(_ json: String) throws -> ScannerEvent {
        try ProtocolJSON.decodeEvent(Data(json.utf8))
    }

    private func command(_ json: String) throws -> ScannerCommand {
        try ProtocolJSON.decodeCommand(Data(json.utf8))
    }

    func testUUIDsShareSuffix() {
        XCTAssertEqual(ScannerUUID.service, "7a1e0001-5c4e-4d2b-9a8f-3b2a1c0d9e01")
        XCTAssertEqual(ScannerUUID.events, "7a1e0002-5c4e-4d2b-9a8f-3b2a1c0d9e01")
        XCTAssertEqual(ScannerUUID.commands, "7a1e0003-5c4e-4d2b-9a8f-3b2a1c0d9e01")
        XCTAssertEqual(ScannerUUID.info, "7a1e0004-5c4e-4d2b-9a8f-3b2a1c0d9e01")
        XCTAssertNotNil(UUID(uuidString: ScannerUUID.service))
    }

    // MARK: Events from the spec

    func testHello() throws {
        let e = try event(#"{"t":"hello","seq":0,"proto":1,"fw":"0.1.0","model":"pi-zero-2w","bands":["2.4","5","6","ble"],"gps":true,"compass":true,"session":null}"#)
        guard case .hello(let h) = e else { return XCTFail("not hello") }
        XCTAssertEqual(h.seq, 0)
        XCTAssertEqual(h.proto, 1)
        XCTAssertEqual(h.fw, "0.1.0")
        XCTAssertEqual(h.model, "pi-zero-2w")
        XCTAssertEqual(h.bands, ["2.4", "5", "6", "ble"])
        XCTAssertTrue(h.gps)
        XCTAssertTrue(h.compass)
        XCTAssertNil(h.session)
        XCTAssertNil(h.sim)
    }

    func testWifi() throws {
        let e = try event(#"{"t":"wifi","seq":12,"ts":1793975400123,"bssid":"aa:bb:cc:dd:ee:ff","ssid":"Home","auth":"[WPA2-PSK-CCMP][ESS]","freq":5180,"ch":36,"rssi":-67,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}"#)
        guard case .wifi(let w) = e else { return XCTFail("not wifi") }
        XCTAssertEqual(w.seq, 12)
        XCTAssertEqual(w.ts, 1793975400123)
        XCTAssertEqual(w.bssid, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(w.ssid, "Home")
        XCTAssertEqual(w.auth, "[WPA2-PSK-CCMP][ESS]")
        XCTAssertEqual(w.freq, 5180)
        XCTAssertEqual(w.ch, 36)
        XCTAssertEqual(w.rssi, -67)
        XCTAssertEqual(w.lat, 30.27903)
        XCTAssertEqual(w.lon, -97.73863)
        XCTAssertEqual(w.alt, 162.0)
        XCTAssertEqual(w.acc, 4.0)
        XCTAssertEqual(w.band, .ghz5)
    }

    func testWifiWithoutFixHasNullCoordinates() throws {
        let e = try event(#"{"t":"wifi","seq":13,"ts":1,"bssid":"aa:bb:cc:dd:ee:01","ssid":"","auth":"[ESS]","freq":2412,"ch":1,"rssi":-80,"lat":null,"lon":null,"alt":null,"acc":null}"#)
        guard case .wifi(let w) = e else { return XCTFail("not wifi") }
        XCTAssertNil(w.lat); XCTAssertNil(w.lon); XCTAssertNil(w.alt); XCTAssertNil(w.acc)
        XCTAssertEqual(w.band, .ghz24)
    }

    func testBle() throws {
        let e = try event(#"{"t":"ble","seq":13,"ts":1793975400200,"mac":"11:22:33:44:55:66","name":"Fitbit","rssi":-80,"mfr":224,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0}"#)
        guard case .ble(let b) = e else { return XCTFail("not ble") }
        XCTAssertEqual(b.seq, 13)
        XCTAssertEqual(b.mac, "11:22:33:44:55:66")
        XCTAssertEqual(b.name, "Fitbit")
        XCTAssertEqual(b.rssi, -80)
        XCTAssertEqual(b.mfr, 224)
        XCTAssertEqual(b.lat, 30.27903)
    }

    func testStatus() throws {
        let e = try event(#"{"t":"status","seq":14,"ts":1793975401000,"bat":78,"charging":false,"gps":{"fix":3,"sats":9,"lat":30.27903,"lon":-97.73863,"alt":162.0,"acc":4.0,"hdop":0.9,"speed":2.8,"course":312.0},"heading":312.0,"radios":{"2.4":201,"5":148,"6":9,"ble":54},"adapter":true,"rows":1203,"session":"2026-11-06T08-15-02","page":"compass"}"#)
        guard case .status(let s) = e else { return XCTFail("not status") }
        XCTAssertEqual(s.seq, 14)
        XCTAssertEqual(s.bat, 78)
        XCTAssertFalse(s.charging)
        XCTAssertEqual(s.gps.fix, 3)
        XCTAssertEqual(s.gps.sats, 9)
        XCTAssertEqual(s.gps.hdop, 0.9)
        XCTAssertEqual(s.gps.speed, 2.8)
        XCTAssertEqual(s.gps.course, 312.0)
        XCTAssertTrue(s.gps.hasFix)
        XCTAssertEqual(s.heading, 312.0)
        XCTAssertEqual(s.count(.ghz24), 201)
        XCTAssertEqual(s.count(.ghz5), 148)
        XCTAssertEqual(s.count(.ghz6), 9)
        XCTAssertEqual(s.count(.ble), 54)
        XCTAssertTrue(s.adapter)
        XCTAssertEqual(s.rows, 1203)
        XCTAssertEqual(s.session, "2026-11-06T08-15-02")
        XCTAssertEqual(s.page, "compass")
    }

    func testMark() throws {
        let e = try event(#"{"t":"mark","seq":15,"ts":1793975402000,"lat":30.27903,"lon":-97.73863}"#)
        guard case .mark(let m) = e else { return XCTFail("not mark") }
        XCTAssertEqual(m.seq, 15)
        XCTAssertEqual(m.ts, 1793975402000)
        XCTAssertEqual(m.lat, 30.27903)
    }

    func testEnded() throws {
        let e = try event(#"{"t":"ended","seq":16,"session":"2026-11-06T08-15-02","rows":1203,"file":"WigleWifi_2026-11-06T08-15-02.csv"}"#)
        guard case .ended(let x) = e else { return XCTFail("not ended") }
        XCTAssertEqual(x.seq, 16)
        XCTAssertEqual(x.session, "2026-11-06T08-15-02")
        XCTAssertEqual(x.rows, 1203)
        XCTAssertEqual(x.file, "WigleWifi_2026-11-06T08-15-02.csv")
    }

    func testUnknownEventKeepsSeq() throws {
        let e = try event(#"{"t":"lora","seq":99,"foo":1}"#)
        XCTAssertEqual(e, .unknown(type: "lora", seq: 99))
        XCTAssertEqual(e.seq, 99)
    }

    // MARK: Commands from the spec

    func testStart() throws {
        XCTAssertEqual(try command(#"{"cmd":"start","session":"2026-11-06T08-15-02"}"#), .start(session: "2026-11-06T08-15-02"))
    }

    func testStop() throws {
        XCTAssertEqual(try command(#"{"cmd":"stop"}"#), .stop)
    }

    func testReplay() throws {
        XCTAssertEqual(try command(#"{"cmd":"replay","from":1180}"#), .replay(from: 1180))
    }

    func testRoute() throws {
        let c = try command(#"{"cmd":"route","name":"Fresh 5k","points":[[30.27,-97.73],[30.28,-97.73]],"turns":[{"lat":30.28,"lon":-97.73,"dir":"right","street":"Elm St"}]}"#)
        XCTAssertEqual(c, .route(name: "Fresh 5k", points: [[30.27, -97.73], [30.28, -97.73]],
                                 turns: [RouteTurn(lat: 30.28, lon: -97.73, dir: "right", street: "Elm St")]))
    }

    func testStreets() throws {
        let c = try command(#"{"cmd":"streets","scanned":[[[30.27,-97.73],[30.28,-97.73]]],"fresh":[[[30.27,-97.74],[30.28,-97.74]]]}"#)
        XCTAssertEqual(c, .streets(scanned: [[[30.27, -97.73], [30.28, -97.73]]], fresh: [[[30.27, -97.74], [30.28, -97.74]]]))
    }

    func testStats() throws {
        let c = try command(#"{"cmd":"stats","dist":3410,"moving":1457,"pace":352,"hr":152,"fresh":0.71,"newNets":38}"#)
        XCTAssertEqual(c, .stats(StatsCommand(dist: 3410, moving: 1457, pace: 352, hr: 152, fresh: 0.71, newNets: 38)))
    }

    func testStatsWithoutPositionOmitsKeys() throws {
        var st = StatsCommand(dist: 10, moving: 5, pace: nil, hr: nil, fresh: nil, newNets: 0)
        st.setPosition(lat: nil, lon: nil, acc: nil, age: nil)
        let s = String(decoding: try ProtocolJSON.encode(ScannerCommand.stats(st)), as: UTF8.self)
        XCTAssertFalse(s.contains("\"lat\""), s); XCTAssertFalse(s.contains("\"lon\""), s); XCTAssertFalse(s.contains("\"acc\""), s)
        // Stale fix: dropped, not sent as null.
        st.setPosition(lat: 30.2672, lon: -97.7431, acc: 5, age: 11)
        XCTAssertNil(st.lat); XCTAssertNil(st.acc)
        let stale = String(decoding: try ProtocolJSON.encode(ScannerCommand.stats(st)), as: UTF8.self)
        XCTAssertFalse(stale.contains("lat"), stale)
    }

    func testStatsWithPosition() throws {
        var st = StatsCommand(dist: 10, moving: 5, pace: 300, hr: nil, fresh: 0.5, newNets: 2)
        st.setPosition(lat: 30.26721234, lon: -97.74314567, acc: 4.86, age: 2)
        let data = try ProtocolJSON.encode(ScannerCommand.stats(st))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["lat"] as? Double, 30.267212)
        XCTAssertEqual(obj["lon"] as? Double, -97.743146)
        XCTAssertEqual(obj["acc"] as? Double, 4.9)
        XCTAssertLessThan(data.count, 1024)
        XCTAssertEqual(try ProtocolJSON.decodeCommand(data), .stats(st))
        // Invalid coordinates are not sent.
        st.setPosition(lat: 91, lon: 0, acc: 1, age: 0)
        XCTAssertNil(st.lat)
    }

    func testScannerProfileLite() {
        let lite = ScannerProfile(hello: HelloEvent(fw: "1", model: "pi-zero-2w", bands: ["2.4", "ble"], gps: false,
                                                    compass: false, session: nil))
        XCTAssertTrue(lite.isLite)
        XCTAssertFalse(lite.hasGPS)
        XCTAssertEqual(lite.visibleBands, [.ghz24, .ble])
        XCTAssertFalse(lite.scans(.ghz6))
        XCTAssertEqual(lite.liteSummary, "Lite scanner · 2.4 GHz + BLE · phone GPS")
        XCTAssertEqual(lite.geotagSourceLabel, "Phone")

        let full = ScannerProfile(hello: HelloEvent(fw: "1", model: "pi-zero-2w", bands: ["2.4", "5", "6", "ble"], gps: true,
                                                    compass: true, session: nil))
        XCTAssertFalse(full.isLite)
        XCTAssertNil(full.liteSummary)
        XCTAssertNil(full.geotagSourceLabel)
        XCTAssertEqual(full.visibleBands, RadioBand.allCases)

        // No hello yet: nothing hidden, no lite line.
        XCTAssertFalse(ScannerProfile(hello: nil).isLite)
        XCTAssertEqual(ScannerProfile(hello: nil).visibleBands, RadioBand.allCases)

        // 6E stick but no GPS: still lite (phone geotags), all bands shown.
        let noGPS = ScannerProfile(hello: HelloEvent(fw: "1", model: "m", bands: ["2.4", "5", "6", "ble"], gps: false,
                                                     compass: false, session: nil))
        XCTAssertTrue(noGPS.isLite)
        XCTAssertEqual(noGPS.visibleBands, RadioBand.allCases)
        XCTAssertEqual(noGPS.geotagSourceLabel, "Phone")
    }

    func testSettings() throws {
        let c = try command(#"{"cmd":"settings","flip":false,"fields":["dist","time","pace","hr","elev","heading","wifi","ble","new","fresh"],"bands":{"2.4":true,"5":true,"6":true,"ble":true}}"#)
        XCTAssertEqual(c, .settings(.default))
    }

    func testSettingsWithUnits() throws {
        guard case .settings(let s) = try command(#"{"cmd":"settings","flip":true,"fields":[],"bands":{},"units":"mi"}"#) else { return XCTFail() }
        XCTAssertEqual(s.units, "mi")
        XCTAssertTrue(s.flip)
    }

    func testTime() throws {
        XCTAssertEqual(try command(#"{"cmd":"time","ts":1793975400000}"#), .time(ts: 1793975400000))
    }

    func testUnknownCommandThrows() {
        XCTAssertThrowsError(try command(#"{"cmd":"deauth"}"#))
    }

    // MARK: Round trips

    func testEventRoundTrip() throws {
        let events: [ScannerEvent] = [
            .hello(HelloEvent(fw: "0.1.0", model: "mac-standin", bands: ["2.4", "5"], gps: true, compass: false,
                              session: "s", sim: true)),
            .wifi(WifiEvent(seq: 1, ts: 5, bssid: "aa:bb:cc:dd:ee:ff", ssid: "Café, \"Guest\"", auth: "[ESS]",
                            freq: 6115, ch: 33, rssi: -50, lat: nil, lon: nil, alt: nil, acc: nil)),
            .ble(BleEvent(seq: 2, ts: 6, mac: "11:22:33:44:55:66", name: "", rssi: -90, mfr: nil,
                          lat: 1, lon: 2, alt: 3, acc: 4)),
            .status(StatusEvent(seq: 3, ts: 7, bat: nil, charging: true, gps: GPSFix(fix: 0, sats: 0), heading: nil,
                                radios: ["2.4": 1], adapter: false, rows: 9, session: nil, page: "map")),
            .mark(MarkEvent(seq: 4, ts: 8, lat: nil, lon: nil)),
            .ended(EndedEvent(seq: 5, session: "s", rows: 9, file: nil)),
        ]
        for e in events {
            let data = try ProtocolJSON.encode(e)
            XCTAssertFalse(data.contains(LineFraming.newline), "JSON must be one line")
            XCTAssertEqual(try ProtocolJSON.decodeEvent(data), e)
        }
    }

    func testRowWithoutFixEncodesExplicitNulls() throws {
        let w = ScannerEvent.wifi(WifiEvent(seq: 1, ts: 1, bssid: "a", ssid: "b", auth: "c", freq: 2412, ch: 1,
                                            rssi: -1, lat: nil, lon: nil, alt: nil, acc: nil))
        let s = String(decoding: try ProtocolJSON.encode(w), as: UTF8.self)
        XCTAssertTrue(s.contains(#""lat":null"#), s)
        XCTAssertTrue(s.contains(#""t":"wifi""#), s)
    }

    func testCommandRoundTrip() throws {
        let cmds: [ScannerCommand] = [
            .start(session: "x"), .stop, .replay(from: 7), .time(ts: 42),
            .route(name: "R", points: [[1, 2]], turns: [RouteTurn(lat: 1, lon: 2, dir: "left", street: nil)]),
            .streets(scanned: [], fresh: [[[1, 2], [3, 4]]]),
            .stats(StatsCommand(dist: 1, moving: 2, pace: nil, hr: nil, fresh: nil, newNets: 0)),
            .stats(StatsCommand(dist: 1, moving: 2, pace: nil, hr: nil, fresh: nil, newNets: 0, lat: 30.1, lon: -97.2, acc: 5)),
            .settings(EinkSettings(flip: true, fields: ["dist"], bands: ["ble": false])),
            .settings(EinkSettings(flip: false, fields: [], bands: [:], units: "mi")),
        ]
        for c in cmds {
            let data = try ProtocolJSON.encode(c)
            XCTAssertEqual(try ProtocolJSON.decodeCommand(data), c)
        }
    }

    func testSessionNameFormat() {
        let d = Date(timeIntervalSince1970: 1_793_975_400) // 2026-11-06 ...
        let name = ProtocolJSON.sessionName(for: d, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(name.count, "2026-11-06T08-15-02".count)
        XCTAssertFalse(name.contains(":"))
    }

    func testBandFromFrequency() {
        XCTAssertEqual(RadioBand.wifi(freq: 2437), .ghz24)
        XCTAssertEqual(RadioBand.wifi(freq: 5745), .ghz5)
        XCTAssertEqual(RadioBand.wifi(freq: 5955), .ghz6)
        XCTAssertEqual(RadioBand.wifi(freq: 7115), .ghz6)
        XCTAssertNil(RadioBand.wifi(freq: 900))
    }

    func testChannelFrequencyMapping() {
        XCTAssertEqual(WifiChannel.frequency(channel: 1, band: .ghz24), 2412)
        XCTAssertEqual(WifiChannel.frequency(channel: 14, band: .ghz24), 2484)
        XCTAssertEqual(WifiChannel.frequency(channel: 36, band: .ghz5), 5180)
        XCTAssertEqual(WifiChannel.frequency(channel: 1, band: .ghz6), 5955)
        XCTAssertEqual(WifiChannel.channel(frequency: 5180), 36)
        XCTAssertEqual(WifiChannel.channel(frequency: 2462), 11)
        XCTAssertEqual(WifiChannel.channel(frequency: 6115), 33)
    }

    func testSecurityAuthStrings() {
        XCTAssertEqual(WifiSecurity().wigleAuthMode, "[ESS]")
        XCTAssertEqual(WifiSecurity.wpa2Personal.wigleAuthMode, "[WPA2-PSK-CCMP][ESS]")
        XCTAssertEqual(WifiSecurity([.wpa2Personal, .wpa3Personal]).wigleAuthMode, "[WPA2-PSK-CCMP][RSN-PSK+SAE-CCMP][ESS]")
        XCTAssertEqual(WifiSecurity.wep.wigleAuthMode, "[WEP][ESS]")
    }
}
