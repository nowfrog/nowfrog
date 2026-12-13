import Foundation
import XCTest
@testable import NowfrogCore

/// Streaming videos from Drive: which bytes are on the phone, what still has to be fetched, the partial file the
/// stream tees into, and which formats the iPhone can play at all.
final class VideoStreamingTests: XCTestCase {
    // MARK: ByteRanges

    func testInsertMergesOverlappingAndAdjacentRanges() {
        var r = ByteRanges()
        r.insert(10..<20)
        r.insert(30..<40)
        XCTAssertEqual(r.ranges, [10..<20, 30..<40])
        r.insert(20..<25)
        XCTAssertEqual(r.ranges, [10..<25, 30..<40], "adjacent ranges join")
        r.insert(5..<35)
        XCTAssertEqual(r.ranges, [5..<40], "an overlap swallows what it covers")
        r.insert(50..<50)
        XCTAssertEqual(r.ranges, [5..<40], "empty ranges are ignored")
        r.insert(0..<1)
        XCTAssertEqual(r.ranges, [0..<1, 5..<40])
        XCTAssertEqual(r.count, 36)
    }

    func testContiguousFromAnOffset() {
        let r = ByteRanges([0..<100, 200..<300])
        XCTAssertEqual(r.contiguous(from: 0), 100)
        XCTAssertEqual(r.contiguous(from: 40), 60)
        XCTAssertEqual(r.contiguous(from: 100), 0, "the end is exclusive")
        XCTAssertEqual(r.contiguous(from: 150), 0)
        XCTAssertEqual(r.contiguous(from: 250), 50)
    }

    func testNextStartAfterAGap() {
        let r = ByteRanges([0..<100, 200..<300, 400..<500])
        XCTAssertEqual(r.nextStart(after: 100), 200)
        XCTAssertEqual(r.nextStart(after: 150), 200)
        XCTAssertEqual(r.nextStart(after: 300), 400)
        XCTAssertNil(r.nextStart(after: 450))
    }

    func testMissingPiecesOfARequest() {
        let r = ByteRanges([10..<20, 30..<40])
        XCTAssertEqual(r.missing(in: 0..<50), [0..<10, 20..<30, 40..<50])
        XCTAssertEqual(r.missing(in: 12..<18), [])
        XCTAssertEqual(r.missing(in: 15..<35), [20..<30])
        XCTAssertTrue(r.covers(10..<20))
        XCTAssertFalse(r.covers(10..<21))
        XCTAssertTrue(ByteRanges([0..<5]).covers(0..<0))
    }

    func testRangesRoundTripThroughJSON() throws {
        let r = ByteRanges([0..<5, 9..<12])
        let back = try JSONDecoder().decode(ByteRanges.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
    }

    // MARK: Content-Range

    func testContentRangeHeader() {
        let a = HTTPContentRange.parse("bytes 0-1/12345")
        XCTAssertEqual(a?.range, 0..<2)
        XCTAssertEqual(a?.total, 12345)
        let b = HTTPContentRange.parse("bytes 100-199/*")
        XCTAssertEqual(b?.range, 100..<200)
        XCTAssertNil(b?.total)
        let c = HTTPContentRange.parse("bytes */999")
        XCTAssertNil(c?.range)
        XCTAssertEqual(c?.total, 999)
        XCTAssertNil(HTTPContentRange.parse("items 0-1/2"))
        XCTAssertNil(HTTPContentRange.parse("bytes 5-1/10"), "end before start")
        XCTAssertNil(HTTPContentRange.parse(nil))
    }

    func testRangeRequestHeaderValue() {
        XCTAssertEqual(HTTPContentRange.requestValue(0..<2), "bytes=0-1")
        XCTAssertEqual(HTTPContentRange.requestValue(100..<1000), "bytes=100-999")
    }

    // MARK: Formats

    func testContainersTheIPhoneCannotOpen() {
        for f in ["a.mov", "b.MP4", "c.m4v", "d.3gp", "e.3G2"] {
            XCTAssertEqual(VideoFormat.support(fileName: f), .native, f)
        }
        for f in ["a.avi", "b.MKV", "c.wmv", "d.flv", "e.mpg", "f.mpeg", "g.webm", "h.mts", "i.m2ts", "j.asf", "k.vob", "l.ogv", "m.divx", "n.ts"] {
            XCTAssertEqual(VideoFormat.support(fileName: f), .unsupportedContainer, f)
        }
        XCTAssertEqual(VideoFormat.support(fileName: "noext"), .unknown)
    }

    func testTypeIdentifierForTheResourceLoader() {
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x.MOV"), "com.apple.quicktime-movie")
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x.mp4"), "public.mpeg-4")
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x.m4v"), "com.apple.m4v-video")
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x.3gp"), "public.3gpp")
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x.3g2"), "public.3gpp2")
        XCTAssertEqual(VideoFormat.typeIdentifier(fileName: "x"), "public.mpeg-4", "the safe default")
    }

    func testCacheKeyKeepsTheExtensionLowercased() {
        XCTAssertEqual(VideoFormat.cacheKey(id: "abc", fileName: "IMG_1.MOV"), "abc.mov")
        XCTAssertEqual(VideoFormat.cacheKey(id: "abc", fileName: "clip"), "abc")
    }

    func testDriveWebLinkForTheFallback() {
        XCTAssertEqual(GoogleDriveClient.webViewURL("1AbC-_d").absoluteString, "https://drive.google.com/file/d/1AbC-_d/view")
    }

    // MARK: Partial file

    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("vstream-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return d
    }

    func testPartialFileWritesOutOfOrderAndReadsBack() throws {
        let dir = try tempDir()
        let p = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2020/a.mov")
        XCTAssertNil(p.total)
        p.setTotal(10)
        try p.write(Data([7, 8, 9]), at: 7)
        XCTAssertEqual(p.available(from: 7), 3)
        XCTAssertEqual(p.available(from: 0), 0)
        XCTAssertEqual(p.nextStart(after: 0), 7)
        XCTAssertFalse(p.isComplete)
        try p.write(Data([0, 1, 2, 3, 4, 5, 6]), at: 0)
        XCTAssertTrue(p.isComplete)
        XCTAssertEqual(try p.read(offset: 5, length: 4), Data([5, 6, 7, 8]))
        XCTAssertThrowsError(try p.read(offset: 8, length: 5), "past the end")
    }

    func testPartialFileRefusesToReadBytesNotDownloaded() throws {
        let p = try VideoPartialFile(directory: try tempDir(), key: "v", path: "a.mov")
        p.setTotal(100)
        try p.write(Data(repeating: 1, count: 10), at: 0)
        XCTAssertThrowsError(try p.read(offset: 5, length: 10))
    }

    func testPartialFileSurvivesReopening() throws {
        let dir = try tempDir()
        do {
            let p = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2020/a.mov")
            p.setTotal(6)
            try p.write(Data([1, 2, 3]), at: 0)
            p.close()
        }
        let again = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2020/a.mov")
        XCTAssertEqual(again.total, 6)
        XCTAssertEqual(again.available(from: 0), 3)
        XCTAssertEqual(try again.read(offset: 0, length: 3), Data([1, 2, 3]))
    }

    func testPartialFileStartsOverWhenTheOriginalChanged() throws {
        let dir = try tempDir()
        do {
            let p = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2020/a.mov")
            p.setTotal(6)
            try p.write(Data([1, 2, 3]), at: 0)
            p.close()
        }
        let moved = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2021/2021-01-01_000000.mov")
        XCTAssertNil(moved.total, "the PC renamed it: the bytes may be different")
        XCTAssertEqual(moved.available(from: 0), 0)
        moved.setTotal(6)
        try moved.write(Data([4, 5, 6]), at: 0)
        moved.close()

        let p = try VideoPartialFile(directory: dir, key: "v1.mov", path: "2021/2021-01-01_000000.mov")
        p.setTotal(7)
        XCTAssertEqual(p.total, 7)
        XCTAssertEqual(p.available(from: 0), 0, "another length: another file, nothing kept")
    }

    func testCompletePartialMovesIntoTheCache() throws {
        let dir = try tempDir()
        let cache = LRUDiskCache(directory: dir.appendingPathComponent("originals"), capBytes: 1000)
        let p = try VideoPartialFile(directory: dir.appendingPathComponent("parts"), key: "v1.mov", path: "a.mov")
        p.setTotal(4)
        try p.write(Data([1, 2]), at: 0)
        XCTAssertNil(try p.promote(into: cache, key: "v1.mov"), "not complete yet")
        try p.write(Data([3, 4]), at: 2)
        let u = try XCTUnwrap(try p.promote(into: cache, key: "v1.mov"))
        XCTAssertEqual(try Data(contentsOf: u), Data([1, 2, 3, 4]))
        XCTAssertNotNil(cache.url(for: "v1.mov"))
        XCTAssertEqual(try p.read(offset: 1, length: 2), Data([2, 3]), "still readable after the move")
        p.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.metaURL.path), "the partial's notes are gone")
    }

    func testAVideoLargerThanTheCapStaysAPartial() throws {
        let dir = try tempDir()
        let cache = LRUDiskCache(directory: dir.appendingPathComponent("originals"), capBytes: 3)
        let p = try VideoPartialFile(directory: dir.appendingPathComponent("parts"), key: "v1.mov", path: "a.mov")
        p.setTotal(4)
        try p.write(Data([1, 2, 3, 4]), at: 0)
        XCTAssertNil(try p.promote(into: cache, key: "v1.mov"), "it would evict itself")
        XCTAssertEqual(try p.read(offset: 0, length: 4), Data([1, 2, 3, 4]))
    }

    /// The cause of the crossed-out play button: a video larger than the cap was evicted by the very `adopt` that
    /// stored it, and the player got a path to a deleted file.
    func testTheCacheEvictsAFileLargerThanItsCapRightAway() throws {
        let dir = try tempDir()
        let cache = LRUDiskCache(directory: dir.appendingPathComponent("originals"), capBytes: 3)
        let tmp = dir.appendingPathComponent("dl")
        try Data([1, 2, 3, 4]).write(to: tmp)
        let u = try XCTUnwrap(try cache.adopt(tmp, key: "v1.mov"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
    }

    func testAWholeDownloadLargerThanTheCapIsKeptAsACompletePartial() throws {
        let dir = try tempDir()
        let parts = dir.appendingPathComponent("parts")
        let tmp = dir.appendingPathComponent("dl")
        try Data([1, 2, 3, 4]).write(to: tmp)
        let u = try VideoPartialFile.adoptWhole(tmp, directory: parts, key: "v1.mov", path: "a.mov")
        XCTAssertEqual(try Data(contentsOf: u), Data([1, 2, 3, 4]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
        let p = try VideoPartialFile(directory: parts, key: "v1.mov", path: "a.mov")
        XCTAssertTrue(p.isComplete, "the stream plays it from disk")
        XCTAssertEqual(p.total, 4)
        XCTAssertEqual(VideoPartialFile.completeURL(directory: parts, key: "v1.mov", path: "a.mov"), u)
        XCTAssertNil(VideoPartialFile.completeURL(directory: parts, key: "v1.mov", path: "b.mov"), "another path")
        XCTAssertEqual(u.pathExtension, "mov", "AVFoundation opens it by its extension")
        XCTAssertEqual(VideoPartialFile.totalBytes(directory: parts), 4 + (try Data(contentsOf: URL(fileURLWithPath: u.path + ".json")).count))
    }

    func testPruneKeepsTheMostRecentPartials() throws {
        let dir = try tempDir()
        for (i, k) in ["a", "b", "c"].enumerated() {
            let p = try VideoPartialFile(directory: dir, key: k, path: k)
            p.setTotal(10)
            try p.write(Data([1]), at: 0)
            p.close()
            let old = Date(timeIntervalSinceNow: Double(-1000 + i * 100))
            for u in [p.dataURL, p.metaURL] {
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
            }
        }
        VideoPartialFile.prune(directory: dir, keep: 2)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(left, ["partial-b", "partial-b.json", "partial-c", "partial-c.json"])
        VideoPartialFile.discard(directory: dir, key: "b")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["partial-c", "partial-c.json"])
    }
}
