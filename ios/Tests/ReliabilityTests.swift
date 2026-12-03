import XCTest
import SwiftData
@testable import WarWalker

/// Review fixes: replay gaps (#2), resume (#3), saved-run resurrection (#1),
/// streets size (#6), stale watch start (#7), reconnect before rollover confirm (#8).
final class SeqTrackerTests: XCTestCase {
    func testFloorFoldsContiguousSeqs() {
        var t = SeqTracker()
        XCTAssertTrue(t.insert(1)); XCTAssertTrue(t.insert(2)); XCTAssertTrue(t.insert(5))
        XCTAssertFalse(t.insert(2))
        XCTAssertTrue(t.insert(0)) // hello: not tracked, never a duplicate
        XCTAssertEqual(t.floor, 2)
        XCTAssertEqual(t.maxSeen, 5)
        XCTAssertTrue(t.hasGaps)
        XCTAssertEqual(t.replayFrom, 2) // replay asks for seq > 2, not > 5
        t.insert(3); t.insert(4)
        XCTAssertEqual(t.floor, 5)
        XCTAssertFalse(t.hasGaps)
        XCTAssertTrue(t.above.isEmpty)
    }

    /// #2: an unlogged status inside the replayed range is counted present; nothing is re-asked.
    func testReplaySettlesUnloggedStatusGaps() {
        var t = SeqTracker()
        for s in 1...4 { t.insert(s) }
        XCTAssertEqual(t.beginReplay(), 4)
        for s in [5, 6, 8, 9, 10] { t.noteRow(s); t.insert(s) } // 7 was a status, never logged
        t.insert(11); XCTAssertNil(t.noteStatus())
        t.noteRow(12); t.insert(12)
        t.insert(13); XCTAssertNil(t.noteStatus())
        t.insert(14); XCTAssertNil(t.noteStatus()) // third status: settles, no gaps left
        XCTAssertNil(t.replay)
        XCTAssertFalse(t.hasGaps)
        XCTAssertEqual(t.floor, 14)
    }

    /// #2: the scanner dropped the start of a big replay (queue cap): ask again from the gap.
    func testTruncatedReplayIsAskedAgain() {
        var t = SeqTracker()
        for s in 1...3 { t.insert(s) }
        XCTAssertEqual(t.beginReplay(), 3)
        for s in 50...60 { t.noteRow(s); t.insert(s) } // 4...49 lost
        var again: Int?
        for s in 61...63 { t.insert(s); again = t.noteStatus() ?? again }
        XCTAssertEqual(again, 3)
        XCTAssertEqual(t.firstMissing, 4)
        for s in 4...49 { t.noteRow(s); t.insert(s) }
        again = nil
        for s in 64...66 { t.insert(s); again = t.noteStatus() ?? again }
        XCTAssertNil(again)
        XCTAssertFalse(t.hasGaps)
    }

    func testGivesUpOnGapsTheScannerCannotFill() {
        var t = SeqTracker()
        t.insert(1); t.insert(10)
        var asks = 0
        var next = 100
        _ = t.beginReplay()
        for _ in 0..<10 {
            var r: Int?
            for _ in 0..<SeqTracker.statusesToSettle { t.insert(next); next += 1; r = t.noteStatus() ?? r }
            if r != nil { asks += 1 } else { break }
        }
        XCTAssertLessThan(asks, SeqTracker.maxStuckRounds)
        XCTAssertFalse(t.hasGaps)
    }

    /// #3: the sidecar reloads the seqs after the last session line.
    func testSidecarRoundTrip() {
        var text = SeqTracker.sessionLine("old")
        for s in [1, 2, 3] { text += SeqTracker.line(seq: s) }
        text += SeqTracker.sessionLine("2026-11-06T08-15-02")
        for s in [1, 2, 4, 5] { text += SeqTracker.line(seq: s) }
        let (t, session) = SeqTracker.load(text)
        XCTAssertEqual(session, "2026-11-06T08-15-02")
        XCTAssertEqual(t.floor, 2)
        XCTAssertEqual(t.maxSeen, 5)
        XCTAssertEqual(t.replayFrom, 2)
        XCTAssertEqual(SeqTracker.load("").scannerSession, nil)
    }

    func testGapWorthReplaying() {
        var t = SeqTracker()
        t.insert(1); t.insert(3)
        XCTAssertFalse(RunEngine.gapWorthReplaying(t)) // 2 may still be in flight
        t.insert(9)
        XCTAssertTrue(RunEngine.gapWorthReplaying(t))
    }
}

final class ReconnectTests: XCTestCase {
    let run = "2026-11-06T08-15-02"

    /// #8: reconnect after `start` but before the scanner confirmed: old seqs must go.
    func testReconnectBeforeRolloverConfirmResetsSeqs() {
        XCTAssertEqual(RunEngine.reconnectAction(helloSession: run, run: run, scannerSession: run,
                                                 seqSession: "boot", awaitingSession: true),
                       .replay(session: run, resetSeqs: true))
    }

    func testReconnectSameSessionKeepsSeqs() {
        XCTAssertEqual(RunEngine.reconnectAction(helloSession: run, run: run, scannerSession: run,
                                                 seqSession: run, awaitingSession: false),
                       .replay(session: run, resetSeqs: false))
    }

    func testReconnectOnFollowedScannerSession() {
        XCTAssertEqual(RunEngine.reconnectAction(helloSession: "boot", run: run, scannerSession: "boot",
                                                 seqSession: "boot", awaitingSession: false),
                       .replay(session: "boot", resetSeqs: false))
    }

    func testOtherOrUnknownSessionRollsOver() {
        XCTAssertEqual(RunEngine.reconnectAction(helloSession: "other", run: run, scannerSession: run,
                                                 seqSession: run, awaitingSession: false), .rollover)
        XCTAssertEqual(RunEngine.reconnectAction(helloSession: nil, run: run, scannerSession: run,
                                                 seqSession: run, awaitingSession: false), .rollover)
    }
}

@MainActor
final class ResumeTests: XCTestCase {
    /// #1: a run whose RunRecord was saved is never resumed.
    func testSavedSessionIsDetected() throws {
        let container = try WarWalkerSchema.makeContainer(inMemory: true)
        let ctx = container.mainContext
        XCTAssertFalse(RunEngine.isSaved(session: "2026-11-06T08-15-02", context: ctx))
        ctx.insert(RunRecord(sessionName: "2026-11-06T08-15-02", startTime: Date(), endTime: Date()))
        try ctx.save()
        XCTAssertTrue(RunEngine.isSaved(session: "2026-11-06T08-15-02", context: ctx))
        XCTAssertFalse(RunEngine.isSaved(session: "2026-11-06T09-00-00", context: ctx))
    }

    /// #3: counts come back from the CSV on resume.
    func testAccumulatorRestoresFromCSVRows() {
        let t = Date(timeIntervalSince1970: 1_793_975_400)
        let rows = [
            WigleRow(mac: "aa:00:00:00:00:01", ssid: "A", authMode: "[ESS]", firstSeen: t, channel: 1, rssi: -60,
                     lat: 30, lon: -97, alt: 0, accuracy: 5, type: .wifi, frequency: 2412),
            WigleRow(mac: "aa:00:00:00:00:01", ssid: "A", authMode: "[ESS]", firstSeen: t.addingTimeInterval(10), channel: 1,
                     rssi: -50, lat: 30.001, lon: -97, alt: 0, accuracy: 5, type: .wifi, frequency: 2412),
            WigleRow(mac: "aa:00:00:00:00:02", ssid: "6E", authMode: "[ESS]", firstSeen: t, channel: 1, rssi: -70,
                     lat: 30, lon: -97, alt: 0, accuracy: 5, type: .wifi, frequency: 5955),
            WigleRow(mac: "bb:00:00:00:00:01", ssid: "", authMode: WigleCSV.bleAuthMode, firstSeen: t, channel: 0, rssi: -80,
                     lat: 30, lon: -97, alt: 0, accuracy: 5, type: .ble),
        ]
        var a = RunAccumulator(knownBefore: [NetworkKey.ble("bb:00:00:00:00:01")])
        a.restore(rows)
        XCTAssertEqual(a.count(.ghz24), 1)
        XCTAssertEqual(a.count(.ghz6), 1) // channel 1 + 5955 MHz is 6 GHz, not 2.4
        XCTAssertEqual(a.count(.ble), 1)
        XCTAssertEqual(a.totalUnique, 3)
        XCTAssertEqual(a.newToYou, 2)
        XCTAssertEqual(a.rowsLogged, 4)
        XCTAssertEqual(a.sightings[NetworkKey.wifi("aa:00:00:00:00:01")]?.bestRSSI, -50)
        XCTAssertEqual(a.sightings[NetworkKey.wifi("aa:00:00:00:00:01")]?.count, 2)
    }
}

final class StreetsBudgetTests: XCTestCase {
    /// #6: 250 + 250 streets at full precision used to encode to ~76 KB (over the 64 KB line cap).
    func testFullStreetSetFitsOneLine() {
        func line(_ i: Int) -> Polyline {
            (0..<6).map { k in [30.123456789012345 + Double(i) * 0.000123456789 + Double(k) * 1e-4,
                                -97.987654321098765 - Double(i) * 0.000123456789 - Double(k) * 1e-4] }
        }
        let scanned = (0..<250).map(line), fresh = (250..<500).map(line)
        XCTAssertGreaterThan(StreetsBudget.encodedSize(scanned: scanned, fresh: fresh), 64 * 1024)
        let fit = StreetsBudget.fit(scanned: scanned, fresh: fresh)
        let size = StreetsBudget.encodedSize(scanned: fit.scanned, fresh: fit.fresh)
        XCTAssertLessThanOrEqual(size, StreetsBudget.maxBytes)
        XCTAssertFalse(fit.scanned.isEmpty)
        XCTAssertFalse(fit.fresh.isEmpty)
        // Nearest first is kept: the first line survives, rounded to 5 decimals.
        XCTAssertEqual(fit.scanned[0][0], [30.12346, -97.98765])
        // It goes through the receiver's assembler as one line.
        var asm = LineAssembler()
        let data = try! ProtocolJSON.encode(ScannerCommand.streets(scanned: fit.scanned, fresh: fit.fresh))
        var lines: [Data] = []
        for c in LineFraming.frame([data], maxChunk: 185) { lines += asm.append(c) }
        XCTAssertEqual(lines.count, 1)
    }

    func testSmallSetIsOnlyRounded() {
        let s: [Polyline] = [[[30.1234567, -97.1234567], [30.2, -97.2]]]
        let fit = StreetsBudget.fit(scanned: s, fresh: [])
        XCTAssertEqual(fit.scanned, [[[30.12346, -97.12346], [30.2, -97.2]]])
    }
}

final class WatchStartTests: XCTestCase {
    /// #7: a startRun queued on the watch for an hour starts nothing.
    func testStaleStartIgnored() {
        let now = Date()
        XCTAssertTrue(WatchMessage.startIsFresh(now.addingTimeInterval(-5), now: now))
        XCTAssertFalse(WatchMessage.startIsFresh(now.addingTimeInterval(-3600), now: now))
        XCTAssertFalse(WatchMessage.startIsFresh(nil, now: now))
    }

    func testStopAppliesOnlyToTheCurrentRun() {
        let runStart = Date()
        XCTAssertTrue(WatchMessage.stopApplies(runStart.addingTimeInterval(600), runStart: runStart))
        XCTAssertFalse(WatchMessage.stopApplies(runStart.addingTimeInterval(-3600), runStart: runStart))
        XCTAssertTrue(WatchMessage.stopApplies(nil, runStart: runStart))
    }

    /// #5: only a background start without Always lacks phone GPS.
    func testBackgroundStartNeedsAlways() {
        XCTAssertTrue(RunEngine.backgroundStartLacksGPS(authorization: .authorizedWhenInUse, appActive: false))
        XCTAssertFalse(RunEngine.backgroundStartLacksGPS(authorization: .authorizedAlways, appActive: false))
        XCTAssertFalse(RunEngine.backgroundStartLacksGPS(authorization: .authorizedWhenInUse, appActive: true))
        XCTAssertTrue(RunEngine.shouldOfferAlways(authorization: .authorizedWhenInUse, alreadyAsked: false))
        XCTAssertFalse(RunEngine.shouldOfferAlways(authorization: .authorizedWhenInUse, alreadyAsked: true))
        XCTAssertFalse(RunEngine.shouldOfferAlways(authorization: .authorizedAlways, alreadyAsked: false))
    }

    func testStepsPendingSummary() {
        let s = Scoring.summaryLine(steps: 0, source: .none, sensorSteps: 4000, networks: 12, pending: true)
        XCTAssertEqual(s.line, "Steps pending · 12 networks")
        XCTAssertNotNil(s.note)
    }

    func testTransactionLookupByFileName() throws {
        let json = #"{"success":true,"results":[{"transid":"20261106-00001","fileName":"WigleWifi_2026-11-06T08-15-02.csv"},{"transid":"x","fileName":"other.csv"}]}"#
        let r = try JSONDecoder().decode(WigleTransactionsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.transid(forFile: "WigleWifi_2026-11-06T08-15-02.csv"), "20261106-00001")
        XCTAssertNil(r.transid(forFile: "missing.csv"))
    }
}
