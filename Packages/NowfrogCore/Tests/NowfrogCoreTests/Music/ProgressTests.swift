import XCTest
@testable import NowfrogCore

// Pure parts of SF/src/core/player/progress.test.ts (localised titles are ported with the UI, Task 9).
private func mk(_ id: String) -> Track { Track(id: id, title: id, artists: ["a"], durationSec: 100) }
private let album = PlayContext(type: .album, id: "al", title: "Album")

final class ProgressTests: XCTestCase {
    func testFormatClock() {
        XCTAssertEqual(PlayerProgress.formatClock(0), "0:00"); XCTAssertEqual(PlayerProgress.formatClock(5.9), "0:05")
        XCTAssertEqual(PlayerProgress.formatClock(72), "1:12"); XCTAssertEqual(PlayerProgress.formatClock(3725), "1:02:05")
        XCTAssertEqual(PlayerProgress.formatClock(-4), "0:00"); XCTAssertEqual(PlayerProgress.formatClock(.nan), "0:00")
    }
    func testFormatRemaining() {
        XCTAssertEqual(PlayerProgress.formatRemaining(72, 190), "−1:58"); XCTAssertEqual(PlayerProgress.formatRemaining(0, 190), "−3:10")
        XCTAssertEqual(PlayerProgress.formatRemaining(190, 190), "−0:00"); XCTAssertEqual(PlayerProgress.formatRemaining(72.4, 190), "−1:58")
        XCTAssertEqual(PlayerProgress.formatRemaining(10.5, 200.5), "−3:11"); XCTAssertEqual(PlayerProgress.formatRemaining(30, 0), "--:--")
        XCTAssertEqual(PlayerProgress.formatRemaining(30, .nan), "--:--"); XCTAssertEqual(PlayerProgress.formatRemaining(500, 190), "−0:00")
        XCTAssertEqual(PlayerProgress.formatRemaining(.nan, 190), "−3:10")
    }
    func testMoveTarget() {
        XCTAssertEqual(PlayerProgress.moveTarget(from: 0, destination: 3), 2); XCTAssertEqual(PlayerProgress.moveTarget(from: 1, destination: 4), 3)
        XCTAssertEqual(PlayerProgress.moveTarget(from: 3, destination: 1), 1); XCTAssertEqual(PlayerProgress.moveTarget(from: 2, destination: 0), 0)
    }
    func testUpcomingKeysDistinctForDuplicates() {
        XCTAssertEqual(PlayerProgress.upcomingKeys([mk("a"), mk("b"), mk("a")]), ["a#0", "b#0", "a#1"])
    }
    func testQueueSections() {
        let q = PlayQueue.start(["t0", "a", "b"].map(mk), at: 0, context: album)
            .appendToContext(["s1", "s2"].map(mk), autoplay: true).addToQueue([mk("u")])
        let s = PlayerProgress.queueSections(q)
        XCTAssertEqual(s.next.map { "\($0.track.id)\($0.index)" }, ["u0", "a1", "b2"])
        XCTAssertEqual(s.autoplay.map { "\($0.track.id)\($0.index)" }, ["s13", "s24"])
        XCTAssertEqual((s.next + s.autoplay).map(\.key), PlayerProgress.upcomingKeys(q.upcoming))
    }
    func testSectionsDuringAutoplay() {
        var q = PlayQueue.start([mk("t0")], at: 0, context: album).appendToContext(["s1", "s2"].map(mk), autoplay: true)
        q.index = 1; q.current = q.original[1]
        let s = PlayerProgress.queueSections(q)
        XCTAssertEqual(s.next, []); XCTAssertEqual(s.autoplay.map { "\($0.track.id)\($0.index)" }, ["s20"])
    }
    func testSectionMove() {
        XCTAssertNil(PlayerProgress.sectionMove([], from: 0, destination: 1))
        let q = PlayQueue.start(["t0", "a", "b", "c"].map(mk), at: 0, context: album).addToQueue([mk("u")])
        let next = PlayerProgress.queueSections(q).next
        let m = PlayerProgress.sectionMove(next, from: 1, destination: 4)!
        XCTAssertEqual(m.from, 1); XCTAssertEqual(m.to, 3)
    }
}
