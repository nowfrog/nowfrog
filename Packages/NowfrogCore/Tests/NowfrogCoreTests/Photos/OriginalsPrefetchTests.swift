import Foundation
import XCTest
@testable import NowfrogCore

/// The background download of originals: what goes first, how many at once, and where it stops.
final class OriginalsPrefetchTests: XCTestCase {
    private func photo(_ id: String, _ taken: String?, video: Bool = false) -> PhotoEntry {
        PhotoEntry(id: id, path: "2019/\(id).jpg", taken: taken, kind: video ? "video" : "photo")
    }

    func testRecentFirstSkipsVideosAndPutsUndatedLast() {
        let photos = [photo("old", "2015-01-01T10:00:00"), photo("nodate", nil), photo("new", "2024-06-01T09:00:00"),
                      photo("clip", "2025-01-01T00:00:00", video: true), photo("mid", "2019-03-03T03:03:03")]
        XCTAssertEqual(OriginalsPrefetchQueue.recentFirst(photos), ["new", "mid", "old", "nodate"])
    }

    func testFocusGoesFirstThenTheMostRecentNeverWhatIsCached() {
        var q = OriginalsPrefetchQueue(capBytes: nil)
        q.setLibrary(["p1", "p2", "p3", "p4", "p5"], cached: ["p2"])
        q.focus(on: ["p4", "x-not-in-library", "p2"])
        XCTAssertEqual(q.next(), "p4", "what the grid shows first")
        XCTAssertEqual(q.next(), "p1", "then the newest not on the phone (p2 is cached)")
        XCTAssertNil(q.next(), "two at a time")
        q.finished("p4", bytes: 3_000_000)
        XCTAssertEqual(q.next(), "p3")
        q.finished("p1", bytes: 3_000_000)
        q.finished("p3", bytes: nil)
        XCTAssertEqual(q.next(), "p5")
        q.finished("p5", bytes: 3_000_000)
        XCTAssertNil(q.next(), "a failure is not retried in the same run")
        XCTAssertEqual(q.remaining, 0)
        XCTAssertEqual(q.usedBytes, 9_000_000)
    }

    func testANewFocusReplacesTheOldOne() {
        var q = OriginalsPrefetchQueue(capBytes: nil, maxConcurrent: 1)
        q.setLibrary(["a", "b", "c", "d", "e"], cached: [])
        q.focus(on: ["d", "e"])
        XCTAssertEqual(q.next(), "d")
        q.focus(on: ["c"])
        q.finished("d", bytes: 1)
        XCTAssertEqual(q.next(), "c", "the grid moved: its new photos come first")
        q.finished("c", bytes: 1)
        XCTAssertEqual(q.next(), "a", "e was only wanted while it was on screen: back to the newest first")
    }

    func testStopsAtTheCapWithoutEvicting() {
        var q = OriginalsPrefetchQueue(capBytes: 10_000_000, maxConcurrent: 2, estimate: 4_000_000)
        q.setLibrary(["a", "b", "c", "d"], cached: [])
        q.usedBytes = 1_000_000
        XCTAssertEqual(q.next(), "a")
        XCTAssertEqual(q.next(), "b", "1 MB used + two 4 MB downloads fit in 10 MB")
        q.finished("a", bytes: 4_000_000)
        XCTAssertNil(q.next(), "5 MB used, b running (4 MB): another one would pass the cap")
        q.finished("b", bytes: 4_000_000)
        XCTAssertNil(q.next(), "9 MB used: the next one would pass the cap")
        XCTAssertTrue(q.isFull)
        q.usedBytes = 2_000_000 // the person cleared some originals
        XCTAssertEqual(q.next(), "c")
    }

    func testTheEstimateFollowsRealSizes() {
        var q = OriginalsPrefetchQueue(capBytes: 20_000_000, maxConcurrent: 1, estimate: 1_000_000)
        q.setLibrary(["a", "b", "c"], cached: [])
        XCTAssertEqual(q.next(), "a")
        q.finished("a", bytes: 9_000_000)
        XCTAssertEqual(q.estimate, 9_000_000)
        XCTAssertEqual(q.next(), "b")
        q.finished("b", bytes: 9_000_000)
        XCTAssertNil(q.next(), "18 MB used, the next ~9 MB would not fit")
    }

    func testUnlimitedKeepsGoingButLeavesFreeSpaceOnThePhone() {
        var q = OriginalsPrefetchQueue(capBytes: nil, maxConcurrent: 2, estimate: 5_000_000)
        q.setLibrary(["a", "b", "c"], cached: [])
        q.freeBytes = 2_004_000_000
        q.minimumFreeBytes = 2_000_000_000
        XCTAssertNil(q.next(), "never fills the phone")
        q.freeBytes = 50_000_000_000
        XCTAssertEqual(q.next(), "a")
        XCTAssertEqual(q.next(), "b")
    }

    func testRequeueAfterCancel() {
        var q = OriginalsPrefetchQueue(capBytes: nil)
        q.setLibrary(["a", "b"], cached: [])
        XCTAssertEqual(q.next(), "a")
        q.cancelled("a")
        XCTAssertEqual(q.next(), "a", "a download stopped for the viewer is tried again later")
        q.markCached("b")
        q.finished("a", bytes: 1)
        XCTAssertNil(q.next())
    }

    // MARK: Disk cache

    func testDiskCacheKeepsATotalAndRefusesWhatDoesNotFit() throws {
        let dir = try makeTempDir(self)
        let cache = LRUDiskCache(directory: dir, capBytes: 30)
        try cache.store(Data(repeating: 1, count: 10), key: "a")
        let tmp = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try Data(repeating: 2, count: 15).write(to: tmp)
        XCTAssertNotNil(try cache.adopt(tmp, key: "b", onlyIfFits: true))
        XCTAssertEqual(cache.totalBytes(), 25)
        XCTAssertTrue(cache.contains("b"))
        let big = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try Data(repeating: 3, count: 10).write(to: big)
        XCTAssertNil(try cache.adopt(big, key: "c", onlyIfFits: true), "prefetch never evicts to make room")
        XCTAssertFalse(FileManager.default.fileExists(atPath: big.path), "the refused download is deleted")
        XCTAssertNotNil(cache.url(for: "a"))
        XCTAssertNotNil(cache.url(for: "b"))
        XCTAssertFalse(cache.contains("c"))
        XCTAssertEqual(cache.totalBytes(), 25)

        // Replacing a key counts its size once.
        try cache.store(Data(repeating: 4, count: 5), key: "a")
        XCTAssertEqual(cache.totalBytes(), 20)
        // A fresh instance finds the same total on disk.
        XCTAssertEqual(LRUDiskCache(directory: dir, capBytes: 30).totalBytes(), 20)
    }

    func testPrefetchedFilesAreEvictedBeforeViewedOnes() throws {
        let dir = try makeTempDir(self)
        let cache = LRUDiskCache(directory: dir, capBytes: 25)
        try cache.store(Data(repeating: 1, count: 10), key: "viewed")
        let tmp = dir.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try Data(repeating: 2, count: 10).write(to: tmp)
        // Prefetched: its "last use" is the photo's capture date, long ago.
        XCTAssertNotNil(try cache.adopt(tmp, key: "prefetched", lastUse: Date(timeIntervalSince1970: 1_500_000_000), onlyIfFits: true))
        try cache.store(Data(repeating: 3, count: 10), key: "opened")
        XCTAssertFalse(cache.contains("prefetched"))
        XCTAssertNotNil(cache.url(for: "viewed"))
        XCTAssertNotNil(cache.url(for: "opened"))
        XCTAssertEqual(cache.totalBytes(), 20)
    }

    func testUnlimitedCapNeverEvicts() throws {
        let dir = try makeTempDir(self)
        let cache = LRUDiskCache(directory: dir, capBytes: LRUDiskCache.unlimited)
        for k in 0..<5 { try cache.store(Data(repeating: UInt8(k), count: 1000), key: "k\(k)") }
        XCTAssertEqual(cache.totalBytes(), 5000)
        cache.capBytes = 2500
        cache.trim()
        XCTAssertEqual(cache.totalBytes(), 2000)
    }
}
