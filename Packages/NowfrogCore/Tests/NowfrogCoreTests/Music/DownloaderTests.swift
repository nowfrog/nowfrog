import XCTest
@testable import NowfrogCore

/// SF `src/platform/downloader.test.ts`: the orchestration with a real library, a fake folder (names and sizes),
/// fake network and fake timers.
final class DownloaderTests: XCTestCase {
    static let MIB = 1024 * 1024
    static let GB = 1000.0 * 1000 * 1000
    static let MB = 1000 * 1000
    var MIB: Int { Self.MIB }
    var MB: Int { Self.MB }
    var GB: Double { Self.GB }

    func track(_ id: String, _ durationSec: Int = 200) -> Track {
        Track(id: id, title: "Titolo \(id)", artists: ["Artista \(id)"], durationSec: durationSec)
    }

    /// An error with a message, as the native download task throws.
    static func failure(_ message: String) -> Error {
        NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static let offline = "Unable to download a file: The Internet connection appears to be offline."
    static let lost = "Unable to download a file: The network connection was lost."
    static let forbidden = "Unable to download a file: server returned HTTP 403"

    static let writeExact: PartBehavior = { req, files in
        let size = req.end - req.start + 1
        req.onProgress(size / 2)
        files.set(req.fileName, size)
    }

    static func throwing(_ message: String) -> PartBehavior { { _, _ in throw failure(message) } }

    /// Waits for cancellation of the job (the remove), then throws as an aborted task.
    static let untilCancelled: PartBehavior = { _, _ in
        try await Task.sleep(for: .seconds(3600))
        throw failure("Download was cancelled")
    }

    var env: DownloaderEnv!
    var lib: TestDownloaderLibrary!

    override func setUp() async throws {
        let env = DownloaderEnv(behavior: Self.writeExact)
        self.env = env
        let music = try await MusicLibrary.open(path: ":memory:", now: { env.clock })
        lib = TestDownloaderLibrary(music)
    }

    struct Harness {
        let d: Downloader
        let files: FakeFiles
        let parts: Recorder<PartRequest>
        let streams: Recorder<String>
        let excluded: Recorder<String>
        let events: Recorder<DownloadEvent>
        let errors: Recorder<String>
        let env: DownloaderEnv

        /// Lets time pass running the timers due, then waits for the downloader to stop.
        func advance(_ ms: Int64) async {
            env.clock += ms
            for t in env.dueTimers() { t.fire() }
            await d.idle()
        }

        var pauseEvents: [DownloadEvent] {
            events.all.filter { if case .paused = $0 { true } else { false } }
        }
    }

    func setup(bytesInMemory: (@Sendable (String) -> Data?)? = nil,
               availableBytes: (@Sendable () throws -> Double?)? = nil) -> Harness {
        let env = self.env!
        let files = FakeFiles()
        let parts = Recorder<PartRequest>(), streams = Recorder<String>(), excluded = Recorder<String>()
        let events = Recorder<DownloadEvent>(), errors = Recorder<String>()
        let deps = DownloaderDeps(
            library: lib,
            fs: files.fs,
            downloadPart: { req in
                parts.add(req)
                try await env.behavior(req, files)
            },
            getStream: { id in
                streams.add(id)
                return (url: "https://media/\(id)", contentLength: env.length(id) ?? 5 * Self.MIB)
            },
            availableBytes: availableBytes ?? { env.available },
            excludeFromBackup: { name in
                excluded.add(name)
                if let message = env.excludeFails { throw Self.failure(message) }
            },
            bytesInMemory: bytesInMemory,
            now: { env.clock },
            setTimer: { fire, ms in env.addTimer(at: env.clock + ms, fire) },
            onError: { errors.add("\($0)") })
        let d = Downloader(deps)
        _ = d.subscribe { events.add($0) }
        return Harness(d: d, files: files, parts: parts, streams: streams, excluded: excluded, events: events,
                       errors: errors, env: env)
    }

    func waitFor(_ what: String = "", _ condition: @escaping () async -> Bool,
                 file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !(await condition()) {
            if Date() > deadline { XCTFail("timed out waiting \(what)", file: file, line: line); return }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: downloading

    func testDownloadsInRangePartsMergesChecksRenamesAndExcludesFromBackup() async throws {
        env.setLength("a", 20 * MIB)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        let ranges = h.parts.all.map { "\($0.fileName) \($0.start) \($0.end) \($0.url)" }
        XCTAssertEqual(ranges, [
            "a.m4a.part0 0 \(8 * MIB - 1) https://media/a",
            "a.m4a.part1 \(8 * MIB) \(16 * MIB - 1) https://media/a",
            "a.m4a.part2 \(16 * MIB) \(20 * MIB - 1) https://media/a",
        ])
        XCTAssertEqual(h.files.entries.map { "\($0.0)=\($0.1)" }, ["a.m4a=\(20 * MIB)"])
        XCTAssertEqual(h.excluded.all, ["a.m4a"])
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .done)
        XCTAssertEqual(row?.fileName, "a.m4a")
        XCTAssertEqual(row?.bytes, Int64(20 * MIB))
        XCTAssertEqual(row?.single, true)
        let status = await h.d.status("a")
        XCTAssertEqual(status, .done)
    }

    func testExcludeFromBackupFailureIsNotAnError() async throws {
        let h = setup()
        env.excludeFails = "old build"
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        let status = await h.d.status("a")
        XCTAssertEqual(status, .done)
    }

    func testInterruptedDownloadIsQueuedAgainWithoutPartialFiles() async throws {
        env.setLength("a", 20 * MIB)
        env.behavior = { req, files in
            if req.fileName.hasSuffix(".part1") { throw Self.failure(Self.lost) }
            try await Self.writeExact(req, files)
        }
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        var status = await h.d.status("a")
        XCTAssertEqual(status, .queued)
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .queued)
        XCTAssertEqual(h.files.names, [])
        // the network comes back: restarts after the wait
        env.behavior = Self.writeExact
        await h.advance(60_000)
        status = await h.d.status("a")
        XCTAssertEqual(status, .done)
        XCTAssertEqual(h.files.names, ["a.m4a"])
    }

    func testRepeatedNetworkErrorsPauseTheQueueRetryAfter30sOrOnWake() async throws {
        env.behavior = Self.throwing(Self.offline)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a"), track("b"), track("c"), track("e")])
        await h.d.idle()
        // 3 network errors in a row: 30 s pause (the tracks already started finish failing). With 2 downloads in
        // parallel the 4th track may or may not have started when the 3rd error pauses the queue (a real race
        // between the two jobs, decided by the scheduler): either count is correct, the pause is what matters.
        let calls = h.streams.count
        XCTAssertTrue((3...4).contains(calls), "\(calls) stream requests")
        await h.advance(29_000)
        XCTAssertEqual(h.streams.count, calls)
        // end of the pause: retries (2 in parallel), still offline → paused again
        await h.advance(2_000)
        XCTAssertEqual(h.streams.count, calls + 2)
        await h.advance(20_000)
        XCTAssertEqual(h.streams.count, calls + 2)
        for id in ["a", "b", "c", "e"] {
            let s = await h.d.status(id)
            XCTAssertEqual(s, .queued, id)
        }
        env.behavior = Self.writeExact
        await h.d.wake()
        await h.d.idle()
        await h.advance(0)
        for id in ["a", "b", "c", "e"] {
            let s = await h.d.status(id)
            XCTAssertEqual(s, .done, id)
        }
    }

    func testNotEnoughSpacePausesTheQueue() async throws {
        env.available = 150 * 1000 * 1000
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        XCTAssertEqual(h.streams.count, 0)
        var status = await h.d.status("a")
        XCTAssertEqual(status, .queued)
        await h.advance(30_000)
        XCTAssertEqual(h.streams.count, 0)
        env.available = 10 * GB
        await h.advance(30_000)
        status = await h.d.status("a")
        XCTAssertEqual(status, .done)
        XCTAssertEqual(h.files.names, ["a.m4a"])
    }

    func testNotEnoughSpaceForTheRealSizeWaitsWithoutUsingAttempts() async throws {
        env.available = Double(300 * MB)
        env.setLength("a", 150 * MB)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        XCTAssertEqual(h.parts.count, 0)
        var status = await h.d.status("a")
        XCTAssertEqual(status, .queued)
        var reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .space)
        let missing = await h.d.missingSpaceBytes()
        XCTAssertEqual(missing, Int64(50 * MB)) // 150 + 200 margin - 300 free
        // the real size stays known: getStream is not called again every 30 s
        await h.advance(30_000)
        await h.advance(30_000)
        await h.advance(30_000)
        XCTAssertEqual(h.streams.count, 1)
        reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .space)
        env.available = 10 * GB
        await h.advance(30_000)
        status = await h.d.status("a")
        XCTAssertEqual(status, .done)
        reason = await h.d.pauseReason()
        XCTAssertNil(reason)
    }

    func testSpacePauseEmitsBytesToFreeThenResumeEvent() async throws {
        env.available = Double(150 * MB)
        let h = setup()
        var reason = await h.d.pauseReason()
        XCTAssertNil(reason)
        try await h.d.start()
        try await h.d.enqueueTracks([track("a", 200)]) // estimate 200 s x 16 500 B/s = 3.3 MB
        await h.d.idle()
        XCTAssertEqual(h.pauseEvents, [.paused(reason: .space, missingBytes: Int64(3_300_000 + 200 * MB - 150 * MB))])
        reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .space)
        await h.advance(30_000) // still little space: no new event
        XCTAssertEqual(h.pauseEvents.count, 1)
        env.available = 10 * GB
        await h.advance(30_000)
        XCTAssertEqual(h.pauseEvents.last, .paused(reason: nil, missingBytes: nil))
        reason = await h.d.pauseReason()
        XCTAssertNil(reason)
        let missing = await h.d.missingSpaceBytes()
        XCTAssertNil(missing)
    }

    func testNetworkPauseEventStaysDuringRetriesAndResumesOnFirstSuccess() async throws {
        env.behavior = Self.throwing(Self.offline)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a"), track("b"), track("c")])
        await h.d.idle()
        var reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .network)
        await h.advance(31_000) // new attempt, still offline
        reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .network)
        XCTAssertEqual(h.pauseEvents, [.paused(reason: .network, missingBytes: nil)])
        env.behavior = Self.writeExact
        await h.d.wake()
        await h.d.idle()
        await h.advance(0)
        reason = await h.d.pauseReason()
        XCTAssertNil(reason)
        XCTAssertEqual(h.pauseEvents.last, .paused(reason: nil, missingBytes: nil))
    }

    func testUnknownFreeSpaceSkipsTheCheckAndTheQueueGoesOn() async throws {
        let h = setup(availableBytes: { nil })
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        let status = await h.d.status("a")
        XCTAssertEqual(status, .done)
        let reason = await h.d.pauseReason()
        XCTAssertNil(reason)
    }

    func testThrowingAvailableBytesIsReportedAndTheQueueGoesOn() async throws {
        let h = setup(availableBytes: { throw Self.failure("native not available") })
        try await h.d.start()
        try await h.d.enqueueTracks([track("a"), track("b"), track("c")])
        await h.d.idle()
        for id in ["a", "b", "c"] {
            let s = await h.d.status(id)
            XCTAssertEqual(s, .done, id)
        }
        XCTAssertGreaterThan(h.errors.count, 0)
    }

    func testAfterALongNetworkOutageATrackRetriesWithin30s() async throws {
        let offline = Flag(true)
        env.behavior = { req, files in
            if offline.value { throw Self.failure(Self.lost) }
            try await Self.writeExact(req, files)
        }
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        for _ in 0..<10 { await h.advance(30_000) }
        offline.value = false
        let calls = h.streams.count
        await h.advance(30_000)
        XCTAssertGreaterThan(h.streams.count, calls)
        let status = await h.d.status("a")
        XCTAssertEqual(status, .done)
    }

    func testTwoAttemptsThenFailed() async throws {
        env.behavior = Self.throwing(Self.forbidden)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        var status = await h.d.status("a")
        XCTAssertEqual(status, .queued)
        await h.advance(5_000)
        status = await h.d.status("a")
        XCTAssertEqual(status, .failed)
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .failed)
        XCTAssertEqual(h.streams.count, 2)
        XCTAssertEqual(h.files.names, [])
        await h.advance(10 * 60_000)
        XCTAssertEqual(h.streams.count, 2)
        // queuing it again by hand puts it back in the queue
        env.behavior = Self.writeExact
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        status = await h.d.status("a")
        XCTAssertEqual(status, .done)
    }

    func testAPartOfTheWrongSizeIsAnErrorNotACorruptFile() async throws {
        env.setLength("a", 10 * MIB)
        let size = 10 * MIB
        env.behavior = { req, files in files.set(req.fileName, size) } // Range ignored
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        await h.advance(5_000)
        let status = await h.d.status("a")
        XCTAssertEqual(status, .failed)
        XCTAssertEqual(h.files.names, [])
    }

    func testAtMostTwoTracksInParallel() async throws {
        let release = Releases()
        env.behavior = { req, files in
            await release.wait()
            files.set(req.fileName, req.end - req.start + 1)
        }
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a"), track("b"), track("c")])
        try await waitFor("2 parts") { release.count == 2 }
        // the two parallel jobs start in either order (scheduler race): only the set matters
        XCTAssertEqual(Set(h.streams.all), ["a", "b"])
        let c = await h.d.status("c")
        XCTAssertEqual(c, .queued)
        release.releaseFirst()
        try await waitFor("2 parts again") { release.count == 2 }
        XCTAssertEqual(Set(h.streams.all.prefix(2)), ["a", "b"])
        XCTAssertEqual(h.streams.all.last, "c")
        XCTAssertEqual(h.streams.all.count, 3)
        while release.count > 0 { release.releaseFirst() }
        await h.d.idle()
        for id in ["a", "b", "c"] {
            let s = await h.d.status(id)
            XCTAssertEqual(s, .done, id)
        }
    }

    func testBytesAlreadyInMemoryAreWrittenWithoutNetwork() async throws {
        let h = setup(bytesInMemory: { $0 == "a" ? Data(count: 1234) : nil })
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        XCTAssertEqual(h.streams.count, 0)
        XCTAssertEqual(h.parts.count, 0)
        XCTAssertEqual(h.files.entries.map { "\($0.0)=\($0.1)" }, ["a.m4a=1234"])
        XCTAssertEqual(h.excluded.all, ["a.m4a"])
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .done)
        XCTAssertEqual(row?.bytes, 1234)
        XCTAssertEqual(row?.fileName, "a.m4a")
    }

    func testStartRequeuesDownloadingDeletesPartsRedownloadsMissingDoneAndDeletesOrphans() async throws {
        try await lib.music.addDownloads([track("a"), track("b"), track("c")], single: true)
        try await lib.music.setDownloadStatus("a", .downloading)
        try await lib.music.setDownloadStatus("b", .done, fileName: "b.m4a", bytes: 10)
        try await lib.music.setDownloadStatus("c", .done, fileName: "c.m4a", bytes: 10)
        env.available = 0 // nothing restarts: only the restore is visible
        let h = setup()
        h.files.set("a.m4a.part0", 100)
        h.files.set("a.m4a.part3", 100)
        h.files.set("c.m4a", 10)
        h.files.set("zz.m4a", 10)
        try await h.d.start()
        await h.d.idle()
        XCTAssertEqual(h.files.names, ["c.m4a"])
        let a = await h.d.status("a"), b = await h.d.status("b"), c = await h.d.status("c")
        XCTAssertEqual(a, .queued)
        XCTAssertEqual(b, .queued)
        XCTAssertEqual(c, .done)
        let rowA = try await lib.music.download("a"), rowB = try await lib.music.download("b")
        XCTAssertEqual(rowA?.status, .queued)
        XCTAssertEqual(rowB?.status, .queued)
    }

    // MARK: collections

    func testCollectionProgressAndRemovalKeepsSinglesAndOtherCollections() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.playlist, "1", [track("a"), track("b")])
        try await h.d.enqueueTracks([track("c")])
        try await h.d.enqueueCollection(.album, "X", [track("b"), track("c")])
        var downloaded = await h.d.isCollectionDownloaded(.playlist, "1")
        XCTAssertTrue(downloaded)
        await h.d.idle()
        var p = await h.d.progress(.playlist, "1")
        XCTAssertTrue(p == (2, 2))
        p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (2, 2))
        p = await h.d.progress(.album, "nessuno")
        XCTAssertTrue(p == (0, 0))

        try await h.d.removeCollection(.playlist, "1")
        downloaded = await h.d.isCollectionDownloaded(.playlist, "1")
        XCTAssertFalse(downloaded)
        let a = await h.d.status("a")
        XCTAssertNil(a)
        let rowA = try await lib.music.download("a")
        XCTAssertNil(rowA)
        XCTAssertEqual(h.files.names.sorted(), ["b.m4a", "c.m4a"])
        let inDb = try await lib.music.isCollectionDownloaded(.playlist, "1")
        XCTAssertFalse(inDb)

        try await h.d.removeCollection(.album, "X")
        XCTAssertEqual(h.files.names, ["c.m4a"])
        let c = await h.d.status("c")
        XCTAssertEqual(c, .done)
    }

    func testIsSingleAndInDownloadedCollectionTellWhereADownloadComesFrom() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        try await h.d.enqueueTracks([track("c")])
        var v = await h.d.isSingle("a"); XCTAssertFalse(v)
        v = await h.d.inDownloadedCollection("a"); XCTAssertTrue(v)
        v = await h.d.isSingle("c"); XCTAssertTrue(v)
        v = await h.d.inDownloadedCollection("c"); XCTAssertFalse(v)
        v = await h.d.isSingle("nessuno"); XCTAssertFalse(v)
        v = await h.d.inDownloadedCollection("nessuno"); XCTAssertFalse(v)

        // also downloaded on its own: stays in the collection and becomes single
        try await h.d.enqueueTracks([track("b")])
        v = await h.d.isSingle("b"); XCTAssertTrue(v)
        v = await h.d.inDownloadedCollection("b"); XCTAssertTrue(v)

        try await h.d.removeCollection(.album, "X")
        v = await h.d.inDownloadedCollection("b"); XCTAssertFalse(v)
        v = await h.d.isSingle("b"); XCTAssertTrue(v)
        let a = await h.d.status("a")
        XCTAssertNil(a)
    }

    func testSyncCollectionDownloadsAddedTracksAndDeletesRemovedOnes() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.syncCollection(.playlist, "1", [track("a")]) // not downloaded: nothing
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertNil(a)
        try await h.d.enqueueCollection(.playlist, "1", [track("a"), track("b")])
        await h.d.idle()
        try await h.d.syncCollection(.playlist, "1", [track("b"), track("n")])
        await h.d.idle()
        XCTAssertEqual(h.files.names.sorted(), ["b.m4a", "n.m4a"])
        let p = await h.d.progress(.playlist, "1")
        XCTAssertTrue(p == (2, 2))
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved.first?.trackIds, ["b", "n"])
    }

    func testR22RemovingAnAlbumTrackExcludesItAndSyncDoesNotRedownloadIt() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b"), track("c")])
        await h.d.idle()
        var p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (3, 3))

        try await h.d.remove("b")
        await h.d.idle()
        XCTAssertEqual(h.files.names.sorted(), ["a.m4a", "c.m4a"])
        var b = await h.d.status("b")
        XCTAssertNil(b)
        let rowB = try await lib.music.download("b")
        XCTAssertNil(rowB)
        var v = await h.d.isExcluded(.album, "X", "b"); XCTAssertTrue(v)
        v = await h.d.isExcluded(.album, "X", "a"); XCTAssertFalse(v)
        v = await h.d.inDownloadedCollection("b"); XCTAssertFalse(v)
        v = await h.d.inDownloadedCollection("a"); XCTAssertTrue(v)
        // the album stays downloaded and counts only the tracks not excluded
        v = await h.d.isCollectionDownloaded(.album, "X"); XCTAssertTrue(v)
        p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (2, 2))
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved.first?.trackIds, ["a", "b", "c"])
        XCTAssertEqual(saved.first?.excludedTrackIds, ["b"])
        XCTAssertTrue(h.events.all.contains(.collection(kind: .album, id: "X", downloaded: true)))

        // neither the sync nor a new start (reconcile) queue it again
        try await h.d.syncCollection(.album, "X", [track("a"), track("b"), track("c"), track("n")])
        await h.d.idle()
        b = await h.d.status("b")
        XCTAssertNil(b)
        let n = await h.d.status("n")
        XCTAssertEqual(n, .done)
        p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (3, 3))
        try await h.d.reconcile()
        try await h.d.reload()
        await h.d.idle()
        b = await h.d.status("b")
        XCTAssertNil(b)
        v = await h.d.isExcluded(.album, "X", "b"); XCTAssertTrue(v)
        // "Retry the tracks not downloaded" (enqueueCollection on an already downloaded album) does not redownload it
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b"), track("c"), track("n")])
        await h.d.idle()
        b = await h.d.status("b")
        XCTAssertNil(b)

        // another downloader on the same database (app restart) finds the exclusion again
        let again = setup()
        for (name, size) in h.files.entries { again.files.set(name, size) }
        try await again.d.start()
        await again.d.idle()
        v = await again.d.isExcluded(.album, "X", "b"); XCTAssertTrue(v)
        b = await again.d.status("b")
        XCTAssertNil(b)
        p = await again.d.progress(.album, "X")
        XCTAssertTrue(p == (3, 3))
    }

    func testR22ACollectionTrackAlsoDownloadedAloneLosesBothDownloads() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.playlist, "1", [track("a"), track("b")])
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        var v = await h.d.isSingle("a"); XCTAssertTrue(v)
        try await h.d.remove("a")
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertNil(a)
        v = await h.d.isSingle("a"); XCTAssertFalse(v)
        v = await h.d.isExcluded(.playlist, "1", "a"); XCTAssertTrue(v)
        XCTAssertEqual(h.files.names, ["b.m4a"])
    }

    func testR22DownloadOnAnExcludedTrackRemovesTheExclusionAndQueuesIt() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        await h.d.idle()
        try await h.d.remove("b")
        await h.d.idle()

        env.available = 0 // nothing starts: the queue is visible
        try await h.d.enqueueTracks([track("b")])
        var b = await h.d.status("b")
        XCTAssertEqual(b, .queued)
        var v = await h.d.isExcluded(.album, "X", "b"); XCTAssertFalse(v)
        v = await h.d.inDownloadedCollection("b"); XCTAssertTrue(v)
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved.first?.excludedTrackIds, [])
        let p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (1, 2))
        // back in the album, not a single download
        v = await h.d.isSingle("b"); XCTAssertFalse(v)
        let row = try await lib.music.download("b")
        XCTAssertEqual(row?.single, false)

        env.available = 10 * GB
        await h.d.wake()
        await h.d.idle()
        b = await h.d.status("b")
        XCTAssertEqual(b, .done)
        XCTAssertEqual(h.files.names.sorted(), ["a.m4a", "b.m4a"])
    }

    func testR22ExcludedThenDownloadedThenAlbumRemovedTheTrackDoesNotStay() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        try await h.d.enqueueTracks([track("s")]) // a real single stays single
        await h.d.idle()
        try await h.d.remove("b")
        try await h.d.enqueueTracks([track("b")])
        await h.d.idle()
        var b = await h.d.status("b")
        XCTAssertEqual(b, .done)
        let single = await h.d.isSingle("s")
        XCTAssertTrue(single)
        try await h.d.removeCollection(.album, "X")
        await h.d.idle()
        b = await h.d.status("b")
        XCTAssertNil(b)
        let row = try await lib.music.download("b")
        XCTAssertNil(row)
        XCTAssertEqual(h.files.names, ["s.m4a"])
    }

    func testR22ACollectionWithAllTracksExcludedLosesItsDownload() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        try await h.d.enqueueCollection(.playlist, "1", [track("a"), track("c")])
        await h.d.idle()
        try await h.d.remove("a")
        var v = await h.d.isCollectionDownloaded(.album, "X"); XCTAssertTrue(v) // b stays
        try await h.d.remove("b")
        await h.d.idle()
        v = await h.d.isCollectionDownloaded(.album, "X"); XCTAssertFalse(v)
        let inDb = try await lib.music.isCollectionDownloaded(.album, "X")
        XCTAssertFalse(inDb)
        XCTAssertTrue(h.events.all.contains(.collection(kind: .album, id: "X", downloaded: false)))
        // the playlist still has c
        v = await h.d.isCollectionDownloaded(.playlist, "1"); XCTAssertTrue(v)
        let p = await h.d.progress(.playlist, "1")
        XCTAssertTrue(p == (1, 1))
        XCTAssertEqual(h.files.names, ["c.m4a"])
    }

    func testR22WhenAddDownloadsFailsDownloadKeepsTheExclusion() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        await h.d.idle()
        try await h.d.remove("b")
        lib.failNextAddDownloads(Self.failure("disk full"))
        do {
            try await h.d.enqueueTracks([track("b")])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as NSError).localizedDescription, "disk full")
        }
        let v = await h.d.isExcluded(.album, "X", "b")
        XCTAssertTrue(v)
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved.first?.excludedTrackIds, ["b"])
        let p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (1, 1))
    }

    func testR22RetryWithTheQueuePausedForNetworkStartsAtOnce() async throws {
        env.behavior = Self.throwing(Self.forbidden)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        await h.advance(5_000)
        var a = await h.d.status("a")
        XCTAssertEqual(a, .failed)
        env.behavior = Self.throwing(Self.offline)
        try await h.d.enqueueTracks([track("b"), track("c"), track("e")])
        await h.d.idle()
        let reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .network)

        env.behavior = Self.writeExact
        try await h.d.retry("a")
        await h.d.idle()
        a = await h.d.status("a")
        XCTAssertEqual(a, .done)
    }

    func testR22RetryQueuesAFailedTrackAgain() async throws {
        env.behavior = Self.throwing(Self.forbidden)
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a")])
        await h.d.idle()
        await h.advance(5_000)
        var a = await h.d.status("a")
        XCTAssertEqual(a, .failed)

        env.available = 0
        try await h.d.retry("a")
        a = await h.d.status("a")
        XCTAssertEqual(a, .queued)
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .queued)
        XCTAssertEqual(row?.single, false)

        env.available = 10 * GB
        env.behavior = Self.writeExact
        await h.d.wake()
        await h.d.idle()
        a = await h.d.status("a")
        XCTAssertEqual(a, .done)
        XCTAssertEqual(h.streams.count, 3)

        // on a track not failed (or unknown) it does nothing
        try await h.d.retry("a")
        try await h.d.retry("nessuno")
        a = await h.d.status("a")
        XCTAssertEqual(a, .done)
        let unknown = await h.d.status("nessuno")
        XCTAssertNil(unknown)
    }

    func testR22RemoveCollectionAlsoDropsExclusions() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        await h.d.idle()
        try await h.d.remove("a")
        try await h.d.removeCollection(.album, "X")
        await h.d.idle()
        let v = await h.d.isExcluded(.album, "X", "a")
        XCTAssertFalse(v)
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved, [])
        XCTAssertEqual(h.files.names, [])

        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertEqual(a, .done)
        let p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (2, 2))
    }

    // MARK: reload, markMissing, remove

    func testReloadAfterARestoreRereadsCollectionsAndTracksKeepingJustQueuedOnes() async throws {
        try await lib.music.like(track("a"))
        let snapshot = try await lib.music.snapshot(settingKeys: []) // the backup: only the like of a
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.liked, "liked", [track("a"), track("z")])
        try await h.d.enqueueTracks([track("s")])
        await h.d.idle()
        // restore: the tracks not in the backup (z, s) lose download row and place in the collection
        let removed = try await lib.music.replace(with: snapshot, settingKeys: [])
        XCTAssertEqual(removed.sorted(), ["s", "z"])
        // meanwhile the collection sync aligns Liked Songs with the new content (one more track n)
        try await h.d.syncCollection(.liked, "liked", [track("a"), track("n")])
        try await h.d.reload()
        await h.d.idle()
        let p = await h.d.progress(.liked, "liked")
        XCTAssertTrue(p == (2, 2))
        let n = await h.d.status("n"), z = await h.d.status("z"), s = await h.d.status("s")
        XCTAssertEqual(n, .done)
        XCTAssertNil(z)
        XCTAssertNil(s)
        let inCollection = await h.d.inDownloadedCollection("z")
        XCTAssertFalse(inCollection)
        XCTAssertEqual(h.files.names.sorted(), ["a.m4a", "n.m4a"])
        XCTAssertTrue(h.events.all.contains(.status(trackId: "s", status: nil)))
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved.first?.trackIds, ["a", "n"])
    }

    func testReloadDropsACollectionNoLongerInTheDatabase() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a")])
        await h.d.idle()
        try await lib.music.unmarkCollection(.album, "X")
        try await h.d.reload()
        let v = await h.d.isCollectionDownloaded(.album, "X")
        XCTAssertFalse(v)
        XCTAssertTrue(h.events.all.contains(.collection(kind: .album, id: "X", downloaded: false)))
    }

    func testMarkMissingRequeuesACollectionTrackWhoseFileIsGone() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.album, "X", [track("a"), track("b")])
        await h.d.idle()
        var p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (2, 2))
        h.files.delete("a.m4a") // deleted from the Files app

        env.available = 0 // nothing restarts: the corrected state is visible
        try await h.d.markMissing("a")
        await h.d.idle()
        var a = await h.d.status("a")
        XCTAssertEqual(a, .queued)
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.status, .queued)
        p = await h.d.progress(.album, "X")
        XCTAssertTrue(p == (1, 2))
        XCTAssertTrue(h.events.all.contains(.status(trackId: "a", status: .queued)))

        env.available = 10 * GB
        await h.d.wake()
        await h.d.idle()
        a = await h.d.status("a")
        XCTAssertEqual(a, .done)
        XCTAssertEqual(h.streams.all.filter { $0 == "a" }.count, 2)
        XCTAssertEqual(h.files.names.sorted(), ["a.m4a", "b.m4a"])
    }

    func testMarkMissingDeletesAPresentButUnreadableFile() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        env.available = 0
        try await h.d.markMissing("a")
        await h.d.idle()
        XCTAssertEqual(h.files.names, [])
        let a = await h.d.status("a")
        XCTAssertEqual(a, .queued)
        let row = try await lib.music.download("a")
        XCTAssertEqual(row?.single, true)
    }

    func testMarkMissingOfATrackNotDownloadedOrStillQueuedDoesNothing() async throws {
        env.available = 0
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        let before = h.events.count
        try await h.d.markMissing("a")
        try await h.d.markMissing("sconosciuto")
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertEqual(a, .queued)
        let unknown = await h.d.status("sconosciuto")
        XCTAssertNil(unknown)
        let statuses = h.events.all.dropFirst(before).filter { if case .status = $0 { true } else { false } }
        XCTAssertEqual(statuses, [])
    }

    func testRemoveDuringTheDownloadCancelsWithNoFileAndNoRow() async throws {
        env.behavior = Self.untilCancelled
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        try await waitFor("downloading") { await h.d.status("a") == .downloading }
        try await h.d.remove("a")
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertNil(a)
        XCTAssertEqual(h.files.names, [])
        let row = try await lib.music.download("a")
        XCTAssertNil(row)
        XCTAssertEqual(h.events.all.last, .status(trackId: "a", status: nil))
    }

    func testEventsForEveryStatusChangeAndProgressAtMost4TimesASecondPerTrack() async throws {
        env.setLength("a", 20 * MIB)
        let env = self.env!
        env.behavior = { req, files in
            for i in 1...10 { req.onProgress(i * 1000) }
            if req.fileName.hasSuffix(".part1") {
                env.clock += 300
                req.onProgress(5000)
            }
            files.set(req.fileName, req.end - req.start + 1)
        }
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        let statuses = h.events.all.compactMap { e -> DownloadStatus?? in
            if case .status(_, let s) = e { return .some(s) } else { return nil }
        }
        XCTAssertEqual(statuses, [.queued, .downloading, .done])
        let progress = h.events.all.filter { if case .progress = $0 { true } else { false } }
        XCTAssertEqual(progress, [
            .progress(trackId: "a", bytesWritten: 1000, totalBytes: 20 * MIB),
            .progress(trackId: "a", bytesWritten: 8 * MIB + 5000, totalBytes: 20 * MIB),
        ])
    }

    func testRemoveAllDropsCollectionsAndSinglesEvenInProgressThenCanDownloadAgain() async throws {
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueCollection(.playlist, "1", [track("a"), track("b")])
        try await h.d.enqueueTracks([track("c")])
        await h.d.idle()
        XCTAssertEqual(h.files.names.sorted(), ["a.m4a", "b.m4a", "c.m4a"])
        // a download in progress when removing
        env.behavior = Self.untilCancelled
        try await h.d.enqueueTracks([track("e")])
        try await waitFor("downloading") { await h.d.status("e") == .downloading }

        try await h.d.removeAll()
        await h.d.idle()
        XCTAssertEqual(h.files.names, [])
        for id in ["a", "b", "c", "e"] {
            let s = await h.d.status(id)
            XCTAssertNil(s, id)
        }
        let downloaded = await h.d.isCollectionDownloaded(.playlist, "1")
        XCTAssertFalse(downloaded)
        let rows = try await lib.music.downloads()
        XCTAssertEqual(rows, [])
        let saved = try await lib.music.downloadedCollections()
        XCTAssertEqual(saved, [])
        let bytes = try await lib.music.downloadedBytes()
        XCTAssertEqual(bytes, 0)
        XCTAssertTrue(h.events.all.contains(.collection(kind: .playlist, id: "1", downloaded: false)))
        XCTAssertTrue(h.events.all.contains(.status(trackId: "e", status: nil)))

        env.behavior = Self.writeExact
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        let a = await h.d.status("a")
        XCTAssertEqual(a, .done)
    }

    func testRemoveAllClearsTheSpacePause() async throws {
        env.available = 150 * 1000 * 1000
        let h = setup()
        try await h.d.start()
        try await h.d.enqueueTracks([track("a")])
        await h.d.idle()
        var reason = await h.d.pauseReason()
        XCTAssertEqual(reason, .space)
        try await h.d.removeAll()
        await h.d.idle()
        reason = await h.d.pauseReason()
        XCTAssertNil(reason)
    }
}

// MARK: fakes

typealias PartBehavior = @Sendable (PartRequest, FakeFiles) async throws -> Void

/// Shared state of a test (SF module-level lets): clock, timers, free space, stream lengths, part behaviour.
final class DownloaderEnv: @unchecked Sendable {
    private let lock = NSLock()
    private var _clock: Int64 = 1_000_000
    private var _timers: [FakeTimer] = []
    private var _available: Double? = 10 * 1000 * 1000 * 1000
    private var _lengths: [String: Int] = [:]
    private var _behavior: PartBehavior
    private var _excludeFails: String?

    init(behavior: @escaping PartBehavior) { _behavior = behavior }

    var clock: Int64 { get { lock.withLock { _clock } } set { lock.withLock { _clock = newValue } } }
    var available: Double? { get { lock.withLock { _available } } set { lock.withLock { _available = newValue } } }
    var behavior: PartBehavior { get { lock.withLock { _behavior } } set { lock.withLock { _behavior = newValue } } }
    var excludeFails: String? { get { lock.withLock { _excludeFails } } set { lock.withLock { _excludeFails = newValue } } }
    func setLength(_ id: String, _ n: Int) { lock.withLock { _lengths[id] = n } }
    func length(_ id: String) -> Int? { lock.withLock { _lengths[id] } }

    func addTimer(at: Int64, _ fire: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let t = FakeTimer(at: at, fire)
        lock.withLock { _timers.append(t) }
        return { t.cancel() }
    }

    func dueTimers() -> [FakeTimer] {
        let now = clock
        return lock.withLock { _timers }.filter { $0.takeIfDue(now) }
    }
}

final class FakeTimer: @unchecked Sendable {
    private let lock = NSLock()
    let at: Int64
    private let fn: @Sendable () -> Void
    private var cancelled = false
    init(at: Int64, _ fn: @escaping @Sendable () -> Void) { self.at = at; self.fn = fn }
    func cancel() { lock.withLock { cancelled = true } }
    /// Not cancelled and due: marks it as run.
    func takeIfDue(_ now: Int64) -> Bool {
        lock.withLock {
            guard !cancelled, at <= now else { return false }
            cancelled = true
            return true
        }
    }
    func fire() { fn() }
}

/// Fake download folder: only names (in insertion order, like a JS Map) and sizes.
final class FakeFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [String] = []
    private var sizes: [String: Int] = [:]

    func set(_ name: String, _ size: Int) {
        lock.withLock {
            if sizes[name] == nil { order.append(name) }
            sizes[name] = size
        }
    }
    func get(_ name: String) -> Int? { lock.withLock { sizes[name] } }
    func delete(_ name: String) {
        lock.withLock {
            if sizes.removeValue(forKey: name) != nil { order.removeAll { $0 == name } }
        }
    }
    var names: [String] { lock.withLock { order } }
    var entries: [(String, Int)] { lock.withLock { order.map { ($0, sizes[$0] ?? 0) } } }

    var fs: DownloadFs {
        DownloadFs(
            list: { self.names },
            size: { self.get($0) },
            remove: { self.delete($0) },
            append: { target, source in self.set(target, (self.get(target) ?? 0) + (self.get(source) ?? 0)) },
            write: { name, bytes in self.set(name, bytes.count) },
            rename: { from, to in
                guard let v = self.get(from) else { throw DownloaderTests.failure("missing \(from)") }
                self.delete(from)
                self.set(to, v)
            })
    }
}

final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ x: T) { lock.withLock { items.append(x) } }
    var all: [T] { lock.withLock { items } }
    var count: Int { lock.withLock { items.count } }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

/// Parts waiting to be released one at a time (SF `release` array of resolvers).
final class Releases: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { await withCheckedContinuation { c in lock.withLock { waiting.append(c) } } }
    var count: Int { lock.withLock { waiting.count } }
    func releaseFirst() {
        let c: CheckedContinuation<Void, Never>? = lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }
        c?.resume()
    }
}

/// The real library, with addDownloads that can fail once (SF vi.spyOn(...).mockRejectedValueOnce).
final class TestDownloaderLibrary: DownloaderLibrary, @unchecked Sendable {
    let music: MusicLibrary
    private let lock = NSLock()
    private var nextAddError: Error?
    init(_ music: MusicLibrary) { self.music = music }

    func failNextAddDownloads(_ e: Error) { lock.withLock { nextAddError = e } }

    func addDownloads(_ tracks: [Track], single: Bool) async throws {
        let e: Error? = lock.withLock { defer { nextAddError = nil }; return nextAddError }
        if let e { throw e }
        try await music.addDownloads(tracks, single: single)
    }
    func setDownloadStatus(_ trackId: String, _ status: DownloadStatus, fileName: String?, bytes: Int64?) async throws {
        try await music.setDownloadStatus(trackId, status, fileName: fileName, bytes: bytes)
    }
    func downloads(status: DownloadStatus?) async throws -> [DownloadRecord] { try await music.downloads(status: status) }
    func removeDownload(_ trackId: String) async throws { try await music.removeDownload(trackId) }
    func markCollectionDownloaded(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        try await music.markCollectionDownloaded(kind, id, tracks)
    }
    func unmarkCollection(_ kind: CollectionKind, _ id: String) async throws { try await music.unmarkCollection(kind, id) }
    func downloadedCollections() async throws -> [DownloadedCollection] { try await music.downloadedCollections() }
    func setTrackExcluded(_ trackId: String, _ excluded: Bool) async throws { try await music.setTrackExcluded(trackId, excluded) }
}

// SF backupService.ts afterRestore: removed downloads one by one, then reload, then reconcile; one failure never stops
// the next steps (the library is already restored).
private actor FakeRestoreDownloader: RestorableDownloader {
    var calls: [String] = []
    let failing: Set<String>
    init(failing: Set<String> = []) { self.failing = failing }
    private func step(_ name: String) throws {
        calls.append(name)
        if failing.contains(name) { throw DownloadError(kind: .error, message: name) }
    }
    func remove(_ trackId: String) async throws { try step("remove:\(trackId)") }
    func reload() async throws { try step("reload") }
    func reconcile() async throws { try step("reconcile") }
}

final class AfterRestoreTests: XCTestCase {
    func testRemovesThenReloadsThenReconciles() async {
        let d = FakeRestoreDownloader()
        await afterMusicRestore(removedDownloads: ["a", "b"], downloader: d)
        let calls = await d.calls
        XCTAssertEqual(calls, ["remove:a", "remove:b", "reload", "reconcile"])
    }

    func testAFailingStepDoesNotStopTheOthers() async {
        let d = FakeRestoreDownloader(failing: ["remove:a", "reload"])
        let errors = CallCounter()
        await afterMusicRestore(removedDownloads: ["a", "b"], downloader: d) { _ in errors.add() }
        let calls = await d.calls
        XCTAssertEqual(calls, ["remove:a", "remove:b", "reload", "reconcile"])
        XCTAssertEqual(errors.value, 2)
    }
}
