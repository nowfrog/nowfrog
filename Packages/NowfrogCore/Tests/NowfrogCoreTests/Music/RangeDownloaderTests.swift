import XCTest
@testable import NowfrogCore

// Behaviour of download() in SF/src/platform/audioEngine.ts
private actor FakeServer {
    let file: Data
    var ignoreRange = false
    var sendTotal = true
    var failAt: Int?
    var requests: [ClosedRange<Int>] = []
    init(size: Int) { file = Data((0..<size).map { UInt8($0 % 251) }) }
    func set(ignoreRange: Bool = false, sendTotal: Bool = true, failAt: Int? = nil) { self.ignoreRange = ignoreRange; self.sendTotal = sendTotal; self.failAt = failAt }
    func fetch(_ start: Int, _ end: Int) throws -> RangeChunk {
        requests.append(start...end)
        if let f = failAt, start >= f { throw RangeDownloadError.status(403) }
        if ignoreRange { return RangeChunk(status: 200, body: file, contentRange: nil) }
        if start >= file.count { throw RangeDownloadError.status(416) }
        let e = min(end, file.count - 1)
        return RangeChunk(status: 206, body: file.subdata(in: start..<(e + 1)), contentRange: sendTotal ? "bytes \(start)-\(e)/\(file.count)" : "bytes \(start)-\(e)/*")
    }
}

final class RangeDownloaderTests: XCTestCase {
    let chunk = 1000

    fileprivate func dl(_ s: FakeServer, known: Int? = nil, max: Int? = nil) async throws -> Data {
        try await RangeDownloader.download(knownLength: known, maxBytes: max, chunkBytes: chunk) { try await s.fetch($0, $1) }
    }

    func testDownloadsInChunksUsingContentRangeTotal() async throws {
        let s = FakeServer(size: 2500)
        let d = try await dl(s)
        let file = await s.file, reqs = await s.requests
        XCTAssertEqual(d, file)
        XCTAssertEqual(reqs, [0...999, 1000...1999, 2000...2499])
    }

    func testKnownLengthBoundsFirstRequest() async throws {
        let s = FakeServer(size: 600)
        _ = try await dl(s, known: 600)
        let reqs = await s.requests
        XCTAssertEqual(reqs, [0...599])
    }

    func testServerIgnoringRangeReturnsWholeFile() async throws {
        let s = FakeServer(size: 2500)
        await s.set(ignoreRange: true)
        let d = try await dl(s)
        let n = await s.requests.count
        XCTAssertEqual(d.count, 2500); XCTAssertEqual(n, 1)
    }

    func testUnknownTotalExactMultipleEndsOn416() async throws {
        let s = FakeServer(size: 2000)
        await s.set(sendTotal: false)
        let d = try await dl(s)
        XCTAssertEqual(d.count, 2000)
    }

    func testUnknownTotalShortChunkEnds() async throws {
        let s = FakeServer(size: 1500)
        await s.set(sendTotal: false)
        let d = try await dl(s)
        let n = await s.requests.count
        XCTAssertEqual(d.count, 1500); XCTAssertEqual(n, 2)
    }

    func testFailureMidwayThrows() async throws {
        let s = FakeServer(size: 2500)
        await s.set(failAt: 1000)
        do { _ = try await dl(s); XCTFail() } catch { XCTAssertEqual(error as? RangeDownloadError, .status(403)) }
    }

    func testTooLong() async throws {
        let s = FakeServer(size: 2500)
        do { _ = try await dl(s, max: 1500); XCTFail() } catch { XCTAssertEqual(error as? RangeDownloadError, .tooLong(2500)) }
        let n = await s.requests.count
        XCTAssertEqual(n, 1)   // stops as soon as the declared size is known
    }

    func testIncompleteThrows() async throws {
        let s = FakeServer(size: 2500)
        do {
            _ = try await RangeDownloader.download(knownLength: 3000, maxBytes: nil, chunkBytes: chunk) { try await s.fetch($0, $1) }
            XCTFail()
        } catch { XCTAssertEqual(error as? RangeDownloadError, .status(416)) }
    }
}
