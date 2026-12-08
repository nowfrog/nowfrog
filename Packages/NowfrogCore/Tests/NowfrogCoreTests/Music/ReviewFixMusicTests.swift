import XCTest
@testable import NowfrogCore

private func mk(_ id: String, _ d: Int = 200) -> Track { Track(id: id, title: id, artists: ["a"], durationSec: d) }
private let album = PlayContext(type: .album, id: "al1", title: "Album")

/// Output whose position is lost once paused (a real AVAudioEngine stopped by the system), with loads that can be held.
actor GatedOutput: AudioOutput {
    var loaded: [String] = []
    var pos: Double = 0
    var playing = false
    var stops = 0
    var hold: Set<String> = []
    var failOnce: Set<String> = []
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    func load(_ track: Track) async throws {
        if failOnce.remove(track.id) != nil { throw URLError(.badServerResponse) }
        if hold.contains(track.id) { await withCheckedContinuation { waiters[track.id] = $0 } }
        loaded.append(track.id); pos = 0
    }
    func release(_ id: String) { hold.remove(id); waiters.removeValue(forKey: id)?.resume() }
    func isWaiting(_ id: String) -> Bool { waiters[id] != nil }
    func play() async { playing = true }
    func pause() async { playing = false; pos = 0 }
    func stop() async { playing = false; stops += 1 }
    func seek(to s: Double) async { pos = s }
    var position: Double { pos }
    var duration: Double { 0 }
    func set(_ p: Double) { pos = p }
    func setHold(_ id: String) { hold.insert(id) }
    func setFailOnce(_ id: String) { failOnce.insert(id) }
}

/// Play store whose startPlay can be held, recording rows like MusicLibrary.
actor GatedStore: PlayStore {
    var rows: [Int64: Play] = [:]
    var next: Int64 = 1
    var holdStart = false
    private var waiter: CheckedContinuation<Void, Never>?
    func startPlay(_ t: Track, startedAt: Int64, context: PlayContext?) async throws -> Int64 {
        if holdStart { await withCheckedContinuation { waiter = $0 } }
        let id = next; next += 1
        rows[id] = Play(trackId: t.id, startedAt: startedAt, listenedSec: 0, counted: false, skipped: false)
        return id
    }
    func finishPlay(_ playId: Int64?, _ t: Track, _ p: Play) async throws {
        if let playId, rows[playId] != nil { rows[playId] = p; return }
        let id = next; next += 1
        rows[id] = p
    }
    func setHold(_ on: Bool) { holdStart = on }
    func releaseStart() { waiter?.resume(); waiter = nil }
    var isHolding: Bool { waiter != nil }
    var sorted: [Play] { rows.keys.sorted().map { rows[$0]! } }
}

private func until(_ cond: @escaping () async -> Bool) async {
    for _ in 0..<500 { if await cond() { return }; try? await Task.sleep(for: .milliseconds(2)) }
}

final class PlayerReviewFixTests: XCTestCase {
    final class Clock: @unchecked Sendable { var ms: Int64 = 1_000 }

    // C2: the listened seconds are read before pausing (a stopped engine reports 0 afterwards)
    func testInterruptionReadsPositionBeforePausing() async throws {
        let out = GatedOutput(), store = GatedStore()
        let p = PlayerController(library: store, output: out, now: { 1_000 })
        await p.play([mk("t1")], startAt: 0, context: album)
        await out.set(120)
        await p.interrupted()
        let rows = await store.sorted
        XCTAssertEqual(rows.first?.listenedSec, 120)
        XCTAssertEqual(rows.first?.counted, true)
    }

    // C2 (pause then Next): the position at pause time is kept for the final row
    func testPauseThenNextKeepsListenedSeconds() async throws {
        let out = GatedOutput(), store = GatedStore()
        let p = PlayerController(library: store, output: out, now: { 1_000 })
        await p.play([mk("t1"), mk("t2")], startAt: 0, context: album)
        await out.set(90)
        await p.pause()
        await p.next()
        let rows = await store.sorted
        XCTAssertEqual(rows.first?.listenedSec, 90)
        XCTAssertEqual(rows.first?.skipped, false)
    }

    // I4: pause while loading cancels the start; resume loads again
    func testPauseDuringLoadingCancelsStart() async throws {
        let out = GatedOutput(), store = GatedStore()
        let p = PlayerController(library: store, output: out, now: { 1_000 })
        await out.setHold("t1")
        let started = Task { await p.play([mk("t1")], startAt: 0, context: album) }
        await until { await out.isWaiting("t1") }
        await p.pause()
        var st = await p.state
        XCTAssertEqual(st.status, .paused)
        await out.release("t1")
        await started.value
        st = await p.state
        XCTAssertEqual(st.status, .paused)
        var playing = await out.playing
        XCTAssertFalse(playing)
        let rows = await store.sorted
        XCTAssertEqual(rows, [])
        await p.resume()
        st = await p.state
        playing = await out.playing
        XCTAssertEqual(st.status, .playing); XCTAssertTrue(playing)
    }

    // I4: an interruption while loading leaves a resumable pause, not an error or a silent start
    func testInterruptionDuringLoading() async throws {
        let out = GatedOutput(), store = GatedStore()
        let p = PlayerController(library: store, output: out, now: { 1_000 })
        await out.setHold("t1")
        let started = Task { await p.play([mk("t1")], startAt: 0, context: album) }
        await until { await out.isWaiting("t1") }
        await p.interrupted()
        await out.release("t1")
        await started.value
        let st = await p.state, playing = await out.playing
        XCTAssertEqual(st.status, .paused); XCTAssertFalse(playing)
    }

    // I5: play after an error retries the current song
    func testPlayAfterErrorRetries() async throws {
        let out = GatedOutput(), store = GatedStore()
        let p = PlayerController(library: store, output: out, now: { 1_000 })
        await out.setFailOnce("t1")
        await p.play([mk("t1")], startAt: 0, context: album)
        var st = await p.state
        XCTAssertEqual(st.status, .error)
        await p.togglePlayPause()
        st = await p.state
        XCTAssertEqual(st.status, .playing)
        let loaded = await out.loaded
        XCTAssertEqual(loaded, ["t1"])
    }

    // I6: Next while the provisional row is being written: one row per song, the first one finished
    func testNextDuringStartPlayWritesOneRowPerSong() async throws {
        let out = GatedOutput(), store = GatedStore()
        let clock = Clock()
        let p = PlayerController(library: store, output: out, now: { clock.ms })
        await store.setHold(true)
        let started = Task { await p.play([mk("t1"), mk("t2")], startAt: 0, context: album) }
        await until { await store.isHolding }
        await store.setHold(false)
        await out.set(5)
        clock.ms = 2_000
        let skip = Task { await p.next() }
        try? await Task.sleep(for: .milliseconds(20))
        await store.releaseStart()
        await started.value
        await skip.value
        let rows = await store.sorted
        XCTAssertEqual(rows.map(\.trackId), ["t1", "t2"])
        XCTAssertEqual(rows[0].listenedSec, 5); XCTAssertTrue(rows[0].skipped)
    }
}

final class StreamRetryTests: XCTestCase {
    actor Log { var events: [String] = []; func add(_ s: String) { events.append(s) } }

    func run(_ failures: [Error], needed: Bool = true) async throws -> [String] {
        let log = Log()
        let queue = LockedBox(failures)
        try await StreamRetry.load("v1",
            resolve: { id in await log.add("resolve \(id)"); return StreamInfo(url: "u", mimeType: "a", bitrate: 1, itag: 140, expiresAt: .distantFuture) },
            invalidate: { id in await log.add("invalidate \(id)") },
            sleep: { await log.add("sleep \($0)") },
            isNeeded: { needed },
            load: { _ in await log.add("load"); if let e = queue.pop() { throw e } })
        return await log.events
    }

    func testOkNoRetry() async throws {
        let e = try await run([])
        XCTAssertEqual(e, ["resolve v1", "load"])
    }
    func test403RetriesOnceWithFreshURL() async throws {
        let e = try await run([RangeDownloadError.status(403)])
        XCTAssertEqual(e, ["resolve v1", "load", "invalidate v1", "resolve v1", "load"])
    }
    func testNetworkDropRetriesAfterDelay() async throws {
        let e = try await run([URLError(.networkConnectionLost)])
        XCTAssertEqual(e, ["resolve v1", "load", "sleep 1.5", "invalidate v1", "resolve v1", "load"])
    }
    func testOtherStatusNotRetried() async {
        do { _ = try await run([RangeDownloadError.status(404)]); XCTFail() } catch { XCTAssertEqual(error as? RangeDownloadError, .status(404)) }
    }
    func testSecondFailureThrown() async {
        do { _ = try await run([RangeDownloadError.status(403), RangeDownloadError.status(403)]); XCTFail() }
        catch { XCTAssertEqual(error as? RangeDownloadError, .status(403)) }
    }
    func testNotNeededAfterDelayStops() async {
        do { _ = try await run([URLError(.networkConnectionLost)], needed: false); XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }
}

final class LockedBox: @unchecked Sendable {
    private var items: [Error]
    private let lock = NSLock()
    init(_ items: [Error]) { self.items = items }
    func pop() -> Error? { lock.lock(); defer { lock.unlock() }; return items.isEmpty ? nil : items.removeFirst() }
}
