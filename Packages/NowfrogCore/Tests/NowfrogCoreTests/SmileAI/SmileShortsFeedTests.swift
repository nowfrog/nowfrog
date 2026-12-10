import XCTest
@testable import NowfrogCore

final class SmileShortsFeedTests: XCTestCase {
    func shorts(_ names: [String]) -> [SmileMedia] {
        names.enumerated().map { i, n in smileItem(n, folder: .tiky, day: 100 - i) }
    }

    func testOpenPutsFreshUploadsFirst() {
        var rng = SmileSeededGenerator(seed: 1)
        var feed = SmileShortsFeed()
        feed.open(shorts(["a.mp4", "b.mp4", "c.mp4", "d.mp4"]), fresh: ["tiky/c.mp4"], using: &rng)
        XCTAssertEqual(feed.order.first, "tiky/c.mp4")
        XCTAssertEqual(feed.current, "tiky/c.mp4")
        XCTAssertEqual(Set(feed.order), ["tiky/a.mp4", "tiky/b.mp4", "tiky/c.mp4", "tiky/d.mp4"])
    }

    /// The bug: after an upload in this session every Shuffle put the upload first again and showed it, so the
    /// button looked dead until the app was restarted (the session's upload list only empties on restart).
    func testShuffleAfterAnUploadReallyShuffles() {
        var rng = SmileSeededGenerator(seed: 2)
        var feed = SmileShortsFeed()
        let all = shorts((1...8).map { "s\($0).mp4" })
        feed.open(Array(all.dropFirst()), fresh: [], using: &rng)
        // The upload is staged: it arrives in the list and in the session's fresh list.
        feed.reconcile(all, fresh: ["tiky/s1.mp4"], using: &rng)
        XCTAssertEqual(feed.current, "tiky/s1.mp4", "a new upload is shown right away")
        var firsts = Set<String>()
        var previous = feed.current
        for _ in 0..<12 {
            feed.shuffle(all, using: &rng)
            XCTAssertNotEqual(feed.current, previous, "every Shuffle shows another video")
            XCTAssertEqual(Set(feed.order), Set(all.map(\.key)))
            previous = feed.current
            firsts.insert(feed.current ?? "")
            // The list is re-published (sync, other edits): the upload must not be pinned again.
            feed.reconcile(all, fresh: ["tiky/s1.mp4"], using: &rng)
            XCTAssertEqual(feed.current, previous, "a refresh of the same list keeps the video on screen")
        }
        XCTAssertGreaterThan(firsts.count, 3, "shuffle spreads over the whole list")
    }

    func testUploadSeenBeforeTheFreshListStillJumps() {
        var rng = SmileSeededGenerator(seed: 3)
        var feed = SmileShortsFeed()
        let old = shorts(["a.mp4", "b.mp4"])
        feed.open(old, fresh: [], using: &rng)
        let all = shorts(["new.mp4", "a.mp4", "b.mp4"])
        feed.reconcile(all, fresh: [], using: &rng)
        XCTAssertTrue(feed.order.contains("tiky/new.mp4"), "items that arrive are added to the feed")
        feed.reconcile(all, fresh: ["tiky/new.mp4"], using: &rng)
        XCTAssertEqual(feed.current, "tiky/new.mp4")
        XCTAssertEqual(feed.order.filter { $0 == "tiky/new.mp4" }.count, 1)
    }

    func testFreshListBeforeTheUploadArrivesStillJumps() {
        var rng = SmileSeededGenerator(seed: 4)
        var feed = SmileShortsFeed()
        let old = shorts(["a.mp4", "b.mp4"])
        feed.open(old, fresh: [], using: &rng)
        feed.reconcile(old, fresh: ["tiky/new.mp4"], using: &rng)
        XCTAssertFalse(feed.order.contains("tiky/new.mp4"))
        feed.reconcile(shorts(["new.mp4", "a.mp4", "b.mp4"]), fresh: ["tiky/new.mp4"], using: &rng)
        XCTAssertEqual(feed.current, "tiky/new.mp4")
    }

    func testRenameOnUploadKeepsTheSlotAndTheVideoOnScreen() {
        var rng = SmileSeededGenerator(seed: 5)
        var feed = SmileShortsFeed()
        feed.open(shorts(["a.mp4", "b.mp4", "c.mp4"]), fresh: [], using: &rng)
        feed.reconcile(shorts(["up.mp4", "a.mp4", "b.mp4", "c.mp4"]), fresh: ["tiky/up.mp4"], using: &rng)
        XCTAssertEqual(feed.current, "tiky/up.mp4")
        let slot = feed.order.firstIndex(of: "tiky/up.mp4")
        // The server stored it under another name: the key changes.
        feed.reconcile(shorts(["up-1.mp4", "a.mp4", "b.mp4", "c.mp4"]), fresh: ["tiky/up.mp4"], using: &rng)
        XCTAssertEqual(feed.current, "tiky/up-1.mp4")
        XCTAssertEqual(feed.order.firstIndex(of: "tiky/up-1.mp4"), slot)
        XCTAssertFalse(feed.order.contains("tiky/up.mp4"))
    }

    func testDeleteMovesToTheNextVideo() {
        var rng = SmileSeededGenerator(seed: 6)
        var feed = SmileShortsFeed()
        let all = shorts(["a.mp4", "b.mp4", "c.mp4"])
        feed.open(all, fresh: [], using: &rng)
        let first = feed.order[0], second = feed.order[1]
        feed.current = first
        feed.remove(first)
        XCTAssertEqual(feed.current, second)
        XCTAssertFalse(feed.order.contains(first))
        // The store's list catches up later: nothing changes.
        feed.reconcile(all.filter { $0.key != first }, fresh: [], using: &rng)
        XCTAssertEqual(feed.current, second)
        // Deleted elsewhere (PC sync): the next one takes its place.
        let last = feed.order.last!
        feed.current = last
        feed.reconcile(all.filter { $0.key != first && $0.key != last }, fresh: [], using: &rng)
        XCTAssertEqual(feed.current, feed.order.last)
        feed.reconcile([], fresh: [], using: &rng)
        XCTAssertNil(feed.current)
        XCTAssertTrue(feed.order.isEmpty)
    }

    func testFeedOpenedBeforeTheListLoadedFillsWhenItArrives() {
        var rng = SmileSeededGenerator(seed: 7)
        var feed = SmileShortsFeed()
        feed.open([], fresh: [], using: &rng)
        XCTAssertNil(feed.current)
        feed.reconcile(shorts(["a.mp4", "b.mp4"]), fresh: [], using: &rng)
        XCTAssertEqual(feed.order.count, 2)
        XCTAssertNotNil(feed.current)
    }

    func testNextAndPreviousWrap() {
        var rng = SmileSeededGenerator(seed: 8)
        var feed = SmileShortsFeed()
        feed.open(shorts(["a.mp4", "b.mp4", "c.mp4"]), fresh: [], using: &rng)
        let o = feed.order
        feed.current = o[2]
        XCTAssertEqual(feed.next(), o[0])
        XCTAssertEqual(feed.previous(), o[1])
        feed.current = o[0]
        XCTAssertEqual(feed.next(), o[1])
        XCTAssertEqual(feed.previous(), o[2])
    }

    func testSingleShortShuffleKeepsIt() {
        var rng = SmileSeededGenerator(seed: 9)
        var feed = SmileShortsFeed()
        let one = shorts(["a.mp4"])
        feed.open(one, fresh: [], using: &rng)
        feed.shuffle(one, using: &rng)
        XCTAssertEqual(feed.current, "tiky/a.mp4")
    }

    // MARK: Fill or fit

    func testPortraitAndScreenShapedVideosFillLandscapeFits() {
        let phone = (width: 393.0, height: 852.0)
        XCTAssertTrue(SmileVideoFit.autoFill(video: (1080, 1920), container: phone))
        XCTAssertTrue(SmileVideoFit.autoFill(video: (720, 1280), container: phone))
        XCTAssertFalse(SmileVideoFit.autoFill(video: (1920, 1080), container: phone))
        XCTAssertFalse(SmileVideoFit.autoFill(video: (1000, 1000), container: phone), "square is letterboxed")
        XCTAssertFalse(SmileVideoFit.autoFill(video: (0, 0), container: phone), "unknown size: fit")
        // A landscape screen (iPad): a video of nearly the screen's shape fills.
        XCTAssertTrue(SmileVideoFit.autoFill(video: (1920, 1080), container: (1180, 820)) == false)
        XCTAssertTrue(SmileVideoFit.autoFill(video: (1920, 1080), container: (1366, 768)))
        XCTAssertFalse(SmileVideoFit.autoFill(video: (1080, 1920), container: (1366, 768)), "portrait on a landscape screen would lose most of the picture")
    }

    func testFillScaleCoversTheContainer() {
        // 16:9 landscape in a portrait phone: fit width 393 → height 221; filling needs height 852.
        let s = SmileVideoFit.fillScale(video: (1920, 1080), container: (393, 852))
        XCTAssertEqual(s, 852.0 / (393.0 * 1080 / 1920), accuracy: 0.001)
        XCTAssertEqual(SmileVideoFit.fillScale(video: (393, 852), container: (393, 852)), 1, accuracy: 0.0001)
        XCTAssertEqual(SmileVideoFit.fillScale(video: (0, 0), container: (393, 852)), 1)
        XCTAssertGreaterThanOrEqual(SmileVideoFit.fillScale(video: (1080, 1920), container: (393, 852)), 1)
    }
}
