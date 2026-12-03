import XCTest
@testable import WarWalker

final class FramingTests: XCTestCase {
    private func d(_ s: String) -> Data { Data(s.utf8) }
    private func s(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

    func testChunksNeverExceedMTU() {
        let msg = Data(repeating: 0x41, count: 1000)
        for mtu in [20, 23, 182, 244, 509] {
            let chunks = LineFraming.frame([msg], maxChunk: mtu)
            XCTAssertTrue(chunks.allSatisfy { $0.count <= mtu })
            XCTAssertEqual(chunks.reduce(0) { $0 + $1.count }, 1001)
            XCTAssertEqual(chunks.last?.last, LineFraming.newline)
        }
    }

    func testMessageSplitAcrossChunksReassembles() {
        var a = LineAssembler()
        XCTAssertEqual(a.append(d(#"{"t":"ma"#)), [])
        XCTAssertEqual(a.append(d(#"rk","seq":1"#)), [])
        XCTAssertEqual(a.pendingByteCount, 19)
        let lines = a.append(d("}\n"))
        XCTAssertEqual(lines.map(s), [#"{"t":"mark","seq":1}"#])
        XCTAssertEqual(a.pendingByteCount, 0)
    }

    func testMultipleMessagesInOneChunk() {
        var a = LineAssembler()
        let lines = a.append(d("{\"a\":1}\n{\"b\":2}\n{\"c\":3}\n"))
        XCTAssertEqual(lines.map(s), [#"{"a":1}"#, #"{"b":2}"#, #"{"c":3}"#])
    }

    func testChunkEndsMidwayThroughSecondMessage() {
        var a = LineAssembler()
        XCTAssertEqual(a.append(d("{\"a\":1}\n{\"b\"")).map(s), [#"{"a":1}"#])
        XCTAssertEqual(a.append(d(":2}\n{")).map(s), [#"{"b":2}"#])
        XCTAssertEqual(a.append(d("}\n")).map(s), ["{}"])
    }

    func testNewlineAloneInChunkAndEmptyLinesSkipped() {
        var a = LineAssembler()
        XCTAssertEqual(a.append(d("{\"a\":1}")), [])
        XCTAssertEqual(a.append(d("\n")).map(s), [#"{"a":1}"#])
        XCTAssertEqual(a.append(d("\n\n\n")), [])
    }

    func testCRLFTolerated() {
        var a = LineAssembler()
        XCTAssertEqual(a.append(d("{\"a\":1}\r\n")).map(s), [#"{"a":1}"#])
    }

    func testOversizeLineIsDroppedAndStreamRecovers() {
        var a = LineAssembler(maxLineBytes: 16)
        XCTAssertEqual(a.append(d(String(repeating: "x", count: 40))), [])
        XCTAssertEqual(a.pendingByteCount, 0)
        XCTAssertGreaterThan(a.droppedBytes, 0)
        // The tail of the junk line ends at the next newline; after it, valid lines parse.
        XCTAssertEqual(a.append(d("yy\n{\"ok\":1}\n")).map(s), ["yy", #"{"ok":1}"#])
    }

    func testResetDropsHalfLine() {
        var a = LineAssembler()
        _ = a.append(d("{\"half\":"))
        a.reset()
        XCTAssertEqual(a.append(d("{\"a\":1}\n")).map(s), [#"{"a":1}"#])
    }

    /// Encode many real events, chunk at every plausible MTU, feed byte-by-chunk, decode all back.
    func testRoundTripThroughFramingAtManyMTUs() throws {
        let events: [ScannerEvent] = (1...40).map { i in
            i % 3 == 0
                ? .ble(BleEvent(seq: i, ts: Int64(i), mac: "11:22:33:44:55:\(String(format: "%02x", i))",
                                name: "Dev \(i)", rssi: -60 - i, mfr: 76, lat: nil, lon: nil, alt: nil, acc: nil))
                : .wifi(WifiEvent(seq: i, ts: Int64(i), bssid: "aa:bb:cc:dd:ee:\(String(format: "%02x", i))",
                                  ssid: "Net, \"\(i)\"\n", auth: "[WPA2-PSK-CCMP][ESS]", freq: 5180, ch: 36,
                                  rssi: -40 - i, lat: 30.2, lon: -97.7, alt: 160, acc: 3))
        }
        let payloads = try events.map { try ProtocolJSON.encode($0) }
        for mtu in [20, 23, 64, 182, 244, 512] {
            var a = LineAssembler()
            var decoded: [ScannerEvent] = []
            for chunk in LineFraming.frame(payloads, maxChunk: mtu) {
                for line in a.append(chunk) { decoded.append(try ProtocolJSON.decodeEvent(line)) }
            }
            XCTAssertEqual(decoded, events, "mtu \(mtu)")
        }
    }

    func testCommandsShareChunks() throws {
        let cmds: [ScannerCommand] = [.time(ts: 1), .stop]
        let payloads = try cmds.map { try ProtocolJSON.encode($0) }
        let chunks = LineFraming.frame(payloads, maxChunk: 182)
        XCTAssertEqual(chunks.count, 1)
        var a = LineAssembler()
        XCTAssertEqual(try a.append(chunks[0]).map { try ProtocolJSON.decodeCommand($0) }, cmds)
    }

    func testEmptyInput() {
        XCTAssertEqual(LineFraming.chunk(Data(), maxChunk: 20), [])
    }
}
