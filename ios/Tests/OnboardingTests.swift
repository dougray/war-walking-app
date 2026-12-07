import XCTest
@testable import WarWalker

final class OnboardingTests: XCTestCase {
    func testThreePagesWithPlainPromises() {
        XCTAssertEqual(OnboardingView.pages.count, 3)
        let all = OnboardingView.pages.map(\.title).joined(separator: " ").lowercased()
        XCTAssertTrue(all.contains("listens only"))
        XCTAssertTrue(all.contains("stays on your phone"))
    }

    func testSeenFlagPersistsAndDefaultsOff() {
        let d = UserDefaults(suiteName: "onboarding-test-\(UUID().uuidString)")!
        XCTAssertFalse(AppSettings(defaults: d).onboardingSeen)
        let s = AppSettings(defaults: d)
        s.onboardingSeen = true
        XCTAssertTrue(AppSettings(defaults: d).onboardingSeen)
    }

    func testShareTrimDefaultsOnAndPersists() {
        let d = UserDefaults(suiteName: "share-test-\(UUID().uuidString)")!
        let s = AppSettings(defaults: d)
        XCTAssertTrue(s.shareHidesEnds)
        s.shareHidesEnds = false
        XCTAssertFalse(AppSettings(defaults: d).shareHidesEnds)
    }
}
