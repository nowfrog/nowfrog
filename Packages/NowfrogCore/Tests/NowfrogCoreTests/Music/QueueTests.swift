import XCTest
@testable import NowfrogCore

// Ported from SF/src/core/player/queue.test.ts
private func mk(_ id: String) -> Track { Track(id: id, title: id, artists: ["a"], durationSec: 100) }
private let t1 = mk("t1"), t2 = mk("t2"), t3 = mk("t3"), t4 = mk("t4"), t5 = mk("t5")
private let tracks = [t1, t2, t3, t4, t5]
private let x = mk("x"), y = mk("y")
private let ctx = PlayContext(type: .album, id: "al", title: "Album")
private func seeded(_ seed: UInt64 = 7) -> () -> Double {
    var s = seed
    return { s = (s &* 1664525 &+ 1013904223) % 4294967296; return Double(s) / 4294967296 }
}
private func ids(_ ts: [Track]) -> [String] { ts.map(\.id) }
private func withRepeat(_ q: PlayQueue, _ r: RepeatMode) -> PlayQueue { var q = q; q.repeatMode = r; return q }
private func roundTrip(_ q: PlayQueue) -> PlayQueue { try! JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q)) }

final class QueueTests: XCTestCase {
    func testStartsAtChosen() {
        let q = PlayQueue.start(tracks, at: 2, context: ctx)
        XCTAssertEqual(q.current, t3); XCTAssertEqual(q.index, 2); XCTAssertEqual(q.context, ctx)
    }
    func testAdvanceFollowsContextAndEnds() {
        var q = PlayQueue.start(tracks, at: 3, context: ctx)
        q = q.advance(.ended); XCTAssertEqual(q.current, t5)
        q = q.advance(.ended); XCTAssertNil(q.current); XCTAssertEqual(q.upcoming, [])
    }
    func testRepeatAll() {
        let q = withRepeat(.start(tracks, at: 4, context: ctx), .all)
        XCTAssertEqual(q.advance(.ended).current, t1); XCTAssertEqual(q.upcoming, [])
    }
    func testRepeatOneOnlyOnEnded() {
        let q = withRepeat(.start(tracks, at: 2, context: ctx), .one)
        XCTAssertEqual(q.advance(.ended).current, t3); XCTAssertEqual(q.advance(.skip).current, t4)
    }
    func testUpNextFirstThenContext() {
        var q = PlayQueue.start(tracks, at: 1, context: ctx).addToQueue([x]).playNext([y])
        var seq: [String] = []
        for _ in 0..<3 { q = q.advance(.ended); seq.append(q.current!.id) }
        XCTAssertEqual(seq, ["y", "x", "t3"])
    }
    func testGoBack() {
        let q = PlayQueue.start(tracks, at: 2, context: ctx)
        XCTAssertEqual(q.goBack(positionSec: 2).queue.current, t2)
        XCTAssertFalse(q.goBack(positionSec: 2).restart)
        let r = q.goBack(positionSec: 10)
        XCTAssertTrue(r.restart); XCTAssertEqual(r.queue.current, t3)
        let first = PlayQueue.start(tracks, at: 0, context: ctx).goBack(positionSec: 1)
        XCTAssertTrue(first.restart); XCTAssertEqual(first.queue.current, t1)
    }
    func testGoBackFromUpNext() {
        let q = PlayQueue.start(tracks, at: 1, context: ctx).playNext([y]).advance(.skip)
        XCTAssertEqual(q.current, y)
        let r = q.goBack(positionSec: 1)
        XCTAssertEqual(r.queue.current, t2)
        XCTAssertEqual(ids(r.queue.upcoming), ["y", "t3", "t4", "t5"])
    }
    func testShuffleKeepsCurrentAndAll() {
        let q = PlayQueue.start(tracks, at: 2, context: ctx, shuffle: true, random: seeded())
        XCTAssertEqual(q.original[q.order[q.index]], q.current); XCTAssertEqual(q.current, t3)
        XCTAssertEqual(q.order.sorted(), [0, 1, 2, 3, 4])
        let q2 = PlayQueue.start(tracks, at: 2, context: ctx).setShuffle(true, random: seeded(3))
        XCTAssertEqual(q2.original[q2.order[q2.index]], q2.current); XCTAssertEqual(q2.order.sorted(), [0, 1, 2, 3, 4])
    }
    func testUnshuffleRestoresFromCurrent() {
        var q = PlayQueue.start(tracks, at: 1, context: ctx, shuffle: true, random: seeded(5)).advance(.ended)
        let cur = q.current!
        q = q.setShuffle(false)
        let pos = tracks.firstIndex(of: cur)!
        XCTAssertEqual(q.upcoming, Array(tracks[(pos + 1)...])); XCTAssertEqual(q.current, cur)
    }
    func testPeekNextMatchesAdvance() {
        for r in [RepeatMode.off, .all, .one] { for at in [0, 4] { for full in [false, true] {
            var q = withRepeat(.start(tracks, at: at, context: ctx), r)
            if full { q = q.playNext([y]).addToQueue([x]) }
            XCTAssertEqual(q.peekNext, q.advance(.ended).current)
        } } }
    }
    func testRemoveAndMoveUpcoming() {
        var q = PlayQueue.start(tracks, at: 1, context: ctx).addToQueue([x]).playNext([y])
        q.order = [0, 1, 2, 3]; q.original = Array(q.original.prefix(4)); q.autoplay = Array(q.autoplay.prefix(4))
        XCTAssertEqual(ids(q.upcoming), ["y", "x", "t3", "t4"])
        let r = q.removeUpcoming(1)
        XCTAssertEqual(ids(r.upcoming), ["y", "t3", "t4"])
        XCTAssertEqual(ids(r.moveUpcoming(from: 2, to: 1).upcoming), ["y", "t4", "t3"])
    }
    func testMoveUpcomingAcrossZones() {
        let q = PlayQueue.start(tracks, at: 1, context: ctx).playNext([y]).addToQueue([x])
        let snap = q
        XCTAssertEqual(ids(q.moveUpcoming(from: 0, to: 1).upcoming), ["x", "y", "t3", "t4", "t5"])
        let into = q.moveUpcoming(from: 3, to: 0)
        XCTAssertEqual(ids(into.upNext), ["t4", "y", "x"]); XCTAssertEqual(ids(into.upcoming), ["t4", "y", "x", "t3", "t5"])
        let out = q.moveUpcoming(from: 0, to: 3)
        XCTAssertEqual(ids(out.upNext), ["x"]); XCTAssertEqual(ids(out.upcoming), ["x", "t3", "t4", "y", "t5"])
        XCTAssertEqual(q, snap)
    }
    func testCycleRepeat() {
        var q = PlayQueue.empty
        q = q.cycleRepeat(); XCTAssertEqual(q.repeatMode, .all)
        q = q.cycleRepeat(); XCTAssertEqual(q.repeatMode, .one)
        XCTAssertEqual(q.cycleRepeat().repeatMode, .off)
    }
    func testRepeatAllConsumesUpNextOnce() {
        var q = withRepeat(.start(tracks, at: 4, context: ctx), .all).addToQueue([x])
        var seq: [String] = []
        for _ in 0..<3 { q = q.advance(.ended); seq.append(q.current!.id) }
        XCTAssertEqual(seq, ["x", "t1", "t2"])
    }
    func testResumeAfterUpNextAndJSON() {
        let q = PlayQueue.start(tracks, at: 2, context: ctx).addToQueue([x]).advance(.skip)
        XCTAssertEqual(q.current, x); XCTAssertEqual(roundTrip(q), q)
        XCTAssertEqual(q.advance(.ended).current, t4)
    }
    func testJSONShuffleOffKeepsCurrent() {
        let q = PlayQueue.start(tracks, at: 1, context: ctx, shuffle: true, random: seeded(9)).advance(.ended)
        let r = roundTrip(q).setShuffle(false)
        XCTAssertEqual(r.current, q.current); XCTAssertEqual(r.original[r.order[r.index]], q.current)
        let pos = ids(tracks).firstIndex(of: q.current!.id)!
        XCTAssertEqual(ids(r.upcoming), ids(Array(tracks[(pos + 1)...])))
    }
    func testJSONRemoveThenUnshuffle() {
        var q = roundTrip(.start(tracks, at: 0, context: ctx, shuffle: true, random: seeded(4)))
        let removed = q.upcoming[1]
        q = q.removeUpcoming(1).setShuffle(false)
        XCTAssertFalse(ids(q.upcoming).contains(removed.id)); XCTAssertEqual(q.upcoming.count, 3)
    }
    func testDuplicates() {
        let a = mk("a"), b = mk("b"), c = mk("c")
        let dup = [a, b, a, c]
        let q = roundTrip(PlayQueue.start(dup, at: 2, context: ctx).setShuffle(true, random: seeded(2)).setShuffle(false))
        XCTAssertEqual(q.index, 2); XCTAssertEqual(ids(q.upcoming), ["c"])
        XCTAssertEqual(ids(PlayQueue.start(dup, at: 0, context: ctx).removeUpcoming(0).upcoming), ["a", "c"])
        let q3 = PlayQueue.start(dup, at: 1, context: ctx).removeUpcoming(0)
        XCTAssertEqual(ids(q3.original), ["a", "b", "c"])
        XCTAssertEqual(ids(q3.setShuffle(true, random: seeded(1)).setShuffle(false).upcoming), ["c"])
    }
    func testGoBackFromUpNextWithoutContextRestarts() {
        let q = PlayQueue.start([], at: 0, context: ctx).addToQueue([x]).advance(.skip)
        XCTAssertEqual(q.current, x)
        let r = q.goBack(positionSec: 1)
        XCTAssertTrue(r.restart); XCTAssertEqual(r.queue.current, x)
    }
    func testStartIndexClamped() {
        XCTAssertEqual(PlayQueue.start([t1, t2, t3], at: 99, context: ctx).current, t3)
        XCTAssertEqual(PlayQueue.start([t1, t2, t3], at: -4, context: ctx).current, t1)
    }
}

final class QueueAutoplayTests: XCTestCase {
    private func ap(_ q: PlayQueue, _ ts: [Track]) -> PlayQueue { q.appendToContext(ts, autoplay: true) }

    func testAppendEvenWithShuffle() {
        let q = ap(.start([t1, t2, t3], at: 0, context: ctx, shuffle: true, random: seeded()), [t4, t5])
        XCTAssertEqual(Array(q.order.suffix(2)), [3, 4]); XCTAssertEqual(q.autoplay, [false, false, false, true, true]); XCTAssertEqual(q.current, t1)
    }
    func testAppendAfterEnd() {
        var q = PlayQueue.start([t1, t2], at: 1, context: ctx).advance(.ended)
        XCTAssertNil(q.current)
        q = ap(q, [t3, t4]); XCTAssertNil(q.current); XCTAssertEqual(q.remainingInContext, 0)
        XCTAssertEqual(q.advance(.ended).current, t3)
    }
    func testShuffleKeepsAutoplayLast() {
        let on = ap(.start([t1, t2, t3], at: 0, context: ctx), [t4, t5]).setShuffle(true, random: seeded())
        XCTAssertEqual(on.order[0], 0); XCTAssertEqual(Array(on.order.suffix(2)), [3, 4]); XCTAssertEqual(on.order[1...2].sorted(), [1, 2])
        let off = on.setShuffle(false)
        XCTAssertEqual(off.order, [0, 1, 2, 3, 4]); XCTAssertEqual(off.autoplay, [false, false, false, true, true])
    }
    func testFlagsStayAligned() {
        let base = ap(.start([t1, t2, t3], at: 0, context: ctx), [t4, t5])
        let r = base.removeUpcoming(2)
        XCTAssertEqual(r.autoplay, [false, false, false, true])
        let m = base.moveUpcoming(from: 2, to: 0)
        XCTAssertEqual(ids(m.upcoming), ["t4", "t2", "t3", "t5"])
        XCTAssertEqual(ids(m.original), ["t1", "t4", "t2", "t3", "t5"]); XCTAssertEqual(m.autoplay, [false, true, false, false, true])
    }
    func testTrimGeneratedRadio() {
        var q = PlayQueue.start(tracks, at: 0, context: PlayContext(type: .radio, title: "Radio")); q.upNext = [x]
        q = q.trimGenerated()
        XCTAssertEqual(ids(q.upcoming), ["x", "t2"]); XCTAssertEqual(q.original.count, 2); XCTAssertEqual(q.autoplay.count, 2)
    }
    func testTrimGeneratedPlaylist() {
        let q = ap(.start([t1, t2, t3], at: 0, context: ctx), [t4, t5]).trimGenerated()
        XCTAssertEqual(ids(q.upcoming), ["t2", "t3"]); XCTAssertEqual(q.autoplay, [false, false, false])
        let q2 = ap(.start([t1], at: 0, context: ctx), [t4, t5]).trimGenerated()
        XCTAssertEqual(ids(q2.upcoming), ["t4"]); XCTAssertEqual(q2.autoplay, [false, true])
    }
    func testDropAutoplay() {
        let q = ap(.start([t1], at: 0, context: ctx), [t4, t5, x]).advance(.ended).addToQueue([y])
        let d = q.dropAutoplay()
        XCTAssertEqual(d.current?.id, "t4"); XCTAssertEqual(ids(d.original), ["t1", "t4"]); XCTAssertEqual(d.autoplay, [false, true])
        XCTAssertEqual(d.playContext, PlayContext(type: .autoplay, title: "Autoplay")); XCTAssertEqual(ids(d.upcoming), ["y"])
        let afterY = d.advance(.ended)
        XCTAssertEqual(afterY.current?.id, "y"); XCTAssertNil(afterY.advance(.ended).current)
    }
    func testDropAutoplayKeepsContext() {
        let d = ap(.start([t1, t2, t3], at: 0, context: ctx), [t4, t5]).dropAutoplay()
        XCTAssertEqual(ids(d.upcoming), ["t2", "t3"]); XCTAssertEqual(d.autoplay, [false, false, false])
        let radio = PlayQueue.start([t1, t2, t3], at: 0, context: PlayContext(type: .radio, title: "Radio"))
        XCTAssertEqual(radio.dropAutoplay(), radio)
    }
    func testPlayContextOf() {
        var q = ap(.start([t1], at: 0, context: ctx), [t4])
        XCTAssertEqual(q.playContext, ctx)
        q = q.advance(.ended); XCTAssertEqual(q.playContext, PlayContext(type: .autoplay, title: "Autoplay"))
        XCTAssertEqual(PlayQueue.start([t1], at: 0, context: ctx).addToQueue([x]).advance(.skip).playContext, ctx)
    }
    func testIsGenerated() {
        XCTAssertFalse(PlayQueue.empty.isGeneratedPlayback)
        XCTAssertFalse(PlayQueue.start([t1, t2], at: 0, context: ctx).isGeneratedPlayback)
        XCTAssertTrue(PlayQueue.start([t1, t2], at: 0, context: PlayContext(type: .radio, title: "Radio")).isGeneratedPlayback)
        let q = ap(.start([t1], at: 0, context: ctx), [t4])
        XCTAssertFalse(q.isGeneratedPlayback); XCTAssertTrue(q.advance(.ended).isGeneratedPlayback)
    }
    func testBlocks() {
        var q = PlayQueue.start(tracks, at: 0, context: ctx); q.upNext = [x]
        XCTAssertEqual(ids(q.playNext([t1, t2]).upNext), ["t1", "t2", "x"])
        XCTAssertEqual(ids(q.addToQueue([t1, t2]).upNext), ["x", "t1", "t2"])
    }
}

final class TrimPlayedTests: XCTestCase {
    let radio = PlayContext(type: .radio, id: "track:x0", title: "Radio · x0")
    let many = (0..<260).map { mk("x\($0)") }

    func testTrimsOldPlayed() {
        var q = PlayQueue.start(many, at: 250, context: radio).addToQueue([y])
        q.autoplay = many.indices.map { $0 >= 255 }
        let tr = q.trimPlayed(keep: 200)
        XCTAssertEqual(tr.original.count, 210); XCTAssertEqual(tr.original[0].id, "x50")
        XCTAssertEqual(tr.autoplay, Array(q.autoplay[50...])); XCTAssertEqual(tr.index, 200)
        XCTAssertEqual(tr.current?.id, "x250"); XCTAssertEqual(tr.original[tr.order[tr.index]].id, "x250")
        XCTAssertEqual(ids(tr.upcoming), ids(q.upcoming))
        XCTAssertEqual(tr.advance(.ended).advance(.ended).current?.id, "x251")
        XCTAssertEqual(tr.remainingInContext, q.remainingInContext)
    }
    func testWithinLimitUnchanged() {
        let q = PlayQueue.start(many, at: 150, context: radio)
        XCTAssertEqual(q.trimPlayed(keep: 200), q)
    }
    func testShuffleTrimsFirstPlayed() {
        var at = PlayQueue.start(many, at: 0, context: radio, shuffle: true, random: seeded(3))
        at.index = 230; at.current = at.original[at.order[230]]
        let tr = at.trimPlayed(keep: 200)
        XCTAssertEqual(tr.original.count, 230); XCTAssertEqual(tr.index, 200)
        XCTAssertEqual(tr.original[tr.order[200]].id, at.current!.id)
        XCTAssertEqual(tr.order.map { tr.original[$0].id }, at.order[30...].map { at.original[$0].id })
    }
}

final class ListenTests: XCTestCase {
    func testCountsAfter30() { XCTAssertFalse(Listen.isCounted(listenedSec: 29, durationSec: 200)); XCTAssertTrue(Listen.isCounted(listenedSec: 30, durationSec: 200)) }
    func testShortTrackHalf() { XCTAssertFalse(Listen.isCounted(listenedSec: 19, durationSec: 40)); XCTAssertTrue(Listen.isCounted(listenedSec: 20, durationSec: 40)) }
    func testUnknownDuration() { XCTAssertFalse(Listen.isCounted(listenedSec: 29, durationSec: 0)); XCTAssertTrue(Listen.isCounted(listenedSec: 30, durationSec: 0)) }
    func testIsSkip() {
        XCTAssertTrue(Listen.isSkip(listenedSec: 10, durationSec: 200, reason: .skip))
        XCTAssertFalse(Listen.isSkip(listenedSec: 10, durationSec: 200, reason: .ended))
        XCTAssertFalse(Listen.isSkip(listenedSec: 45, durationSec: 200, reason: .skip))
    }
}
