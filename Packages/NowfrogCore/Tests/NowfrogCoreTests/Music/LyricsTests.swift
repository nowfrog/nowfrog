import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NowfrogCore

private func l(_ t: Int, _ s: String) -> LyricLine { LyricLine(timeMs: t, text: s) }

/// SF `lyrics/lrc.test.ts`.
final class LrcTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(Lrc.parse("[00:08.51]Oh"), [l(8510, "Oh")])
        XCTAssertEqual(Lrc.parse("[01:02]Ciao"), [l(62_000, "Ciao")])
        XCTAssertEqual(Lrc.parse("[00:01.123]x"), [l(1123, "x")])
        XCTAssertEqual(Lrc.parse("[00:01.5]x"), [l(1500, "x")])
        XCTAssertEqual(Lrc.parse("[00:05.00][00:15.00]Coro"), [l(5000, "Coro"), l(15_000, "Coro")])
    }
    func testOffset() {
        XCTAssertEqual(Lrc.parse("[offset:+500]\n[00:02.00]a"), [l(1500, "a")])
        XCTAssertEqual(Lrc.parse("[offset:-500]\n[00:02.00]a"), [l(2500, "a")])
        XCTAssertEqual(Lrc.parse("[offset:+500]\n[00:00.20]a").first?.timeMs, 0)
    }
    func testMetadataEmptyLinesOrderCRLF() {
        XCTAssertEqual(Lrc.parse("[ar:x]\n[ti:y]\n[al:z]\n[length:03:00]\n[00:01.00]a"), [l(1000, "a")])
        XCTAssertEqual(Lrc.parse("[00:10.00]b\n[00:05.00]a\n[00:12.00]\n"), [l(5000, "a"), l(10_000, "b"), l(12_000, "")])
        XCTAssertEqual(Lrc.parse("[00:01.00]a\r\n[00:02.00]b").count, 2)
        XCTAssertEqual(Lrc.parse(""), [])
    }
    func testHugeNumbersFromTheNetworkDoNotTrap() {
        let huge = String(repeating: "9", count: 30)
        XCTAssertEqual(Lrc.parse("[\(huge):00.00]boom\n[00:01.00]ok"), [l(1000, "ok")])
        XCTAssertEqual(Lrc.parse("[offset:+\(huge)]\n[00:02.00]a"), [l(2000, "a")])
        XCTAssertEqual(Lrc.parse("[999999:59.999]far").first?.timeMs, 999_999 * 60_000 + 59_999)
        // fits in Int but overflows once multiplied / subtracted: must be ignored, not trap
        XCTAssertEqual(Lrc.parse("[999999999999999:00.00]boom\n[00:01.00]ok"), [l(1000, "ok")])
        XCTAssertEqual(Lrc.parse("[offset:-999999999999999999]\n[00:02.00]a"), [l(2000, "a")])
    }
    func testStableSortOnEqualTimes() {
        XCTAssertEqual(Lrc.parse("[00:01.00]primo\n[00:01.00]secondo"), [l(1000, "primo"), l(1000, "secondo")])
    }
    func testActiveLineIndex() {
        let lines = [l(1000, "a"), l(2000, "b"), l(3000, "c")]
        XCTAssertEqual(Lrc.activeLineIndex(lines, 0), -1)
        XCTAssertEqual(Lrc.activeLineIndex(lines, 999), -1)
        XCTAssertEqual(Lrc.activeLineIndex([], 5000), -1)
        XCTAssertEqual(Lrc.activeLineIndex(lines, 1000), 0)
        XCTAssertEqual(Lrc.activeLineIndex(lines, 1999), 0)
        XCTAssertEqual(Lrc.activeLineIndex(lines, 2000), 1)
        XCTAssertEqual(Lrc.activeLineIndex(lines, 99_999), 2)
    }
}

/// SF `lyrics/match.test.ts`.
final class LyricsMatchTests: XCTestCase {
    func rec(id: Int = 1, duration: Double = 200, instrumental: Bool = false, synced: String? = nil, plain: String? = nil) -> LrclibRecord {
        LrclibRecord(id: id, trackName: "T", artistName: "A", duration: duration, instrumental: instrumental, syncedLyrics: synced, plainLyrics: plain)
    }
    func testDurationTolerance() {
        XCTAssertEqual(LyricsMatch.pick([rec(duration: 203, synced: "[00:01.00]a")], durationSec: 200), Lyrics.none)
        XCTAssertEqual(LyricsMatch.pick([rec(duration: 202, synced: "[00:01.00]a")], durationSec: 200).kind, "synced")
        XCTAssertEqual(LyricsMatch.pick([rec(duration: 999, plain: "x")], durationSec: 0), .plain("x"))
    }
    func testPreferences() {
        XCTAssertEqual(LyricsMatch.pick([rec(id: 1, plain: "testo"), rec(id: 2, synced: "[00:01.00]riga", plain: "riga")], durationSec: 200),
                       .synced([l(1000, "riga")]))
        XCTAssertEqual(LyricsMatch.pick([rec(id: 1, duration: 198, synced: "[00:01.00]lontano"), rec(id: 2, duration: 200, synced: "[00:01.00]vicino")], durationSec: 200),
                       .synced([l(1000, "vicino")]))
        XCTAssertEqual(LyricsMatch.pick([rec(plain: "solo testo")], durationSec: 200), .plain("solo testo"))
        XCTAssertEqual(LyricsMatch.pick([rec(instrumental: true)], durationSec: 200), .instrumental)
        XCTAssertEqual(LyricsMatch.pick([rec(instrumental: true), rec(plain: "x")], durationSec: 200).kind, "plain")
        XCTAssertEqual(LyricsMatch.pick([], durationSec: 200), Lyrics.none)
        XCTAssertEqual(LyricsMatch.pick([rec()], durationSec: 200), Lyrics.none)
        XCTAssertEqual(LyricsMatch.pick([rec(synced: "  ", plain: " \n")], durationSec: 200), Lyrics.none)
    }
    func testShouldRefetch() {
        let day: Int64 = 24 * 3600 * 1000
        XCTAssertTrue(LyricsMatch.shouldRefetch(nil, now: 1000))
        XCTAssertFalse(LyricsMatch.shouldRefetch(CachedLyrics(lyrics: .none, fetchedAt: 0), now: 7 * day - 1))
        XCTAssertTrue(LyricsMatch.shouldRefetch(CachedLyrics(lyrics: .none, fetchedAt: 0), now: 7 * day))
        for lyrics in [Lyrics.plain("x"), .instrumental, .synced([])] {
            XCTAssertFalse(LyricsMatch.shouldRefetch(CachedLyrics(lyrics: lyrics, fetchedAt: 0), now: 100 * day))
        }
    }
    func testDecodesLrclibJson() throws {
        let json = #"{"id":7,"trackName":"T","artistName":"A","albumName":null,"duration":201.5,"instrumental":false,"syncedLyrics":null,"plainLyrics":"x"}"#
        let r = try JSONDecoder().decode(LrclibRecord.self, from: Data(json.utf8))
        XCTAssertEqual(r.duration, 201.5)
        XCTAssertEqual(r.plainLyrics, "x")
    }
}

/// SF `lyrics/load.test.ts`.
final class LyricsLoadTests: XCTestCase {
    static let day: Int64 = 24 * 3600 * 1000
    static let now: Int64 = 100 * day
    let track = Track(id: "t1", title: "Titolo", artists: ["Artista"], durationSec: 200)
    let synced = Lyrics.synced([LyricLine(timeMs: 1000, text: "riga")])

    final class Spy: @unchecked Sendable {
        var fetched: [(String, Double)] = []
        var saved: [(String, Lyrics)] = []
    }

    func deps(cached: CachedLyrics? = nil, fetched: Result<Lyrics, Error> = .success(.none), getFails: Bool = false,
              saveFails: Bool = false, spy: Spy) -> LyricsLoadDeps {
        LyricsLoadDeps(
            cached: { _ in if getFails { throw DownloadError(kind: .error, message: "db") }; return cached },
            fetch: { t, d in spy.fetched.append((t.id, d)); return try fetched.get() },
            save: { id, l in if saveFails { throw DownloadError(kind: .error, message: "db") }; spy.saved.append((id, l)) },
            now: { Self.now })
    }

    func testValidCacheNoNetwork() async {
        let spy = Spy()
        let r = await LyricsLoader.load(deps(cached: CachedLyrics(lyrics: synced, fetchedAt: Self.now - 30 * Self.day), spy: spy), track, durationSec: 200)
        XCTAssertEqual(r, .ready(synced))
        XCTAssertTrue(spy.fetched.isEmpty)
        let recent = await LyricsLoader.load(deps(cached: CachedLyrics(lyrics: .none, fetchedAt: Self.now - Self.day), spy: spy), track, durationSec: 200)
        XCTAssertEqual(recent, .ready(.none))
        XCTAssertTrue(spy.fetched.isEmpty)
    }
    func testFetchesWithGivenDurationAndSaves() async {
        let spy = Spy()
        let r = await LyricsLoader.load(deps(fetched: .success(synced), spy: spy), track, durationSec: 187)
        XCTAssertEqual(r, .ready(synced))
        XCTAssertEqual(spy.fetched.first?.0, "t1")
        XCTAssertEqual(spy.fetched.first?.1, 187)
        XCTAssertEqual(spy.saved.first?.0, "t1")
        XCTAssertEqual(spy.saved.first?.1, synced)
        let spy2 = Spy()
        _ = await LyricsLoader.load(deps(fetched: .success(.instrumental), spy: spy2), track, durationSec: 200)
        XCTAssertEqual(spy2.saved.first?.1, .instrumental)
    }
    func testOldNoneRefetched() async {
        let spy = Spy()
        let r = await LyricsLoader.load(deps(cached: CachedLyrics(lyrics: .none, fetchedAt: Self.now - 8 * Self.day), fetched: .success(synced), spy: spy), track, durationSec: 200)
        XCTAssertEqual(r, .ready(synced))
        XCTAssertEqual(spy.saved.count, 1)
    }
    func testOfflineKeepsOldNoneOrErrors() async {
        let spy = Spy()
        let offline = Result<Lyrics, Error>.failure(DownloadError(kind: .interrupted, message: "rete"))
        let r = await LyricsLoader.load(deps(cached: CachedLyrics(lyrics: .none, fetchedAt: Self.now - 8 * Self.day), fetched: offline, spy: spy), track, durationSec: 200)
        XCTAssertEqual(r, .ready(.none))
        let e = await LyricsLoader.load(deps(fetched: offline, spy: spy), track, durationSec: 200)
        XCTAssertEqual(e, .error)
        XCTAssertTrue(spy.saved.isEmpty)
    }
    func testUnreadableCacheAndFailedSave() async {
        let spy = Spy()
        let a = await LyricsLoader.load(deps(fetched: .success(synced), getFails: true, spy: spy), track, durationSec: 200)
        XCTAssertEqual(a, .ready(synced))
        let b = await LyricsLoader.load(deps(fetched: .success(synced), saveFails: true, spy: spy), track, durationSec: 200)
        XCTAssertEqual(b, .ready(synced))
    }
    func testDurationSec() {
        XCTAssertEqual(LyricsLoader.durationSec(track: 200, player: 199.5), 200)
        XCTAssertEqual(LyricsLoader.durationSec(track: 0, player: 213.4), 213.4)
        XCTAssertEqual(LyricsLoader.durationSec(track: 0, player: 0), 0)
        XCTAssertEqual(LyricsLoader.durationSec(track: 0, player: .nan), 0)
    }
}

/// SF `lyrics/display.test.ts`.
final class LyricsDisplayTests: XCTestCase {
    func testPrepareSyncedLines() {
        XCTAssertEqual(LyricsDisplay.prepare([l(0, "a"), l(5000, ""), l(9000, "")]), [l(0, "a")])
        XCTAssertEqual(LyricsDisplay.prepare([l(0, "a"), l(2000, ""), l(3000, ""), l(9000, "b")]), [l(0, "a"), l(2000, ""), l(9000, "b")])
        XCTAssertEqual(LyricsDisplay.prepare([l(0, "a"), l(2000, ""), l(4500, "b")]), [l(0, "a"), l(4500, "b")])
        XCTAssertEqual(LyricsDisplay.prepare([l(0, ""), l(12000, "a")]), [l(0, ""), l(12000, "a")])
        XCTAssertEqual(LyricsDisplay.prepare([l(0, ""), l(1000, "")]), [])
    }
    func testEstimatePosition() {
        XCTAssertEqual(LyricsDisplay.estimatePositionMs(10, sinceMs: 800, playing: false), 10_000)
        XCTAssertEqual(LyricsDisplay.estimatePositionMs(10, sinceMs: 400, playing: true), 10_400)
        XCTAssertEqual(LyricsDisplay.estimatePositionMs(10, sinceMs: 9000, playing: true), 10_000 + LyricsDisplay.maxExtrapolationMs)
        XCTAssertEqual(LyricsDisplay.estimatePositionMs(-1, sinceMs: -50, playing: true), 0)
    }
    func testLineWidth() {
        XCTAssertEqual(LyricsDisplay.lineWidthFraction, 0.9375, accuracy: 1e-12)
        XCTAssertEqual(LyricsDisplay.lineWidthFraction * LyricsDisplay.activeLineScale, 1, accuracy: 1e-12)
    }
    func testAppearance() {
        XCTAssertEqual(LyricsDisplay.appearance(0).opacity, 1)
        XCTAssertEqual(LyricsDisplay.appearance(0).scale, LyricsDisplay.activeLineScale)
        let o = { (n: Int) in LyricsDisplay.appearance(n).opacity }
        XCTAssertGreaterThan(o(1), o(2)); XCTAssertGreaterThan(o(2), o(3)); XCTAssertGreaterThan(o(1), o(-1)); XCTAssertGreaterThan(o(-1), o(-2))
        XCTAssertEqual(o(-5), o(-2)); XCTAssertEqual(o(9), o(3))
        XCTAssertEqual(LyricsDisplay.appearance(4).scale, 1)
    }
}

/// SF `platform/lrclib.ts` with an injected fetch.
final class LrclibTests: XCTestCase {
    final class Server: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var sleeps: [Int] = []
        var events: [String] = []
        var responses: [(Int, [String: String], String)] = []
        func next(_ r: URLRequest) -> LrclibResponse {
            lock.withLock {
                requests.append(r)
                let (s, h, b) = responses.isEmpty ? (404, [:], "") : responses.removeFirst()
                return LrclibResponse(status: s, headers: h, body: Data(b.utf8))
            }
        }
    }
    let track = Track(id: "t", title: "Un titolo", artists: ["Artista", "Altro"], durationSec: 200)
    let record = #"{"id":1,"trackName":"T","artistName":"A","duration":200,"instrumental":false,"syncedLyrics":"[00:01.00]ciao","plainLyrics":"ciao"}"#

    func client(_ s: Server, timeoutMs: Int = 12_000) -> LrclibClient {
        LrclibClient(fetch: { s.next($0) }, sleep: { ms in s.lock.withLock { s.sleeps.append(ms) } }, timeoutMs: timeoutMs)
    }
    func query(_ r: URLRequest) -> [String: String] {
        let items = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testGetFoundWithGenericUserAgent() async throws {
        let s = Server()
        s.responses = [(200, [:], record)]
        let lyrics = try await client(s).fetchLyrics(track, durationSec: 199.6)
        XCTAssertEqual(lyrics, .synced([l(1000, "ciao")]))
        XCTAssertEqual(s.requests.count, 1)
        let r = s.requests[0]
        XCTAssertEqual(r.url?.path, "/api/get")
        XCTAssertEqual(r.url?.host, "lrclib.net")
        XCTAssertEqual(query(r), ["track_name": "Un titolo", "artist_name": "Artista", "duration": "200"])
        XCTAssertEqual(r.value(forHTTPHeaderField: "User-Agent"), LrclibClient.userAgent)
        XCTAssertFalse(LrclibClient.userAgent.contains("@"))
    }
    func testNotFoundThenSearchWithoutDuration() async throws {
        let s = Server()
        s.responses = [(404, [:], ""), (200, [:], "[\(record)]")]
        let lyrics = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(lyrics.kind, "synced")
        XCTAssertEqual(s.requests[1].url?.path, "/api/search")
        XCTAssertEqual(query(s.requests[1]), ["track_name": "Un titolo", "artist_name": "Artista"])
    }
    func testUnknownDurationOmitted() async throws {
        let s = Server()
        s.responses = [(200, [:], record)]
        _ = try await client(s).fetchLyrics(track, durationSec: 0)
        XCTAssertNil(query(s.requests[0])["duration"])
    }
    func testOtherStatusesAreNone() async throws {
        let s = Server()
        s.responses = [(500, [:], "")]
        let a = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(a, Lyrics.none)
        XCTAssertEqual(s.requests.count, 1)
        s.responses = [(404, [:], ""), (500, [:], "")]
        let b = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(b, Lyrics.none)
        s.responses = [(404, [:], ""), (200, [:], "{\"not\":\"array\"}")]
        let c = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(c, Lyrics.none)
    }
    func testRateLimitWaitsRetryAfterCappedThenRetriesOnce() async throws {
        let s = Server()
        s.responses = [(429, ["Retry-After": "30"], ""), (200, [:], record)]
        let ok = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(ok.kind, "synced")
        XCTAssertEqual(s.sleeps, [10_000])
        s.responses = [(503, [:], ""), (503, [:], "")]
        do {
            _ = try await client(s).fetchLyrics(track, durationSec: 200)
            XCTFail("expected a throw")
        } catch {}
        XCTAssertEqual(s.sleeps, [10_000, 2_000])
        s.responses = [(429, ["Retry-After": "boh"], ""), (200, [:], record)]
        _ = try await client(s).fetchLyrics(track, durationSec: 200)
        XCTAssertEqual(s.sleeps.last, 2_000)
    }
    func testRequestsAreSerialisedAndAFailureDoesNotBlock() async throws {
        let s = Server()
        let gate = AsyncGate()
        let record = self.record
        let c = LrclibClient(fetch: { r in
            let title = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "track_name" }?.value ?? ""
            s.lock.withLock { s.events.append("start \(title)") }
            if title == "A" { await gate.wait() }
            s.lock.withLock { s.events.append("end \(title)") }
            if title == "A" { throw URLError(.notConnectedToInternet) }
            return LrclibResponse(status: 200, headers: [:], body: Data(record.utf8))
        }, sleep: { _ in }, timeoutMs: 12_000)
        let a = Task { try await c.fetchLyrics(Track(id: "a", title: "A", artists: ["x"], durationSec: 200), durationSec: 200) }
        try await Task.sleep(for: .milliseconds(50))
        let b = Task { try await c.fetchLyrics(Track(id: "b", title: "B", artists: ["x"], durationSec: 200), durationSec: 200) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(s.lock.withLock { s.events }, ["start A"])
        await gate.open()
        _ = await a.result
        let rb = try await b.value
        XCTAssertEqual(rb.kind, "synced")
        XCTAssertEqual(s.events, ["start A", "end A", "start B", "end B"])
    }
    func testTimeoutThrows() async {
        let c = LrclibClient(fetch: { _ in
            try await Task.sleep(for: .seconds(30))
            return LrclibResponse(status: 200, headers: [:], body: Data())
        }, sleep: { _ in }, timeoutMs: 50)
        let start = Date()
        do {
            _ = try await c.fetchLyrics(track, durationSec: 200)
            XCTFail("expected a timeout")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
