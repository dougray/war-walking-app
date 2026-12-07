import XCTest
@testable import WarWalker

final class ShareCardTests: XCTestCase {
    /// A straight line heading north, one point every ~11.1 m (0.0001 deg of latitude).
    func line(_ n: Int) -> [RouteTrim.Point] {
        (0..<n).map { (lat: 30.0 + Double($0) * 0.0001, lon: -97.0) }
    }

    func testTrimCutsBothEnds() {
        let route = line(200) // ~2.2 km
        let out = RouteTrim.trim(route, meters: 150)
        XCTAssertFalse(out.isEmpty)
        XCTAssertGreaterThanOrEqual(RouteTrim.metres(route[0], out.first!), 150)
        XCTAssertGreaterThanOrEqual(RouteTrim.metres(out.last!, route.last!), 150)
        XCTAssertLessThan(out.count, route.count)
    }

    func testShortRouteIsHiddenNotSliced() {
        XCTAssertTrue(RouteTrim.trim(line(20), meters: 150).isEmpty, "~220 m run is too short to trim safely")
    }

    func testZeroTrimKeepsEverything() {
        XCTAssertEqual(RouteTrim.trim(line(20), meters: 0).count, 20)
    }

    func testEmptyAndSinglePoint() {
        XCTAssertTrue(RouteTrim.trim([], meters: 150).isEmpty)
        XCTAssertTrue(RouteTrim.trim(line(1), meters: 150).isEmpty)
    }

    func testProjectorStaysInsideWithPadding() {
        let pts = RouteProjector(line(50) + line(50).map { (lat: $0.lat, lon: $0.lon + 0.002) },
                                 in: CGSize(width: 800, height: 400), padding: 40).points
        XCTAssertEqual(pts.count, 100)
        for p in pts {
            XCTAssertGreaterThanOrEqual(p.x, 39.9); XCTAssertLessThanOrEqual(p.x, 760.1)
            XCTAssertGreaterThanOrEqual(p.y, 39.9); XCTAssertLessThanOrEqual(p.y, 360.1)
        }
    }

    func testNorthIsUp() {
        let pts = RouteProjector(line(10), in: CGSize(width: 400, height: 400), padding: 20).points
        XCTAssertLessThan(pts.last!.y, pts.first!.y)
    }

    @MainActor
    func testCardRendersAt1080x1350() throws {
        let data = ShareCardData(title: "Morning walk", date: "Dec 6, 2026", distance: "3.21", unitLabel: "km",
                                 duration: "28:14", pace: "8:48 /km", networks: 412, newToYou: 96, points: 5000,
                                 streak: 4, wifi24: 200, wifi5: 120, wifi6: 12, ble: 80, demo: true, route: line(100))
        let img = try XCTUnwrap(ShareCardRenderer.image(data))
        XCTAssertEqual(img.size.width * img.scale, 1080)
        XCTAssertEqual(img.size.height * img.scale, 1350)
        // Set TEST_RUNNER_SHARECARD_OUT=/some/file.png to look at the card.
        if let out = ProcessInfo.processInfo.environment["SHARECARD_OUT"], let png = img.pngData() {
            try png.write(to: URL(fileURLWithPath: out))
        }
    }
}

final class QuickPickTests: XCTestCase {
    func testQuickPicksAreShortMediumLong() {
        XCTAssertEqual(QuickPick.allCases.map(\.minutes), [10, 30, 60])
        XCTAssertEqual(QuickPick.short.label, "10 min")
    }
}
