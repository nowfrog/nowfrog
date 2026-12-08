import Foundation
import XCTest
@testable import NowfrogCore

/// Extender whose answers the test gives by hand (SF controller.test.ts `FakeExtender`).
final class FakeExtender: QueueExtender, @unchecked Sendable {
    private let lock = NSLock()
    private var queues: [PlayQueue] = []
    private var pending: [Int: CheckedContinuation<QueueExtension, Error>] = [:]

    func extend(_ q: PlayQueue) async throws -> QueueExtension {
        try await withCheckedThrowingContinuation { c in
            lock.withLock {
                pending[queues.count] = c
                queues.append(q)
            }
        }
    }

    var calls: [PlayQueue] { lock.withLock { queues } }

    /// Waits until call `i` has reached the extender (the player calls it from a task).
    func call(_ i: Int) async -> PlayQueue {
        for _ in 0..<100_000 {
            if let q = lock.withLock({ i < queues.count ? queues[i] : nil }) { return q }
            await Task.yield()
        }
        XCTFail("extender call \(i) never arrived")
        return .empty
    }

    func answer(_ i: Int, _ result: Result<QueueExtension, Error>) async {
        _ = await call(i)
        let c = lock.withLock { pending.removeValue(forKey: i) }
        c?.resume(with: result)
    }
}

private struct Refused: Error {}

private func tk(_ id: String, _ d: Int = 200) -> Track { Track(id: id, title: id, artists: ["a"], durationSec: d) }
private func tks(_ ids: String...) -> [Track] { ids.map { tk($0) } }
private func ids(_ q: PlayQueue) -> [String] { q.order.map { q.original[$0].id } }

/// SF controller.test.ts "allungamento della coda": radio and autoplay extend the queue when 3 tracks are left.
final class PlayerExtensionTests: XCTestCase {
    private let radio = PlayContext(type: .radio, id: "seed", title: "Radio di Titolo seed")
    private let ctx = PlayContext(type: .playlist, id: "p1", title: "Playlist")
    var lib: MusicLibrary!
    var out: FakeOutput!
    var ext: FakeExtender!
    var player: PlayerController!

    override func setUp() async throws {
        lib = try await MusicLibrary.open(path: ":memory:")
        out = FakeOutput()
        ext = FakeExtender()
        player = PlayerController(library: lib, output: out, extender: ext)
    }

    private var requests: Int { get async { await player.extensionRequests } }
    private var state: PlayerState { get async { await player.state } }

    /// Answers call `i` and waits until the player has applied it.
    private func resolve(_ i: Int, _ tracks: [Track], autoplay: Bool = false) async {
        await ext.answer(i, .success(QueueExtension(tracks: tracks, autoplay: autoplay)))
        await player.waitForExtension(i + 1)
    }

    private func reject(_ i: Int) async {
        await ext.answer(i, .failure(Refused()))
        await player.waitForExtension(i + 1)
    }

    func testRequestsWhenThreeLeftAndAppends() async {
        XCTAssertEqual(PlayerController.refillWhenRemaining, 3)
        await player.play(tks("t1", "t2", "t3", "t4", "t5"), startAt: 0, context: radio)
        var n = await requests
        XCTAssertEqual(n, 0)   // 4 left
        await player.next()   // 3 left
        n = await requests
        XCTAssertEqual(n, 1)
        let first = await ext.call(0)
        XCTAssertEqual(first.current?.id, "t2")
        await player.next()   // one in flight: no second request
        n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, tks("r1", "r2"))
        let s = await state
        XCTAssertEqual(ids(s.queue), ["t1", "t2", "t3", "t4", "t5", "r1", "r2"])
        XCTAssertEqual(s.queue.autoplay, Array(repeating: false, count: 7))
        XCTAssertEqual(s.queue.current?.id, "t3")
        XCTAssertEqual(s.status, .playing)
    }

    func testNoExtensionWithRepeat() async {
        for presses in [1, 2] {
            let e = FakeExtender()
            let p = PlayerController(library: lib, output: FakeOutput(), extender: e)
            for _ in 0..<presses { await p.cycleRepeat() }
            await p.play(tks("t1", "t2"), startAt: 0, context: ctx)
            await p.next()
            let n = await p.extensionRequests
            XCTAssertEqual(n, 0)
        }
    }

    func testEmptyAnswerNotAskedAgainForSameQueue() async {
        await player.play(tks("t1", "t2", "t3"), startAt: 0, context: ctx)
        var n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, [])
        await player.next()
        await player.addToQueue([tk("x")])
        n = await requests
        XCTAssertEqual(n, 1)
        // a different queue (one context track less): asked again
        await player.removeUpcoming(1)
        n = await requests
        XCTAssertEqual(n, 2)
    }

    func testEndOfQueueWaitsForExtensionAndContinues() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: ctx)
        var n = await requests
        XCTAssertEqual(n, 1)
        await player.trackEnded()
        var s = await state
        XCTAssertEqual(s.queue.current?.id, "t2")
        await player.trackEnded()
        // waiting: stays on the last track (mini player, lock screen), loading
        s = await state
        XCTAssertEqual(s.queue.current?.id, "t2")
        XCTAssertEqual(s.status, .loading)
        n = await requests
        XCTAssertEqual(n, 1)

        await resolve(0, tks("a1", "a2"), autoplay: true)
        s = await state
        XCTAssertEqual(s.queue.current?.id, "a1")
        XCTAssertEqual(s.status, .playing)
        XCTAssertNil(s.errorMessage)
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t1", "t2", "a1"])
        XCTAssertEqual(ids(s.queue), ["t1", "t2", "a1", "a2"])
        XCTAssertEqual(s.queue.autoplay, [false, false, true, true])
    }

    func testRadioKeepsAtMost200PlayedTracks() async {
        let played = (0..<230).map { tk("p\($0)") }
        await player.play(played, startAt: 228, context: radio)
        let n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, tks("r1", "r2"))
        let q = await state.queue
        XCTAssertEqual(q.original.count, 204)
        XCTAssertEqual(q.current?.id, "p228")
        XCTAssertEqual(q.original[q.order[q.index]].id, "p228")
        XCTAssertEqual(Array(ids(q).suffix(4)), ["p228", "p229", "r1", "r2"])
        await player.trackEnded()
        let cur = await state.queue.current?.id
        XCTAssertEqual(cur, "p229")

        // outside a radio (autoplay) the queue is not trimmed
        let e = FakeExtender()
        let p = PlayerController(library: lib, output: FakeOutput(), extender: e)
        await p.play(played, startAt: 228, context: ctx)
        await e.answer(0, .success(QueueExtension(tracks: tks("a1"), autoplay: true)))
        await p.waitForExtension(1)
        let count = await p.state.queue.original.count
        XCTAssertEqual(count, 231)
    }

    func testEndOfQueueWithoutExtensionGoesIdle() async {
        await player.play(tks("t1"), startAt: 0, context: ctx)
        await player.trackEnded()
        var s = await state
        XCTAssertEqual(s.status, .loading)
        XCTAssertEqual(s.queue.current?.id, "t1")
        await reject(0)
        s = await state
        XCTAssertEqual(s.status, .idle)
        XCTAssertNil(s.errorMessage)
        XCTAssertNil(s.queue.current)

        // an empty answer at the end leaves the player idle too
        let e = FakeExtender()
        let p = PlayerController(library: lib, output: FakeOutput(), extender: e)
        await p.play(tks("t1"), startAt: 0, context: ctx)
        await p.trackEnded()
        await e.answer(0, .success(QueueExtension(tracks: [], autoplay: true)))
        await p.waitForExtension(1)
        let st = await p.state
        XCTAssertEqual(st.status, .idle)
        XCTAssertNil(st.queue.current)
    }

    func testEndedQueuePlayAndNextRetry() async {
        for command in ["toggle", "next", "resume"] {
            let e = FakeExtender()
            let p = PlayerController(library: lib, output: FakeOutput(), extender: e)
            await p.play(tks("t1"), startAt: 0, context: ctx)
            await e.answer(0, .failure(Refused()))   // failed at t1's start
            await p.waitForExtension(1)
            await p.trackEnded()
            var n = await p.extensionRequests
            XCTAssertEqual(n, 2)   // retried once at the end
            await e.answer(1, .failure(Refused()))
            await p.waitForExtension(2)
            var s = await p.state
            XCTAssertEqual(s.status, .idle)
            XCTAssertNil(s.queue.current)

            switch command {
            case "toggle": await p.togglePlayPause()
            case "next": await p.next()
            default: await p.resume()
            }
            n = await p.extensionRequests
            XCTAssertEqual(n, 3, command)
            s = await p.state
            XCTAssertEqual(s.status, .loading, command)
            XCTAssertEqual(s.queue.current?.id, "t1", command)

            await e.answer(2, .success(QueueExtension(tracks: tks("a1"), autoplay: true)))
            await p.waitForExtension(3)
            s = await p.state
            XCTAssertEqual(s.status, .playing, command)
            XCTAssertEqual(s.queue.current?.id, "a1", command)
            XCTAssertNil(s.errorMessage)
        }
    }

    func testEndedQueueAfterEmptyAnswerPlayDoesNotAskAgain() async {
        await player.play(tks("t1"), startAt: 0, context: ctx)
        await resolve(0, [])
        await player.trackEnded()
        var s = await state
        XCTAssertEqual(s.status, .idle)
        await player.togglePlayPause()
        let n = await requests
        XCTAssertEqual(n, 1)
        s = await state
        XCTAssertEqual(s.status, .idle)
        XCTAssertNil(s.queue.current)
    }

    func testFailedExtensionRetriedAtEachStartEmptyNot() async {
        await player.play(tks("t1", "t2", "t3", "t4"), startAt: 0, context: ctx)
        await reject(0)
        var s = await state
        XCTAssertEqual(s.status, .playing)
        XCTAssertNil(s.errorMessage)
        await player.trackEnded()
        s = await state
        XCTAssertEqual(s.queue.current?.id, "t2")
        var n = await requests
        XCTAssertEqual(n, 2)
        await resolve(1, [])
        await player.trackEnded()
        s = await state
        XCTAssertEqual(s.queue.current?.id, "t3")
        n = await requests
        XCTAssertEqual(n, 2)
    }

    func testRepeatTurnedOnDuringRequestDiscardsBatch() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: ctx)
        await player.cycleRepeat()
        await resolve(0, tks("a1"), autoplay: true)
        let q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2"])
        XCTAssertEqual(q.repeatMode, .all)
    }

    func testRefreshGeneratedWhileWaitingAtEndAsksAgain() async {
        await player.play(tks("t1"), startAt: 0, context: ctx)
        await player.trackEnded()
        var s = await state
        XCTAssertEqual(s.status, .loading)
        await player.refreshGenerated()
        let n = await requests
        XCTAssertEqual(n, 2)
        s = await state
        XCTAssertEqual(s.status, .loading)
        await resolve(0, tks("x1"), autoplay: true)
        s = await state
        XCTAssertEqual(s.status, .loading)
        XCTAssertEqual(ids(s.queue), ["t1"])
        await resolve(1, tks("y1"), autoplay: true)
        s = await state
        XCTAssertEqual(s.status, .playing)
        XCTAssertEqual(s.queue.current?.id, "y1")
        XCTAssertEqual(ids(s.queue), ["t1", "y1"])
    }

    func testExtensionSupersededByRefreshGeneratedIsDiscarded() async {
        await player.play(tks("t1", "t2", "t3"), startAt: 0, context: radio)
        await player.refreshGenerated()
        var n = await requests
        XCTAssertEqual(n, 2)
        let second = await ext.call(1)
        XCTAssertEqual(ids(second), ["t1", "t2"])
        await resolve(0, tks("x1", "x2"))
        var q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2"])
        await resolve(1, tks("y1", "y2"))
        q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "y1", "y2"])
        n = await requests
        XCTAssertEqual(n, 2)
    }

    func testExtensionSupersededByPlayIsDiscarded() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: radio)
        await player.play(tks("p1", "p2"), startAt: 0, context: ctx)
        let n = await requests
        XCTAssertEqual(n, 2)
        await resolve(0, tks("x1"))
        var q = await state.queue
        XCTAssertEqual(ids(q), ["p1", "p2"])
        await resolve(1, tks("y1"), autoplay: true)
        q = await state.queue
        XCTAssertEqual(ids(q), ["p1", "p2", "y1"])
    }

    func testRefreshGeneratedInRadioKeepsOnlyNextAndAsks() async {
        await player.play(tks("t1", "t2", "t3", "t4", "t5", "t6"), startAt: 0, context: radio)
        var n = await requests
        XCTAssertEqual(n, 0)
        await player.refreshGenerated()
        let s = await state
        XCTAssertEqual(ids(s.queue), ["t1", "t2"])
        XCTAssertEqual(s.queue.current?.id, "t1")
        XCTAssertEqual(s.status, .playing)
        n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, tks("r1", "r2", "r3"))
        let q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "r1", "r2", "r3"])
    }

    func testRefreshGeneratedForgetsEmptyAnswers() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: radio)
        await resolve(0, [])
        await player.refreshGenerated()
        let n = await requests
        XCTAssertEqual(n, 2)
    }

    func testAutoplayOffWhileAutoplayTrackPlays() async {
        await player.play(tks("t1"), startAt: 0, context: ctx)
        await resolve(0, tks("a1", "a2", "a3", "a4", "a5"), autoplay: true)
        await player.trackEnded()
        var s = await state
        XCTAssertEqual(s.queue.current?.id, "a1")
        await player.dropAutoplay()
        s = await state
        XCTAssertEqual(ids(s.queue), ["t1", "a1"])
        XCTAssertEqual(s.queue.current?.id, "a1")
        XCTAssertEqual(s.status, .playing)
        let n = await requests
        XCTAssertEqual(n, 2)
        await resolve(1, [])
        await player.trackEnded()
        s = await state
        XCTAssertEqual(s.status, .idle)
        XCTAssertNil(s.errorMessage)
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t1", "a1"])
    }

    func testAutoplayBatchAfterDropIsDiscarded() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: ctx)
        await player.dropAutoplay()
        let n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, tks("a1"), autoplay: true)
        let q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2"])
    }

    func testDropAutoplayInRadioTouchesNothing() async {
        await player.play(tks("t1", "t2", "t3"), startAt: 0, context: radio)
        await player.dropAutoplay()
        var q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "t3"])
        let n = await requests
        XCTAssertEqual(n, 1)
        await resolve(0, tks("r1"))
        q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "t3", "r1"])
    }

    func testRequestExtensionForgetsEmptyAndDoesNotTrim() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: ctx)
        await resolve(0, [])
        await player.requestExtension()
        let n = await requests
        XCTAssertEqual(n, 2)
        var q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2"])
        await resolve(1, tks("a1"), autoplay: true)
        q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "a1"])
    }

    func testAutoplayOffAndOnWithRequestInFlightAsksAgain() async {
        await player.play(tks("t1", "t2"), startAt: 0, context: ctx)
        await player.dropAutoplay()
        await player.requestExtension()
        let n = await requests
        XCTAssertEqual(n, 2)
        await resolve(0, tks("x1"), autoplay: true)
        await resolve(1, tks("a1"), autoplay: true)
        let q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "a1"])
    }

    func testRequestExtensionInLongRadioDoesNothing() async {
        await player.play(tks("t1", "t2", "t3", "t4", "t5", "t6"), startAt: 0, context: radio)
        await player.requestExtension()
        let q = await state.queue
        XCTAssertEqual(ids(q), ["t1", "t2", "t3", "t4", "t5", "t6"])
        let n = await requests
        XCTAssertEqual(n, 0)
    }

    func testAutoplayTrackRecordedWithAutoplayContext() async throws {
        await player.play(tks("t1"), startAt: 0, context: ctx)
        await resolve(0, tks("a1"), autoplay: true)
        await out.set(200)
        await player.trackEnded()
        let cur = await state.queue.current?.id
        XCTAssertEqual(cur, "a1")
        await player.trackEnded()
        let plays = try await lib.snapshot().plays
        XCTAssertEqual(plays.map(\.trackId), ["t1", "a1"])
        XCTAssertEqual(plays.map(\.contextType), ["playlist", "autoplay"])
        XCTAssertEqual(plays.map(\.contextId), ["p1", nil])
    }

    func testWithoutExtenderQueueEndsAsBefore() async {
        let p = PlayerController(library: lib, output: FakeOutput())
        await p.play(tks("t1"), startAt: 0, context: radio)
        await p.trackEnded()
        let s = await p.state
        XCTAssertEqual(s.status, .idle)
        XCTAssertNil(s.queue.current)
    }
}
