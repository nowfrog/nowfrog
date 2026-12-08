import XCTest
@testable import NowfrogCore

private let MIB = 1024 * 1024
private let MB = 1000 * 1000

/// SF `src/core/downloads/parts.test.ts`.
final class DownloadPartsTests: XCTestCase {
    func testTwentyMiBInThreeContiguousParts() {
        let parts = DownloadParts.split(contentLength: 20 * MIB)
        XCTAssertEqual(parts, [0...(8 * MIB - 1), (8 * MIB)...(16 * MIB - 1), (16 * MIB)...(20 * MIB - 1)])
        for p in parts { XCTAssertLessThanOrEqual(p.count, 8 * MIB) }
        for i in 1..<parts.count { XCTAssertEqual(parts[i].lowerBound, parts[i - 1].upperBound + 1) }
    }
    func testExactMultipleHasNoEmptyPart() {
        XCTAssertEqual(DownloadParts.split(contentLength: 16 * MIB), [0...(8 * MIB - 1), (8 * MIB)...(16 * MIB - 1)])
    }
    func testSmallFileAndCustomMax() {
        XCTAssertEqual(DownloadParts.split(contentLength: 1000), [0...999])
        XCTAssertEqual(DownloadParts.split(contentLength: 10, maxBytes: 4), [0...3, 4...7, 8...9])
    }
    func testInvalidLength() {
        XCTAssertEqual(DownloadParts.split(contentLength: 0), [])
        XCTAssertEqual(DownloadParts.split(contentLength: -5), [])
        XCTAssertEqual(DownloadParts.split(contentLength: 10, maxBytes: 0), [])
    }
}

/// SF `src/core/downloads/queue.test.ts`.
final class DownloadQueueTests: XCTestCase {
    typealias Q = DownloadScheduler

    func testAtMostTwoInParallelInQueueOrder() {
        let s = SchedulerState()
        XCTAssertEqual(Q.maxParallel, 2)
        XCTAssertEqual(Q.selectToStart(s, ["a", "b", "c"], active: 0, now: 0), ["a", "b"])
        XCTAssertEqual(Q.selectToStart(s, ["a", "b", "c"], active: 1, now: 0), ["a"])
        XCTAssertEqual(Q.selectToStart(s, ["a", "b", "c"], active: 2, now: 0), [])
    }
    func testTwoAttemptsThenFailedWithGrowingWait() {
        XCTAssertEqual(Q.maxAttempts, 2)
        var s = SchedulerState()
        let first = Q.recordFailure(s, "a", .error, now: 1_000)
        XCTAssertEqual(first.status, .queued)
        s = first.state
        XCTAssertEqual(Q.selectToStart(s, ["a", "b"], active: 0, now: 1_000), ["b"])
        XCTAssertEqual(Q.nextWakeAt(s, ["a"], now: 1_000), 1_000 + Q.retryDelayMs(1))
        XCTAssertEqual(Q.selectToStart(s, ["a", "b"], active: 0, now: 1_000 + Q.retryDelayMs(1)), ["a", "b"])
        XCTAssertEqual(Q.recordFailure(s, "a", .error, now: 50_000).status, .failed)
        XCTAssertGreaterThan(Q.retryDelayMs(2), Q.retryDelayMs(1))
    }
    func testInterruptedDoesNotConsumeAttempts() {
        var s = SchedulerState()
        for _ in 0..<5 {
            let r = Q.recordFailure(s, "a", .interrupted, now: 0)
            XCTAssertEqual(r.status, .queued)
            s = r.state
        }
        XCTAssertEqual(Q.recordFailure(s, "a", .error, now: 0).status, .queued)
    }
    func testRepeatedNetworkErrorsPauseTheQueue() {
        var s = SchedulerState()
        for i in 0..<(Q.networkErrorsBeforePause - 1) { s = Q.recordFailure(s, "t\(i)", .interrupted, now: 0).state }
        XCTAssertFalse(Q.isPaused(s, now: 0))
        s = Q.recordFailure(s, "x", .interrupted, now: 10).state
        XCTAssertTrue(Q.isPaused(s, now: 10))
        XCTAssertEqual(s.pause?.reason, .network)
        XCTAssertEqual(Q.selectToStart(s, ["y"], active: 0, now: 10), [])
        XCTAssertEqual(Q.nextWakeAt(s, ["y"], now: 10), 10 + Q.pauseRetryMs)
        XCTAssertFalse(Q.isPaused(s, now: 10 + Q.pauseRetryMs))
        XCTAssertEqual(Q.selectToStart(s, ["y"], active: 0, now: 10 + Q.pauseRetryMs), ["y"])
        let again = Q.recordFailure(s, "y", .interrupted, now: 40_000).state
        XCTAssertTrue(Q.isPaused(again, now: 40_000))
        let r = Q.resume(again)
        XCTAssertFalse(Q.isPaused(r, now: 40_000))
        XCTAssertEqual(Q.selectToStart(r, ["x", "y"], active: 0, now: 40_000), ["x", "y"])
    }
    func testSuccessResetsStreakAndRetries() {
        var s = Q.recordFailure(SchedulerState(), "a", .error, now: 0).state
        s = Q.recordFailure(s, "b", .interrupted, now: 0).state
        s = Q.recordSuccess(s, "a")
        XCTAssertEqual(s.networkStreak, 0)
        XCTAssertNil(s.retries["a"])
        s = Q.forget(s, "b")
        XCTAssertNil(s.retries["b"])
    }
    func testNotEnoughSpacePausesTheQueue() {
        XCTAssertEqual(Q.spaceMarginBytes, Int64(200 * MB))
        XCTAssertTrue(Q.hasRoom(available: Double(300 * MB), needed: Int64(50 * MB)))
        XCTAssertFalse(Q.hasRoom(available: Double(240 * MB), needed: Int64(50 * MB)))
        let s = Q.pauseForSpace(SchedulerState(), now: 1_000)
        XCTAssertEqual(s.pause?.reason, .space)
        XCTAssertEqual(Q.selectToStart(s, ["a"], active: 0, now: 1_000), [])
        XCTAssertEqual(Q.nextWakeAt(s, ["a"], now: 1_000), 1_000 + Q.pauseRetryMs)
    }
    func testLongInterruptionRetriesAtLeastEvery30s() {
        var s = SchedulerState()
        for _ in 0..<12 { s = Q.recordFailure(s, "a", .interrupted, now: 1_000).state }
        XCTAssertLessThanOrEqual(s.retries["a"]!.notBefore, 1_000 + Q.pauseRetryMs)
        XCTAssertGreaterThan(Q.retryDelayMs(10), Q.pauseRetryMs)
    }
    func testUnknownFreeSpaceSkipsTheCheck() {
        XCTAssertTrue(Q.hasRoom(available: .nan, needed: Int64(50 * MB)))
        XCTAssertTrue(Q.hasRoom(available: nil, needed: Int64(50 * MB)))
        XCTAssertTrue(Q.hasRoom(available: .infinity, needed: Int64(50 * MB)))
    }
    func testMissingBytes() {
        XCTAssertEqual(Q.missingBytes(available: Double(240 * MB), needed: Int64(50 * MB)), Int64(10 * MB))
        XCTAssertEqual(Q.missingBytes(available: Double(300 * MB), needed: Int64(50 * MB)), 0)
        XCTAssertEqual(Q.missingBytes(available: .nan, needed: Int64(50 * MB)), 0)
    }
    func testEstimateFromDuration() {
        XCTAssertGreaterThan(Q.estimateBytes(240), Int64(3 * MB))
        XCTAssertLessThan(Q.estimateBytes(240), Int64(6 * MB))
        XCTAssertGreaterThanOrEqual(Q.estimateBytes(0), Int64(8 * MB))
    }
    func testNextWakeNilWhenNothingToWaitFor() {
        XCTAssertNil(Q.nextWakeAt(SchedulerState(), ["a"], now: 0))
        XCTAssertNil(Q.nextWakeAt(SchedulerState(), [], now: 0))
    }
    func testRestoredStatus() {
        XCTAssertEqual(DownloadStatus.downloading.restored, .queued)
        XCTAssertEqual(DownloadStatus.done.restored, .done)
        XCTAssertEqual(DownloadStatus.failed.restored, .failed)
        XCTAssertEqual(DownloadStatus.queued.restored, .queued)
    }
    func testFailureKindSeparatesNetworkFromErrors() {
        // messages (SF NETWORK_MESSAGE and the task prefix rules)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: The Internet connection appears to be offline."), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: The network connection was lost."), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: The request timed out."), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: Could not connect to the server."), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Network request failed"), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: La connessione Internet sembra non essere attiva."), .interrupted)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: server returned HTTP 403"), .error)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: Download completed without a saved file"), .error)
        XCTAssertEqual(Q.failureKind(message: "Unable to download a file: Failed to move downloaded file: boh"), .error)
        // typed errors
        XCTAssertEqual(Q.failureKind(DownloadError(kind: .error, message: "wrong size")), .error)
        XCTAssertEqual(Q.failureKind(DownloadError(kind: .interrupted, message: "paused")), .interrupted)
        XCTAssertEqual(Q.failureKind(URLError(.notConnectedToInternet)), .interrupted)
        XCTAssertEqual(Q.failureKind(URLError(.timedOut)), .interrupted)
        XCTAssertEqual(Q.failureKind(URLError(.networkConnectionLost)), .interrupted)
        XCTAssertEqual(Q.failureKind(URLError(.cancelled)), .interrupted)
        XCTAssertEqual(Q.failureKind(URLError(.badServerResponse)), .error)
        XCTAssertEqual(Q.failureKind(Classified(kind: .interrupted)), .interrupted)
        XCTAssertEqual(Q.failureKind(Classified(kind: .error)), .error)
        XCTAssertEqual(Q.failureKind(RangeDownloadError.status(403)), .error)
    }
    private struct Classified: DownloadFailureClassifying { let kind: FailureKind; var downloadFailureKind: FailureKind { kind } }
}

/// SF `src/core/downloads/reconcile.test.ts`.
final class DownloadReconcileTests: XCTestCase {
    private func row(_ id: String, _ status: DownloadStatus, wanted: Bool = true) -> ReconcileRow {
        ReconcileRow(trackId: id, status: status, fileName: status == .done ? DownloadFiles.fileName(for: id) : nil, wanted: wanted)
    }
    func testFileNames() {
        XCTAssertEqual(DownloadFiles.fileName(for: "z8JMXaQxI6U"), "z8JMXaQxI6U.m4a")
        XCTAssertEqual(DownloadFiles.fileName(for: "a/b..c"), "a_b__c.m4a")
        XCTAssertEqual(DownloadFiles.partFileName("x.m4a", 2), "x.m4a.part2")
        XCTAssertTrue(DownloadFiles.isPartFile("x.m4a.part0"))
        XCTAssertTrue(DownloadFiles.isPartFile("x.m4a.part12"))
        XCTAssertFalse(DownloadFiles.isPartFile("x.m4a"))
    }
    func testInterruptedDownloadIsRequeuedWithoutPartials() {
        let plan = DownloadFiles.planReconcile(rows: [row("a", .downloading)], files: ["a.m4a.part0", "a.m4a.part1"])
        XCTAssertEqual(plan.requeue, ["a"])
        XCTAssertEqual(plan.deleteFiles.sorted(), ["a.m4a.part0", "a.m4a.part1"])
        XCTAssertEqual(plan.removeRows, [])
    }
    func testDoneWithoutFileIsRequeued() {
        let plan = DownloadFiles.planReconcile(rows: [row("a", .done), row("b", .done)], files: ["b.m4a"])
        XCTAssertEqual(plan.requeue, ["a"])
        XCTAssertEqual(plan.deleteFiles, [])
    }
    func testUnwantedRowsGoWithTheirFile() {
        let plan = DownloadFiles.planReconcile(rows: [row("a", .done, wanted: false), row("b", .queued, wanted: false)], files: ["a.m4a"])
        XCTAssertEqual(plan.removeRows.sorted(), ["a", "b"])
        XCTAssertEqual(plan.deleteFiles, ["a.m4a"])
        XCTAssertEqual(plan.requeue, [])
    }
    func testOrphanM4aDeletedOtherFilesKept() {
        let plan = DownloadFiles.planReconcile(rows: [row("a", .queued)], files: ["a.m4a", "zz.m4a", "note.txt"])
        XCTAssertEqual(plan.deleteFiles.sorted(), ["a.m4a", "zz.m4a"])
    }
    func testActiveDownloadsUntouched() {
        let plan = DownloadFiles.planReconcile(rows: [row("a", .downloading), row("b", .done)],
                                               files: ["a.m4a.part0", "b.m4a", "c.m4a.part3"], active: ["a"])
        XCTAssertEqual(plan.requeue, [])
        XCTAssertEqual(plan.deleteFiles, ["c.m4a.part3"])
    }
}

/// SF `sync.test.ts` (coalesce part; the collection sync runs on the real library in LibraryDownloadsTests).
final class CoalescedTests: XCTestCase {
    final class Harness: @unchecked Sendable {
        var timers: [@Sendable () -> Void] = []
        var runs = 0
        var release: CheckedContinuation<Void, Never>?
        let lock = NSLock()
    }

    func testCloseRequestsRunOnce() async {
        let h = Harness()
        let c = Coalesced(delayMs: 500, setTimer: { fn, _ in h.lock.withLock { h.timers.append(fn) } }) {
            h.lock.withLock { h.runs += 1 }
        }
        await c.request(); await c.request(); await c.request()
        XCTAssertEqual(h.lock.withLock { h.timers.count }, 1)
        let fire = h.lock.withLock { h.timers.removeFirst() }
        fire()
        await c.idle()
        XCTAssertEqual(h.runs, 1)
        XCTAssertEqual(h.lock.withLock { h.timers.count }, 0)
    }

    func testRequestDuringRunSchedulesAnotherAtTheEnd() async {
        let h = Harness()
        let gate = AsyncGate()
        let c = Coalesced(delayMs: 500, setTimer: { fn, _ in h.lock.withLock { h.timers.append(fn) } }) {
            h.lock.withLock { h.runs += 1 }
            await gate.wait()
        }
        await c.request()
        let fire = h.lock.withLock { h.timers.removeFirst() }
        fire()
        await c.started()
        await c.request(); await c.request()
        XCTAssertEqual(h.lock.withLock { h.timers.count }, 0)
        await gate.open()
        await c.idle()
        XCTAssertEqual(h.lock.withLock { h.timers.count }, 1)
        let again = h.lock.withLock { h.timers.removeFirst() }
        again()
        await c.idle()
        XCTAssertEqual(h.runs, 2)
    }

    func testErrorGoesToOnErrorAndDoesNotBlock() async {
        let h = Harness()
        let errors = CallCounter()
        let c = Coalesced(delayMs: 10, setTimer: { fn, _ in h.lock.withLock { h.timers.append(fn) } },
                          onError: { _ in errors.add() }) { throw DownloadError(kind: .error, message: "x") }
        await c.request()
        let fire = h.lock.withLock { h.timers.removeFirst() }
        fire()
        await c.idle()
        XCTAssertEqual(errors.value, 1)
        await c.request()
        XCTAssertEqual(h.lock.withLock { h.timers.count }, 1)
    }
}

final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        for w in waiters { w.resume() }
        waiters = []
    }
}

/// SF `src/core/downloads/view.test.ts`.
final class DownloadViewTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")

    func testTrackActions() {
        XCTAssertEqual(DownloadView.trackActions(status: nil), [.download])
        for s in [DownloadStatus.queued, .downloading, .done] { XCTAssertEqual(DownloadView.trackActions(status: s), [.remove]) }
        XCTAssertEqual(DownloadView.trackActions(status: .failed), [.retry, .remove])
    }
    func testCollectionState() {
        XCTAssertEqual(DownloadView.collectionState(downloaded: false, [.done, .done]), .none)
        XCTAssertEqual(DownloadView.collectionState(downloaded: true, [.done, .downloading, .queued, .failed]), .downloading(done: 1, total: 4))
        XCTAssertEqual(DownloadView.collectionState(downloaded: true, [.done, nil]), .downloading(done: 1, total: 2))
        XCTAssertEqual(DownloadView.collectionState(downloaded: true, [.done, .done]), .done(total: 2))
        XCTAssertEqual(DownloadView.collectionState(downloaded: true, []), .done(total: 0))
        XCTAssertEqual(DownloadView.collectionState(downloaded: true, [.done, .failed, .failed]), .incomplete(done: 1, total: 3, failed: 2))
    }
    func testLabelsItalian() {
        let d = CollectionDownloadState.downloading(done: 18, total: 42)
        let running = DownloadPause(reason: nil)
        XCTAssertEqual(DownloadView.label(d, running, it), "Download in corso · 18 di 42")
        XCTAssertEqual(DownloadView.label(.done(total: 42), running, it), "Scaricato")
        XCTAssertNil(DownloadView.label(.none, running, it))
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: .space, missingBytes: 119_600_000), it), "In pausa · spazio insufficiente (servono altri 120 MB)")
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: .space, missingBytes: 1_240_000_000), it), "In pausa · spazio insufficiente (servono altri 1,2 GB)")
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: .space), it), "In pausa · spazio insufficiente")
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: .network), it), "In attesa della rete")
        XCTAssertEqual(DownloadView.label(.done(total: 3), DownloadPause(reason: .network), it), "Scaricato")
        XCTAssertEqual(DownloadView.label(.incomplete(done: 40, total: 42, failed: 2), running, it), "Scaricati 40 di 42 · 2 non riusciti")
        XCTAssertEqual(DownloadView.label(.incomplete(done: 41, total: 42, failed: 1), running, it), "Scaricati 41 di 42 · 1 non riuscito")
    }
    func testA11yLabelsItalian() {
        let d = CollectionDownloadState.downloading(done: 18, total: 42)
        XCTAssertEqual(DownloadView.a11yLabel(.none, DownloadPause(reason: nil), it), "Scarica")
        XCTAssertEqual(DownloadView.a11yLabel(.done(total: 3), DownloadPause(reason: .network), it), "Scaricato")
        XCTAssertEqual(DownloadView.a11yLabel(d, DownloadPause(reason: nil), it), "Download in corso, 18 di 42 brani")
        XCTAssertEqual(DownloadView.a11yLabel(.incomplete(done: 41, total: 42, failed: 1), DownloadPause(reason: nil), it), "Scaricati 41 di 42 brani, 1 non riuscito")
        XCTAssertEqual(DownloadView.a11yLabel(.incomplete(done: 40, total: 42, failed: 2), DownloadPause(reason: nil), it), "Scaricati 40 di 42 brani, 2 non riusciti")
        XCTAssertEqual(DownloadView.a11yLabel(d, DownloadPause(reason: .space, missingBytes: 1_240_000_000), it), "In pausa, spazio insufficiente, servono altri 1,2 GB. 18 di 42 brani scaricati")
        XCTAssertEqual(DownloadView.a11yLabel(d, DownloadPause(reason: .space), it), "In pausa, spazio insufficiente. 18 di 42 brani scaricati")
        XCTAssertEqual(DownloadView.a11yLabel(d, DownloadPause(reason: .network), it), "In attesa della rete. 18 di 42 brani scaricati")
    }
    func testUtilities() {
        XCTAssertEqual(DownloadView.fraction(done: 18, total: 42), 18.0 / 42, accuracy: 1e-9)
        XCTAssertEqual(DownloadView.fraction(done: 1, total: 4, partial: 0.5), 0.375, accuracy: 1e-9)
        XCTAssertEqual(DownloadView.fraction(done: 0, total: 0), 1)
        XCTAssertEqual(DownloadView.fraction(done: 5, total: 4), 1)
        XCTAssertEqual(DownloadView.uniqueTrackIds(["b", "a", "b"].map { Track(id: $0, title: $0, artists: [], durationSec: 0) }), ["b", "a"])
    }
    func testButtonShape() {
        XCTAssertEqual(DownloadView.buttonShape(.none), .arrow)
        XCTAssertEqual(DownloadView.buttonShape(.downloading(done: 0, total: 1)), .ring)
        XCTAssertEqual(DownloadView.buttonShape(.incomplete(done: 0, total: 1, failed: 1)), .ring)
        XCTAssertEqual(DownloadView.buttonShape(.done(total: 1)), .filled)
    }
    func testEnglish() {
        let d = CollectionDownloadState.downloading(done: 18, total: 42)
        let inc = CollectionDownloadState.incomplete(done: 40, total: 42, failed: 2)
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: nil), en), "Downloading · 18 of 42")
        XCTAssertEqual(DownloadView.label(.done(total: 42), DownloadPause(reason: nil), en), "Downloaded")
        XCTAssertEqual(DownloadView.label(d, DownloadPause(reason: .space, missingBytes: 1_240_000_000), en), "Paused · Not enough storage (1.2 GB more needed)")
        XCTAssertEqual(DownloadView.label(inc, DownloadPause(reason: nil), en), "40 of 42 downloaded · 2 failed")
        let italian = try! NSRegularExpression(pattern: "brani|Scaricat|pausa|rete|riusciti|servono")
        for s in [d, inc, .done(total: 3), .none] {
            for p in [DownloadPause(reason: nil), DownloadPause(reason: .space, missingBytes: 1_240_000_000), DownloadPause(reason: .space), DownloadPause(reason: .network)] {
                for text in [DownloadView.label(s, p, en) ?? "", DownloadView.a11yLabel(s, p, en)] {
                    XCTAssertNil(italian.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
                }
            }
        }
        XCTAssertEqual(DownloadView.a11yLabel(d, DownloadPause(reason: nil), en), "Downloading, 18 of 42 songs")
    }
    func testFormatStorage() {
        XCTAssertEqual(StorageLabels.format(0, it), "0 MB")
        XCTAssertEqual(StorageLabels.format(-3, it), "0 MB")
        XCTAssertEqual(StorageLabels.format(1, it), "0,1 MB")
        XCTAssertEqual(StorageLabels.format(3_500_000, it), "3,5 MB")
        XCTAssertEqual(StorageLabels.format(3_500_000, en), "3.5 MB")
        XCTAssertEqual(StorageLabels.format(245_000_000, it), "245 MB")
        XCTAssertEqual(StorageLabels.format(1_240_000_000, it), "1,2 GB")
        XCTAssertEqual(StorageLabels.format(128_000_000_000, it), "128 GB")
    }
}

/// SF `src/core/downloads/offlineExtras.test.ts`.
final class OfflineExtrasTests: XCTestCase {
    let album = "https://lh3.googleusercontent.com/album-cover"
    let other = "https://lh3.googleusercontent.com/other-cover"
    func track(_ id: String, _ art: String? = nil) -> Track { Track(id: id, title: id, artists: ["A"], durationSec: 200, artworkUrl: art) }

    func testOneArtworkPerImageAt1200() {
        let plan = OfflineExtras.planArtwork(tracks: [track("a", "\(album)=w120-h120-l90-rj"), track("b", "\(album)=w544-h544-l90-rj"), track("c")], files: [])
        XCTAssertEqual(plan.download, [ArtworkDownload(url: "\(album)=w1200-h1200-l90-rj", fileName: ArtworkSize.fileName(album))])
        XCTAssertEqual(plan.remove, [])
    }
    func testKeepsPresentRemovesStaleAndTmp() {
        let kept = ArtworkSize.fileName("\(album)=w120-h120")
        let stale = ArtworkSize.fileName("\(other)=w120-h120")
        let plan = OfflineExtras.planArtwork(tracks: [track("a", "\(album)=w120-h120")], files: [kept, stale, "\(kept).tmp", "nota.txt"])
        XCTAssertEqual(plan.download, [])
        XCTAssertEqual(plan.remove, [stale, "\(kept).tmp"])
    }

    final class Fake: @unchecked Sendable {
        let lock = NSLock()
        var tracks: [Track]
        var files: Set<String>
        var log: [String] = []
        var online = true
        var failArtworkOffline = false
        var lyricsResult: (Track) -> OfflineLyricsResult = { _ in .ready }
        init(tracks: [Track], files: [String] = []) { self.tracks = tracks; self.files = Set(files) }
        var deps: OfflineExtrasDeps {
            OfflineExtrasDeps(
                doneTracks: { self.lock.withLock { self.tracks } },
                listArtwork: { self.lock.withLock { Array(self.files) } },
                downloadArtwork: { _, name in
                    try self.lock.withLock {
                        self.log.append("art \(name)")
                        if !self.online { throw DownloadError(kind: .interrupted, message: "offline") }
                        self.files.insert(name)
                    }
                },
                removeArtwork: { name in self.lock.withLock { self.log.append("rm \(name)"); self.files.remove(name) } },
                cacheLyrics: { t in self.lock.withLock { self.log.append("lyrics \(t.id)"); return self.online ? .ready : .error } })
        }
    }

    func testDownloadsMissingArtworkAndCachesLyricsOnce() async {
        let f = Fake(tracks: [track("a", "\(album)=w60-h60"), track("b", "\(other)=w60-h60")])
        let extras = OfflineExtras(deps: f.deps)
        await extras.sync()
        XCTAssertEqual(f.log, ["art \(ArtworkSize.fileName(album))", "art \(ArtworkSize.fileName(other))", "lyrics a", "lyrics b"])
        f.log = []
        await extras.sync()
        XCTAssertEqual(f.log, [])
    }
    func testOfflineStopsAtFirstErrorAndRetriesLater() async {
        let f = Fake(tracks: [track("a", "\(album)=w60"), track("b", "\(other)=w60")])
        f.online = false
        let extras = OfflineExtras(deps: f.deps)
        await extras.sync()
        XCTAssertEqual(f.log, ["art \(ArtworkSize.fileName(album))", "lyrics a"])
        f.online = true
        f.log = []
        await extras.sync()
        XCTAssertEqual(f.log, ["art \(ArtworkSize.fileName(album))", "art \(ArtworkSize.fileName(other))", "lyrics a", "lyrics b"])
    }
    func testRemovedTrackLetsItsArtworkGo() async {
        let f = Fake(tracks: [track("a", "\(album)=w60"), track("b", "\(other)=w60")])
        let extras = OfflineExtras(deps: f.deps)
        await extras.sync()
        f.tracks.removeLast()
        await extras.sync()
        XCTAssertEqual(f.files, [ArtworkSize.fileName(album)])
    }
}

final class StreamReasonClassificationTests: XCTestCase {
    // SF queue.ts:192 — StreamUnavailableError: network/timeout → interrupted, anything else → error
    func testStreamReasonsNetworkAndTimeoutAreInterrupted() {
        XCTAssertEqual(DownloadScheduler.failureKind(streamReason: "network"), .interrupted)
        XCTAssertEqual(DownloadScheduler.failureKind(streamReason: "timeout"), .interrupted)
        XCTAssertEqual(DownloadScheduler.failureKind(streamReason: "blocked"), .error)
        XCTAssertEqual(DownloadScheduler.failureKind(streamReason: "unplayable"), .error)
        XCTAssertEqual(DownloadScheduler.failureKind(streamReason: "anything"), .error)
    }
}
