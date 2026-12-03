import XCTest
@testable import WarWalker

/// Decodes the shared golden fixtures written by the Pi reference implementation
/// (docs/protocol/fixtures, regenerate with generate.py) so iOS, Android and the
/// Pi agree byte for byte on the wire format.
final class FixtureTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/protocol/fixtures")

    func data(_ name: String) throws -> Data {
        try Data(contentsOf: Self.dir.appendingPathComponent(name))
    }

    func lines(_ name: String) throws -> [Data] {
        try data(name).split(separator: LineFraming.newline).map { Data($0) }
    }

    /// JSON objects compared as values (key order and 4.0 vs 4 don't matter).
    func sameJSON(_ a: Data, _ b: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        let x = try JSONSerialization.jsonObject(with: a) as? NSDictionary
        let y = try JSONSerialization.jsonObject(with: b) as? NSDictionary
        XCTAssertEqual(x, y, file: file, line: line)
    }

    func testEveryEventDecodesAndRoundTrips() throws {
        let ls = try lines("events.jsonl")
        let events = try ls.map(ProtocolJSON.decodeEvent)
        XCTAssertEqual(Set(events.map(\.type)), ["hello", "wifi", "ble", "status", "mark", "ended", "future"])
        for (line, e) in zip(ls, events) {
            let again = try ProtocolJSON.encode(e)
            XCTAssertEqual(try ProtocolJSON.decodeEvent(again), e)
            if case .unknown = e { continue }
            try sameJSON(line, again)
        }
        // Edge cases.
        let wifi = events.compactMap { if case .wifi(let w) = $0 { return w } else { return nil } }
        XCTAssertEqual(wifi.first { $0.freq == 5955 }?.band, .ghz6) // 6 GHz channel 1, not 2.4 GHz channel 1
        XCTAssertEqual(wifi.first { $0.freq == 5955 }?.ch, 1)
        XCTAssertTrue(wifi.contains { $0.ssid == "" })
        XCTAssertTrue(wifi.contains { $0.ssid == "Café ☕ 東京 🛜" })
        XCTAssertTrue(wifi.contains { $0.ssid == "say \"hi\", \\ back\nslash\t\u{01}" })
        XCTAssertTrue(wifi.contains { $0.ssid == "e\u{301} combining" })
        let noFix = wifi.first { $0.ssid == "NoFixYet" }
        XCTAssertNil(noFix?.lat); XCTAssertNil(noFix?.acc)
        let statuses = events.compactMap { if case .status(let s) = $0 { return s } else { return nil } }
        XCTAssertTrue(statuses.contains { $0.gps.hasFix })
        XCTAssertTrue(statuses.contains { !$0.gps.hasFix })
        XCTAssertEqual(events.last, .unknown(type: "future", seq: 99))
        let ble = events.compactMap { if case .ble(let b) = $0 { return b } else { return nil } }
        XCTAssertTrue(ble.contains { $0.mfr == nil && $0.name.isEmpty })
    }

    func testEveryCommandDecodesAndRoundTrips() throws {
        let ls = try lines("commands.jsonl")
        let cmds = try ls.map(ProtocolJSON.decodeCommand)
        XCTAssertEqual(Set(cmds.map(\.name)), ["start", "stop", "replay", "route", "streets", "stats", "settings", "time"])
        for (line, c) in zip(ls, cmds) {
            let again = try ProtocolJSON.encode(c)
            XCTAssertEqual(try ProtocolJSON.decodeCommand(again), c)
            try sameJSON(line, again)
        }
    }

    func testChunkedStreamsReassemble() throws {
        let stream = try data("stream.jsonl")
        let expected = stream.split(separator: LineFraming.newline).map { Data($0) }
        for size in [20, 185] {
            let hex = try String(contentsOf: Self.dir.appendingPathComponent("stream-chunks-\(size).hex"), encoding: .utf8)
            let chunks = hex.split(separator: "\n").map { Data(hexString: String($0)) }
            XCTAssertTrue(chunks.dropLast().allSatisfy { $0.count == size })
            var asm = LineAssembler()
            var got: [Data] = []
            for c in chunks { got += asm.append(c) }
            XCTAssertEqual(got, expected, "MTU payload \(size)")
            XCTAssertEqual(asm.pendingByteCount, 0)
            XCTAssertEqual(try got.map(ProtocolJSON.decodeEvent).count, expected.count)
            // The Swift sender chunks the same bytes the same way.
            XCTAssertEqual(LineFraming.chunk(stream, maxChunk: size), chunks)
        }
    }

    func testLineCap() throws {
        let at = try data("line-at-cap.jsonl")
        XCTAssertEqual(at.count, 64 * 1024 + 1)
        var asm = LineAssembler()
        var got: [Data] = []
        for c in LineFraming.chunk(at, maxChunk: 185) { got += asm.append(c) }
        XCTAssertEqual(got.count, 1)
        if case .streets(_, let fresh) = try ProtocolJSON.decodeCommand(got[0]) {
            XCTAssertFalse(fresh.isEmpty)
        } else { XCTFail("not streets") }

        let over = try data("line-over-cap.jsonl")
        var asm2 = LineAssembler()
        var got2: [Data] = []
        for c in LineFraming.chunk(over, maxChunk: 185) { got2 += asm2.append(c) }
        XCTAssertTrue(got2.isEmpty)
        XCTAssertGreaterThan(asm2.droppedBytes, 64 * 1024)
        // ...and the next line still comes through.
        XCTAssertEqual(asm2.append(Data("{\"cmd\":\"stop\"}\n".utf8)).count, 1)
    }

    struct Step: Decodable {
        var dir: String
        var msg: JSONValue
    }

    enum JSONValue: Decodable {
        case object(Data), text(String)
        init(from d: Decoder) throws {
            if let s = try? d.singleValueContainer().decode(String.self) { self = .text(s); return }
            let any = try d.singleValueContainer().decode(AnyJSON.self)
            self = .object(try JSONSerialization.data(withJSONObject: any.value))
        }
    }

    struct AnyJSON: Decodable {
        let value: Any
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if c.decodeNil() { value = NSNull() }
            else if let b = try? c.decode(Bool.self) { value = b }
            else if let i = try? c.decode(Int64.self) { value = i }
            else if let n = try? c.decode(Double.self) { value = n }
            else if let s = try? c.decode(String.self) { value = s }
            else if let a = try? c.decode([AnyJSON].self) { value = a.map(\.value) }
            else { value = try c.decode([String: AnyJSON].self).mapValues(\.value) }
        }
    }

    func script(_ name: String) throws -> [(dir: String, data: Data?)] {
        try lines(name).map { line in
            let s = try JSONDecoder().decode(Step.self, from: line)
            if case .object(let d) = s.msg { return (s.dir, d) }
            return (s.dir, nil)
        }
    }

    /// #2: the phone side of replay-gap.jsonl: asks from its first gap, ends with none.
    func testReplayGapScript() throws {
        var t = SeqTracker()
        var reasks: [Int] = []
        for step in try script("replay-gap.jsonl") {
            guard let d = step.data else { continue }
            if step.dir == "phone" {
                guard case .replay(let from) = try ProtocolJSON.decodeCommand(d) else { continue }
                XCTAssertEqual(from, t.replayFrom, "the scanner was asked from the phone's first gap")
                XCTAssertEqual(t.beginReplay(), from)
                continue
            }
            let e = try ProtocolJSON.decodeEvent(d)
            switch e {
            case .hello: break
            case .status(let s):
                t.insert(s.seq)
                if let r = t.noteStatus() { reasks.append(r) }
            default:
                if let seq = e.seq { t.noteRow(seq); t.insert(seq) }
            }
        }
        XCTAssertTrue(reasks.isEmpty)
        XCTAssertFalse(t.hasGaps)
        XCTAssertEqual(t.floor, 14)
    }

    /// session-rollover.jsonl: the old session's `ended` comes first, then seq
    /// restarts at 1 with a status naming the phone's session.
    func testRolloverScript() throws {
        var sawStart = false
        var afterStart: [ScannerEvent] = []
        for step in try script("session-rollover.jsonl") {
            guard let d = step.data else { continue }
            if step.dir == "phone" {
                if case .start = try ProtocolJSON.decodeCommand(d) { sawStart = true }
                continue
            }
            if sawStart { afterStart.append(try ProtocolJSON.decodeEvent(d)) }
        }
        guard case .ended(let old) = afterStart.first else { return XCTFail("expected ended first") }
        XCTAssertTrue(old.session.hasPrefix("boot-"))
        guard case .status(let confirm) = afterStart[1] else { return XCTFail("expected a confirming status") }
        XCTAssertEqual(confirm.session, "2026-11-06T08-15-02")
        XCTAssertEqual(confirm.seq, 1)
    }
}

extension Data {
    init(hexString: String) {
        var d = Data(capacity: hexString.count / 2)
        var i = hexString.startIndex
        while i < hexString.endIndex {
            let j = hexString.index(i, offsetBy: 2)
            d.append(UInt8(hexString[i..<j], radix: 16)!)
            i = j
        }
        self = d
    }
}
