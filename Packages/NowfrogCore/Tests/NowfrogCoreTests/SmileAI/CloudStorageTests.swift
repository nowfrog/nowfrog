import XCTest
@testable import NowfrogCore

final class CloudStorageTests: XCTestCase {
    func testDecodesTheWorkersAnswer() throws {
        let json = #"{"usedBytes":5290000000,"maxBytes":10737418240,"buckets":[{"name":"smile-ai","bytes":2640000000},"# +
            #"{"name":"nowfrog-backup","bytes":620000000},{"name":"other","bytes":1}],"measuredAt":"2026-12-21T17:20:00Z"}"#
        let s = try JSONDecoder().decode(CloudStorage.self, from: Data(json.utf8))
        XCTAssertEqual(s.usedBytes, 5_290_000_000)
        XCTAssertEqual(s.buckets.map(\.label), ["SmileAI", "nowfrog backup and photo thumbnails", "other"])
        XCTAssertEqual(s.measuredAt, "2026-12-21T17:20:00Z")
    }

    func testTheSmileAIBarShowsTheWholeAccount() {
        let s = CloudStorage(usedBytes: 5_368_709_120, maxBytes: 10_737_418_240, buckets: [])
        XCTAssertEqual(s.asSmile.remainingBytes, 5_368_709_120)
        XCTAssertEqual(s.asSmile.fraction, 0.5, accuracy: 1e-9)
        XCTAssertEqual(SmileFormat.storage(s.asSmile), "5.0 GB / 10.0 GB")
    }

    func testMoreThanTheLimitLeavesNothing() {
        XCTAssertEqual(CloudStorage(usedBytes: 11, maxBytes: 10, buckets: []).asSmile.remainingBytes, 0)
    }
}
