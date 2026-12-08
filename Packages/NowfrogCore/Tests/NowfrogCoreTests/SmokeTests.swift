import XCTest
@testable import NowfrogCore

final class SmokeTests: XCTestCase {
    func testVersion() {
        XCTAssertEqual(NowfrogCore.version, "0.1.0")
    }
}
