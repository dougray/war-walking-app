import XCTest
import SwiftData
@testable import WarWalker

/// Settings > Scanner > Try a demo scanner (App Review has no Pi scanner).
final class DemoScannerCoreTests: XCTestCase {
    func testHelloSaysSimulated() throws {
        let core = DemoScannerCore()
        XCTAssertEqual(core.hello.sim, true)
        XCTAssertEqual(core.hello.model, DemoScannerCore.model)
        XCTAssertEqual(core.hello.seq, 0)
        // On the wire too: the phone decodes the same JSON a Pi would send.
        let line = try ProtocolJSON.encode(ScannerEvent.hello(core.hello))
        guard case .hello(let decoded) = try ProtocolJSON.decodeEvent(line) else { return XCTFail("not a hello") }
        XCTAssertEqual(decoded.sim, true)
    }

    func testSessionRowsReplayAndEnded() {
        var core = DemoScannerCore()
        let replies = core.handle(.start(session: "20261203-100000"))
        guard case .status(let s) = replies.first else { return XCTFail("start must be confirmed by a status") }
        XCTAssertEqual(s.session, "20261203-100000")
        XCTAssertEqual(s.gps.hasFix, true)

        var rows: [ScannerEvent] = []
        for _ in 0..<60 { rows += core.tick(seconds: 1) }
        XCTAssertFalse(rows.isEmpty, "a minute of walking finds networks")
        let seqs = rows.compactMap(\.seq)
        XCTAssertEqual(seqs, Array(seqs.sorted()), "seqs increase")
        for case .wifi(let w) in rows {
            // Locally administered MACs: clearly not real hardware.
            let first = UInt8(w.bssid.prefix(2), radix: 16)!
            XCTAssertEqual(first & 0x02, 0x02, w.bssid)
            XCTAssertNotNil(w.lat)
        }
        XCTAssertEqual(core.handle(.replay(from: seqs[seqs.count - 3])).count, 2)
        guard case .ended(let e) = core.handle(.stop).first else { return XCTFail("stop sends ended") }
        XCTAssertEqual(e.rows, rows.count)
        XCTAssertTrue(core.tick().isEmpty && core.tick().isEmpty && core.tick().isEmpty, "no rows after stop")
    }

    func testBandsTurnedOffAreNotScanned() {
        var core = DemoScannerCore()
        _ = core.handle(.settings(EinkSettings(flip: false, fields: EinkSettings.default.fields,
                                               bands: ["2.4": false, "5": false, "6": false, "ble": true])))
        var rows: [ScannerEvent] = []
        for _ in 0..<60 { rows += core.tick() }
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { if case .ble = $0 { return true } else { return false } })
    }
}

@MainActor
final class DemoScannerRunTests: XCTestCase {
    private func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testManagerEmitsSimHello() async {
        let location = LocationTracker()
        let scanner = ScannerManager(location: location)
        var hellos: [HelloEvent] = []
        scanner.onEvent = { if case .hello(let h) = $0 { hellos.append(h) } }
        scanner.startDemo(tickInterval: 0.05)
        XCTAssertTrue(scanner.demoActive)
        XCTAssertTrue(scanner.isReady)
        XCTAssertEqual(scanner.hello?.sim, true)
        XCTAssertEqual(scanner.connectedName, DemoScannerCore.displayName)
        await wait(0.5)
        XCTAssertEqual(hellos.first?.sim, true, "the demo scanner sends hello with sim: true over the framed link")
        XCTAssertNotNil(scanner.lastStatus, "status arrives every 2 simulated seconds")
        XCTAssertTrue(location.usesSimulatedFixes)
        XCTAssertNotNil(location.latest, "the phone's position follows the demo walk")
        scanner.stopDemo()
        XCTAssertFalse(scanner.demoActive)
        XCTAssertFalse(scanner.isReady)
        XCTAssertNil(scanner.hello)
        XCTAssertFalse(location.usesSimulatedFixes)
        XCTAssertNil(location.latest, "the made-up position is forgotten")
    }

    func testDemoRunIsSimulatedAndNeverUploaded() async throws {
        let container = try WarWalkerSchema.makeContainer(inMemory: true)
        let location = LocationTracker()
        let scanner = ScannerManager(location: location)
        let engine = RunEngine(scanner: scanner, location: location, settings: .shared)
        engine.container = container
        // 0.6 s per simulated second keeps the walk under TrackMath's 12 m/s teleport filter
        // (2.8 m steps are below its 3 m jitter step, so distance is counted every second fix).
        scanner.startDemo(tickInterval: 0.6)
        await wait(0.4)
        engine.start()
        XCTAssertTrue(engine.simulatedScanner, "hello.sim marks the run Simulated from the start")
        XCTAssertEqual(ActiveRunMarker.load()?.simulated, true, "stays Simulated if iOS closes the app mid-run")
        await wait(8) // ~13 simulated seconds of walking
        XCTAssertGreaterThan(engine.networksTotal, 0, "the demo scanner's rows reach the run")
        XCTAssertGreaterThan(engine.distance, 20, "the phone's track follows the demo walk")
        await engine.stop()
        scanner.stopDemo()

        let ctx = container.mainContext
        let run = try XCTUnwrap(try ctx.fetch(FetchDescriptor<RunRecord>()).first)
        XCTAssertTrue(run.simulated)
        XCTAssertGreaterThan(run.apDiscovered, 0)
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<KnownNetwork>()), 0, "made-up networks never become known")
        XCTAssertNil(run.healthWorkoutId, "never saved to Apple Health")

        // WiGLE: refused by the uploader, the queue and the upload-all list.
        let outcome = await RunUploader().upload(run, context: ctx)
        XCTAssertEqual(outcome, .simulated)
        XCTAssertNil(run.wigleTransId)
        XCTAssertTrue(RunUploader.pendingRuns(context: ctx).isEmpty)
        // Strava: refused before any connection or settings check.
        let strava = await StravaUploader().upload(run, context: ctx)
        XCTAssertFalse(strava.ok)
        XCTAssertFalse(strava.retryable)
        XCTAssertNotNil(StravaUploader.refusal(for: run))
        XCTAssertNil(run.stravaActivityId)
    }
}
