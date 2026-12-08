import XCTest
@testable import NowfrogCore

// Ported from SF/src/core/music/formats.test.ts and SF/src/core/player/streamCache.test.ts
private func f(_ itag: Int, _ mime: String, _ bitrate: Int = 0, url: String? = "https://x/?expire=1800000000",
               ciphered: Bool = false, video: Bool = false) -> RawFormat {
    RawFormat(itag: itag, mimeType: mime, bitrate: bitrate, url: url, ciphered: ciphered, contentLength: nil, hasVideo: video, hasAudio: true)
}

final class StreamFormatTests: XCTestCase {
    func testPrefers140() throws {
        XCTAssertEqual(try StreamFormats.pick([f(251, #"audio/webm; codecs="opus""#, 160000), f(140, #"audio/mp4; codecs="mp4a.40.2""#, 130000)]).itag, 140)
    }
    func testHighestMp4Without140() throws {
        XCTAssertEqual(try StreamFormats.pick([f(139, "audio/mp4; codecs=\"mp4a.40.5\"", 48000), f(141, "audio/mp4; codecs=\"mp4a.40.2\"", 256000)]).itag, 141)
    }
    func test140Beats141() throws {
        XCTAssertEqual(try StreamFormats.pick([f(141, "audio/mp4", 256000), f(140, "audio/mp4", 130000)]).itag, 140)
    }
    func testCipheredAccepted() throws {
        XCTAssertEqual(try StreamFormats.pick([f(140, "audio/mp4", 130000, url: nil, ciphered: true)]).itag, 140)
    }
    func testIgnoresVideoAndWebm() {
        XCTAssertThrowsError(try StreamFormats.pick([f(18, "video/mp4", video: true), f(251, "audio/webm; codecs=\"opus\"")])) {
            XCTAssertEqual($0 as? StreamError, .noAudioFormat)
        }
    }
    func testIgnoresNoURL() { XCTAssertThrowsError(try StreamFormats.pick([f(140, "audio/mp4", url: nil)])) }
    func testExpiryParam() {
        XCTAssertEqual(StreamFormats.expiry(of: "https://rr1.googlevideo.com/videoplayback?expire=1800000000&x=1"), Date(timeIntervalSince1970: 1_800_000_000))
    }
    func testExpiryFallback5h() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(StreamFormats.expiry(of: "https://x/", now: now), Date(timeIntervalSince1970: 1_000 + 5 * 3600))
    }
}

private actor FakeSource {
    var calls: [String] = []
    var failNext = false
    func setFail() { failNext = true }
    func get(_ id: String) throws -> StreamInfo {
        calls.append(id)
        if failNext { failNext = false; throw URLError(.notConnectedToInternet) }
        return StreamInfo(url: "https://audio/\(id)/\(calls.count)", mimeType: "audio/mp4", bitrate: 128000, itag: 140,
                          expiresAt: Date(timeIntervalSince1970: 3600))
    }
}

private final class Clock: @unchecked Sendable { var now: Double = 0 }

final class StreamCacheTests: XCTestCase {
    func testReusesUntil10MinutesLeft() async throws {
        let src = FakeSource(), clock = Clock()
        let cache = StreamCache(source: { try await src.get($0) }, now: { Date(timeIntervalSince1970: clock.now) })
        let a = try await cache.get("t1"); let b = try await cache.get("t1")
        let n1 = await src.calls.count
        XCTAssertEqual(n1, 1); XCTAssertEqual(a, b)
        clock.now = 3600 - 9 * 60
        _ = try await cache.get("t1")
        let n2 = await src.calls.count
        XCTAssertEqual(n2, 2)
    }
    func testConcurrentShareOneCall() async throws {
        let src = FakeSource()
        let cache = StreamCache(source: { try await src.get($0) }, now: { Date(timeIntervalSince1970: 0) })
        async let p1 = cache.get("t1"); async let p2 = cache.get("t1")
        let (a, b) = try await (p1, p2)
        let n = await src.calls.count
        XCTAssertEqual(n, 1); XCTAssertEqual(a, b)
    }
    func testErrorNotCached() async throws {
        let src = FakeSource()
        let cache = StreamCache(source: { try await src.get($0) }, now: { Date(timeIntervalSince1970: 0) })
        await src.setFail()
        do { _ = try await cache.get("t1"); XCTFail() } catch {}
        let ok = try await cache.get("t1")
        XCTAssertEqual(ok.url, "https://audio/t1/2")
    }
    func testInvalidate() async throws {
        let src = FakeSource()
        let cache = StreamCache(source: { try await src.get($0) }, now: { Date(timeIntervalSince1970: 0) })
        _ = try await cache.get("t1")
        await cache.invalidate("t1")
        let again = try await cache.get("t1")
        XCTAssertEqual(again.url, "https://audio/t1/2")
    }
}

final class StreamInfoDecodeTests: XCTestCase {
    func testContentLengthDecodedWhenPresentAndOptionalOtherwise() throws {
        let with = #"{"url":"u","mimeType":"audio/mp4","bitrate":1,"itag":140,"expiresAt":0,"contentLength":4200000}"#
        let without = #"{"url":"u","mimeType":"audio/mp4","bitrate":1,"itag":140,"expiresAt":0}"#
        XCTAssertEqual(try JSONDecoder().decode(StreamInfo.self, from: Data(with.utf8)).contentLength, 4_200_000)
        XCTAssertNil(try JSONDecoder().decode(StreamInfo.self, from: Data(without.utf8)).contentLength)
    }
}
