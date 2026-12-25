import XCTest
@testable import NowfrogCore

final class SmokeTests: XCTestCase {
    /// The version shown in Settings comes from the bundle, never from a constant (it said 0.1.0 on 1.0.0 (55)).
    func testVersionComesFromTheBundle() {
        XCTAssertEqual(NowfrogCore.versionLabel(["CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "55"]), "1.0.0 (55)")
    }
}
