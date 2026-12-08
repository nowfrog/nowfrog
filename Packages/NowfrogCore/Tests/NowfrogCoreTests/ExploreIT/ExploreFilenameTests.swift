import XCTest
@testable import NowfrogCore

final class ExploreFilenameTests: XCTestCase {
    func testRejectsAnythingThatCouldLeaveTheFolder() {
        for bad in ["..", ".", "a/../b", #"..\x"#, "", ".hidden", "a/b.jpg", #"a\b.jpg"#, "x..jpg", " a.jpg", "(1).jpg",
                    String(repeating: "a", count: 202), "photo.jpg\u{0}", "é.jpg", "../etc/passwd", "%2e%2e"] {
            XCTAssertFalse(ExploreFilename.isSafe(bad), bad)
        }
    }

    func testAcceptsTheWorkersNames() {
        for good in ["0f1d2c3b-aaaa-4bbb-8ccc-123456789abc.JPG", "a.jpeg", "x_y-z.webp", "IMG_0001.HEIC", "_a.png", "a", "a b.jpg", "IMG_0001 (1).JPG"] {
            XCTAssertTrue(ExploreFilename.isSafe(good), good)
        }
    }

    func testPathStaysInsideTheFolder() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ex-folder", isDirectory: true)
        XCTAssertEqual(ExploreFilename.path(in: dir, "a.jpg")?.lastPathComponent, "a.jpg")
        XCTAssertNil(ExploreFilename.path(in: dir, "../a.jpg"))
        XCTAssertNil(ExploreFilename.path(in: dir, ".."))
        XCTAssertNil(ExploreFilename.path(in: dir, ""))
    }

    func testUnsafeServerNamesAreDroppedWhenDecoding() throws {
        let json = #"[{"id":"a","filename":"a.jpg","rating":0,"timestamp":1},{"id":"b","filename":"../../x","rating":0,"timestamp":1}]"#
        XCTAssertThrowsError(try JSONDecoder().decode(ExplorePhoto.self, from: Data(#"{"id":"b","filename":"..","rating":0,"timestamp":1}"#.utf8)))
        let list = try ExplorePhoto.decodeList(Data(json.utf8))
        XCTAssertEqual(list.map(\.id), ["a"])
    }

    func testTheStoreNeverTouchesFilesOutsideItsFolders() async throws {
        let dir = try makeTempDir(self)
        let outside = dir.appendingPathComponent("victim.jpg")
        try Data("keep".utf8).write(to: outside)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let cache = dir.appendingPathComponent("cache/inner", isDirectory: true)
        let store = ExploreStore(mirrors: MirrorStore(store: state), queue: queue, activityDirectory: dir.appendingPathComponent("log"),
                                 filesDirectory: dir.appendingPathComponent("files"), cacheDirectory: cache, now: { Date() })
        let evil = ExplorePhoto(id: "e", filename: "../../victim.jpg", hashtags: "", rating: 0, timestamp: 1, createdAt: nil)
        try await store.merge(photos: [evil], settings: [:])
        try await store.merge(photos: [], settings: [:]) // drops it: would remove its cached original
        XCTAssertTrue(fileExists(outside))
        let local = await store.localOriginal("../../victim.jpg")
        XCTAssertNil(local)
    }
}
