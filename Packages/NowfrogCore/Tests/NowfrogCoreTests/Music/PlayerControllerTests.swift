import XCTest
@testable import NowfrogCore

actor FakeOutput: AudioOutput {
    var loaded: [String] = []
    var playing = false
    var pos: Double = 0
    var failIds: Set<String> = []
    var seeks: [Double] = []
    func load(_ track: Track) async throws {
        if failIds.contains(track.id) { throw URLError(.badServerResponse) }
        loaded.append(track.id); pos = 0
    }
    func play() async { playing = true }
    func pause() async { playing = false }
    func stop() async { playing = false }
    func seek(to s: Double) async { pos = s; seeks.append(s) }
    var position: Double { pos }
    var duration: Double { 0 }
    func set(_ p: Double) { pos = p }
    func fail(_ id: String) { failIds.insert(id) }
}

final class Clock64: @unchecked Sendable { var ms: Int64 = 1_000_000 }

private func mk(_ id: String, _ d: Int = 200) -> Track { Track(id: id, title: id, artists: ["a"], durationSec: d) }
private let album = PlayContext(type: .album, id: "al1", title: "Album")

final class PlayerControllerTests: XCTestCase {
    var lib: MusicLibrary!
    var out: FakeOutput!
    var clock: Clock64!
    var player: PlayerController!

    override func setUp() async throws {
        clock = Clock64()
        let c = clock!
        lib = try await MusicLibrary.open(path: ":memory:", now: { c.ms })
        out = FakeOutput()
        player = PlayerController(library: lib, output: out, now: { c.ms })
    }

    func plays() async throws -> [Play] { try await lib.snapshot().plays }

    func testStartWritesProvisionalRow() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        let p = try await plays()
        XCTAssertEqual(p, [Play(trackId: "t1", startedAt: 1_000_000, listenedSec: 0, counted: false, skipped: false, contextType: "album", contextId: "al1")])
        let loaded = await out.loaded, playing = await out.playing
        XCTAssertEqual(loaded, ["t1"]); XCTAssertTrue(playing)
        let st = await player.state
        XCTAssertEqual(st.status, .playing); XCTAssertEqual(st.queue.current, mk("t1"))
    }

    func testSkipBeforeThresholdRecordsSkip() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        await out.set(10)
        await player.next()
        let p = try await plays()
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0].listenedSec, 10); XCTAssertTrue(p[0].skipped); XCTAssertFalse(p[0].counted)
        XCTAssertEqual(p[1].trackId, "t2")
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t1", "t2"])
    }

    func testSkipAfterThresholdCountedNotSkip() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        await out.set(45)
        await player.next()
        let p = try await plays()
        XCTAssertTrue(p[0].counted); XCTAssertFalse(p[0].skipped)
    }

    func testNaturalEndCountedWithFullDuration() async throws {
        await player.play([mk("t1", 180), mk("t2")], startAt: 0, context: album)
        await out.set(179.4)
        await player.trackEnded()
        let p = try await plays()
        XCTAssertEqual(p[0].listenedSec, 180); XCTAssertTrue(p[0].counted); XCTAssertFalse(p[0].skipped)
    }

    func testQueueEndStops() async throws {
        await player.play([mk("t1")], startAt: 0, context: album)
        await player.trackEnded()
        let st = await player.state
        XCTAssertNil(st.queue.current); XCTAssertEqual(st.status, .idle)
        let playing = await out.playing
        XCTAssertFalse(playing)
    }

    func testRepeatOneReplaysAsNewPlay() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        await player.cycleRepeat(); await player.cycleRepeat()   // off → all → one
        await player.trackEnded()
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t1", "t1"])
        let p = try await plays()
        XCTAssertEqual(p.map(\.trackId), ["t1", "t1"])
    }

    func testInterruptionFinalisesPlay() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        await out.set(50)
        await player.interrupted()
        var p = try await plays()
        XCTAssertEqual(p.count, 1); XCTAssertEqual(p[0].listenedSec, 50); XCTAssertTrue(p[0].counted); XCTAssertFalse(p[0].skipped)
        let st = await player.state
        XCTAssertEqual(st.status, .paused)
        // resuming and finishing updates the same row, no duplicate
        await player.resume(); await out.set(120); await player.next()
        p = try await plays()
        XCTAssertEqual(p.count, 2); XCTAssertEqual(p[0].listenedSec, 120)
    }

    func testPreviousWithin3SecondsGoesBack() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 1, context: album)
        await out.set(2)
        await player.previous()
        let st = await player.state
        XCTAssertEqual(st.queue.current, mk("t1"))
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t2", "t1"])
    }

    func testPreviousAfter3SecondsRestarts() async throws {
        await player.play([mk("t1"), mk("t2")], startAt: 1, context: album)
        await out.set(40)
        await player.previous()
        let seeks = await out.seeks, loaded = await out.loaded
        XCTAssertEqual(seeks, [0]); XCTAssertEqual(loaded, ["t2"])
        let p = try await plays()
        XCTAssertEqual(p.count, 1)
    }

    func testLoadFailureSetsErrorAndNoRow() async throws {
        await out.fail("t1")
        await player.play([mk("t1")], startAt: 0, context: album)
        let st = await player.state
        XCTAssertEqual(st.status, .error)
        let p = try await plays()
        XCTAssertEqual(p, [])
    }

    func testPauseResume() async throws {
        await player.play([mk("t1")], startAt: 0, context: album)
        await player.pause()
        var st = await player.state
        XCTAssertEqual(st.status, .paused)
        await player.resume()
        st = await player.state
        XCTAssertEqual(st.status, .playing)
    }

    func testUnknownDurationUsesEngineAndSavesIt() async throws {
        await player.play([mk("t1", 0), mk("t2")], startAt: 0, context: album)
        await out.set(25)
        await player.next()
        let p = try await plays()
        XCTAssertFalse(p[0].counted)   // threshold 30 when unknown
    }
}
