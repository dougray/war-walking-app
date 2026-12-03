import XCTest
@testable import WarWalker

final class WigleCSVTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testHeaderMatchesWigle16() {
        let h = WigleCSV.header(appRelease: "0.1.0", model: "iPhone17,1", release: "27.0", device: "WarWalker-3F2A",
                                display: "iOS 27.0", board: "pi-zero-2w", brand: "Apple")
        let lines = h.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines[0], "WigleWifi-1.6,appRelease=0.1.0,model=iPhone17,1,release=27.0,device=WarWalker-3F2A,display=iOS 27.0,board=pi-zero-2w,brand=Apple,star=Sol,body=3,subBody=0")
        // Exactly the header WiGLE's own Android app writes (ObservationUploader.CSV_COLUMN_HEADERS).
        XCTAssertEqual(lines[1], "MAC,SSID,AuthMode,FirstSeen,Channel,Frequency,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,RCOIs,MfgrId,Type")
        XCTAssertTrue(h.hasSuffix("\n"))
    }

    func testEscaping() {
        XCTAssertEqual(WigleCSV.csvSafe("Home"), "Home")
        XCTAssertEqual(WigleCSV.csvSafe("a,b"), "\"a,b\"")
        XCTAssertEqual(WigleCSV.csvSafe("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(WigleCSV.csvSafe("two\nlines"), "\"two\nlines\"")
        XCTAssertEqual(WigleCSV.csvSafe(""), "")
    }

    func testRowFormat() {
        let f = WigleCSV.makeTimestampFormatter()
        let row = WigleRow(mac: "aa:bb:cc:dd:ee:ff", ssid: "Cafe, Guest", authMode: "[WPA2-PSK-CCMP][ESS]",
                           firstSeen: Date(timeIntervalSince1970: 1_793_975_400), channel: 36, rssi: -67,
                           lat: 30.27903, lon: -97.73863, alt: 162, accuracy: 4, type: .wifi, frequency: 5180)
        XCTAssertEqual(WigleCSV.line(row, formatter: f),
                       "aa:bb:cc:dd:ee:ff,\"Cafe, Guest\",[WPA2-PSK-CCMP][ESS],2026-11-06 14:30:00,36,5180,-67,30.27903,-97.73863,162.0,4.0,,,WIFI\n")
    }

    func testSixGHzKeepsFrequency() {
        let f = WigleCSV.makeTimestampFormatter()
        let row = WigleRow(mac: "a0:b1:c2:d3:e4:f7", ssid: "HomeNet-6E", authMode: "[RSN-SAE-CCMP][ESS]",
                           firstSeen: Date(timeIntervalSince1970: 1_793_975_400), channel: 1, rssi: -71,
                           lat: 30.2672, lon: -97.7431, alt: 151.2, accuracy: 4.5, type: .wifi, frequency: 5955)
        XCTAssertEqual(WigleCSV.line(row, formatter: f),
                       "a0:b1:c2:d3:e4:f7,HomeNet-6E,[RSN-SAE-CCMP][ESS],2026-11-06 14:30:00,1,5955,-71,30.2672,-97.7431,151.2,4.5,,,WIFI\n")
    }

    func testBleRow() {
        let f = WigleCSV.makeTimestampFormatter()
        let row = WigleRow(mac: "11:22:33:44:55:66", ssid: "", authMode: WigleCSV.bleAuthMode,
                           firstSeen: Date(timeIntervalSince1970: 0), channel: 0, rssi: -80,
                           lat: 1.5, lon: -2.25, alt: 0, accuracy: 7.5, type: .ble, mfgrId: 76)
        XCTAssertEqual(WigleCSV.line(row, formatter: f), "11:22:33:44:55:66,,Misc [LE],1970-01-01 00:00:00,,,-80,1.5,-2.25,0.0,7.5,,76,BLE\n")
    }

    func testFirstSeenIsUTC() {
        // WiGLE reads FirstSeen as UTC whatever the phone's time zone.
        XCTAssertEqual(WigleCSV.makeTimestampFormatter().timeZone, TimeZone(identifier: "UTC"))
    }

    func testWriterAppends() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ww-test-\(UUID()).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try WigleCSVWriter(url: url, header: "H1\nH2\n", timeZone: utc)
        w.append(WigleRow(mac: "m", ssid: "s", authMode: "[ESS]", firstSeen: Date(timeIntervalSince1970: 0),
                          channel: 1, rssi: -1, lat: 1, lon: 2, alt: 3, accuracy: 4, type: .wifi, frequency: 2412))
        w.close()
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, "H1\nH2\nm,s,[ESS],1970-01-01 00:00:00,1,2412,-1,1.0,2.0,3.0,4.0,,,WIFI\n")
        XCTAssertEqual(w.rowCount, 1)
    }

    /// #1/#3: a resumed run appends to its CSV, never rewrites it, and cuts a half-written last row.
    func testWriterAppendModeKeepsRowsAndCutsPartialLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ww-test-\(UUID()).csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("H1\nH2\nrow1\nrow2\nhalf-writ".utf8).write(to: url)
        let w = try WigleCSVWriter(url: url, header: "H1\nH2\n", timeZone: utc, append: true)
        XCTAssertEqual(w.rowCount, 2)
        w.append(WigleRow(mac: "m", ssid: "s", authMode: "", firstSeen: Date(timeIntervalSince1970: 0),
                          channel: 0, rssi: -1, lat: 1, lon: 2, alt: 3, accuracy: 4, type: .ble))
        w.close()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8),
                       "H1\nH2\nrow1\nrow2\nm,s,,1970-01-01 00:00:00,,,-1,1.0,2.0,3.0,4.0,,,BLE\n")
        // Append on a missing file writes the header.
        let fresh = FileManager.default.temporaryDirectory.appendingPathComponent("ww-test-\(UUID()).csv")
        defer { try? FileManager.default.removeItem(at: fresh) }
        try WigleCSVWriter(url: fresh, header: "H1\nH2\n", append: true).close()
        XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "H1\nH2\n")
    }

    func testParseRowsRoundTrip() {
        let f = WigleCSV.makeTimestampFormatter()
        let rows = [
            WigleRow(mac: "a0:b1:c2:d3:e4:f7", ssid: "say \"hi\",\nthere", authMode: "[ESS]",
                     firstSeen: Date(timeIntervalSince1970: 1_793_975_400), channel: 1, rssi: -71,
                     lat: 30.2672, lon: -97.7431, alt: 151.2, accuracy: 4.5, type: .wifi, frequency: 5955),
            WigleRow(mac: "11:22:33:44:55:66", ssid: "Café ☕", authMode: WigleCSV.bleAuthMode,
                     firstSeen: Date(timeIntervalSince1970: 1_793_975_401), channel: 0, rssi: -80,
                     lat: 1.5, lon: -2.25, alt: 0, accuracy: 7.5, type: .ble, mfgrId: 76),
        ]
        let text = WigleCSV.header(appRelease: "x", model: "m", device: "d", display: "p", board: "b", brand: "Apple")
            + rows.map { WigleCSV.line($0, formatter: f) }.joined()
        XCTAssertEqual(WigleCSV.parseRows(text), rows)
        // Legacy 1.4 files still read (no Frequency column).
        let legacy = "WigleWifi-1.4,appRelease=x\nMAC,SSID,AuthMode,FirstSeen,Channel,RSSI,CurrentLatitude,CurrentLongitude,AltitudeMeters,AccuracyMeters,Type\n"
            + "aa:bb:cc:dd:ee:ff,Home,[ESS],2026-11-06 14:30:00,36,-67,30.27903,-97.73863,162.0,4.0,WIFI\n"
        XCTAssertEqual(WigleCSV.parseRows(legacy).first?.channel, 36)
    }
}

final class WigleClientTests: XCTestCase {
    func testBasicAuth() {
        XCTAssertEqual(WigleClient.basicAuth(name: "AIDabc", token: "secret"),
                       "Basic " + Data("AIDabc:secret".utf8).base64EncodedString())
    }

    func testMultipartBody() {
        let body = String(decoding: WigleClient.multipartBody(fileName: "W.csv", fileData: Data("x,y".utf8), boundary: "B"), as: UTF8.self)
        XCTAssertEqual(body, "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"W.csv\"\r\nContent-Type: text/csv\r\n\r\nx,y\r\n--B--\r\n")
    }

    func testFriendlyMessagesMatchAndroid() {
        XCTAssertTrue(WigleError.http(code: 401).friendlyMessage.contains("API Name/Token"))
        XCTAssertTrue(WigleError.http(code: 429).friendlyMessage.contains("limiting"))
        XCTAssertTrue(WigleError.http(code: 503).friendlyMessage.contains("having trouble"))
        XCTAssertTrue(WigleError.network.friendlyMessage.contains("Can't reach WiGLE"))
        XCTAssertTrue(WigleError.http(code: 503).isTransient)
        XCTAssertFalse(WigleError.http(code: 401).isTransient)
    }

    func testUploadDecoding() throws {
        let r = try JSONDecoder().decode(WigleUploadResponse.self, from: Data(#"{"success":true,"transid":"20261106-00123"}"#.utf8))
        XCTAssertEqual(r.transid, "20261106-00123")
        let stats = try JSONDecoder().decode(WigleUserStats.self, from: Data(#"{"success":true,"rank":10,"statistics":{"rank":9,"discoveredWiFi":1234,"userName":"x"}}"#.utf8))
        XCTAssertEqual(stats.statistics?.discoveredWiFi, 1234)
    }

    func testUploadDecodingNestedTransid() throws {
        // The shape WiGLE actually returns (and its own Android app reads).
        let json = #"{"success":true,"results":{"transids":[{"file":"WigleWifi_x.csv","size":1200,"transId":"20261110-00042"}]}}"#
        let r = try JSONDecoder().decode(WigleUploadResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.success, true)
        XCTAssertEqual(r.transid, "20261110-00042")
        let failed = try JSONDecoder().decode(WigleUploadResponse.self, from: Data(#"{"success":false,"message":"bad file"}"#.utf8))
        XCTAssertEqual(failed.success, false)
        XCTAssertNil(failed.transid)
        XCTAssertEqual(failed.message, "bad file")
    }
}

final class ScannerSessionLogTests: XCTestCase {
    func testSeqStampingAndReplay() {
        var log = ScannerSessionLog(session: "s1")
        for i in 0..<5 {
            log.append(.wifi(WifiEvent(seq: 0, ts: Int64(i), bssid: "aa:00:00:00:00:0\(i % 3)", ssid: "", auth: "[ESS]",
                                       freq: i % 2 == 0 ? 2412 : 5180, ch: 0, rssi: -1, lat: nil, lon: nil, alt: nil, acc: nil)))
        }
        log.append(.mark(MarkEvent(seq: 0, ts: 9, lat: nil, lon: nil)))
        XCTAssertEqual(log.events.map(\.seq), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(log.lastSeq, 6)
        XCTAssertEqual(log.replay(from: 4).map(\.seq), [5, 6])
        XCTAssertEqual(log.replay(from: 6).count, 0)
        let st = log.stampUnlogged(.status(StatusEvent(seq: 0, ts: 0, bat: nil, charging: false, gps: GPSFix(fix: 0, sats: 0), heading: nil, radios: [:], adapter: false, rows: 0, session: "s1", page: nil)))
        XCTAssertEqual(st.seq, 7)
        XCTAssertEqual(log.events.count, 6, "status is not logged")
        XCTAssertEqual(log.append(.mark(MarkEvent(seq: 0, ts: 1, lat: nil, lon: nil))).seq, 8)
        XCTAssertEqual(log.replay(from: 6).map(\.seq), [8])
        XCTAssertEqual(log.rows, 5)
        XCTAssertEqual(log.radios["2.4"], 3) // aa..00, aa..02, aa..01 on 2.4 (i = 0, 2, 4)
        XCTAssertEqual(log.radios["5"], 2)
    }
}
