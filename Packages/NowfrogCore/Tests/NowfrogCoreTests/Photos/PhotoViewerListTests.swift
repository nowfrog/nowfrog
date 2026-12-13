import XCTest
@testable import NowfrogCore

final class PhotoViewerListTests: XCTestCase {
    private let five = ["a", "b", "c", "d", "e"]

    func testDeletingTheCurrentPhotoLandsOnTheOneThatTookItsPlace() {
        let list = PhotoViewerList(ids: five, current: 2)
        let after = list.removing(["c"])
        XCTAssertEqual(after?.ids, ["a", "b", "d", "e"])
        XCTAssertEqual(after?.current, 2)
        XCTAssertEqual(after?.currentID, "d")
    }

    func testDeletingTheLastPhotoLandsOnThePreviousOne() {
        let after = PhotoViewerList(ids: five, current: 4).removing(["e"])
        XCTAssertEqual(after?.currentID, "d")
        XCTAssertEqual(after?.current, 3)
    }

    func testDeletingTheFirstPhotoLandsOnTheNextOne() {
        let after = PhotoViewerList(ids: five, current: 0).removing(["a"])
        XCTAssertEqual(after?.currentID, "b")
        XCTAssertEqual(after?.current, 0)
    }

    func testDeletingOtherPhotosKeepsTheCurrentOne() {
        let after = PhotoViewerList(ids: five, current: 3).removing(["a", "b", "e"])
        XCTAssertEqual(after?.ids, ["c", "d"])
        XCTAssertEqual(after?.currentID, "d")
        XCTAssertEqual(after?.current, 1)
    }

    func testDeletingARunLandsOnTheFirstSurvivorAfterIt() {
        let after = PhotoViewerList(ids: five, current: 1).removing(["b", "c"])
        XCTAssertEqual(after?.currentID, "d")
        let tail = PhotoViewerList(ids: five, current: 3).removing(["c", "d", "e"])
        XCTAssertEqual(tail?.currentID, "b")
    }

    func testDeletingEverythingLeavesNothing() {
        XCTAssertNil(PhotoViewerList(ids: ["a"], current: 0).removing(["a"]))
        XCTAssertNil(PhotoViewerList(ids: five, current: 2).removing(Set(five)))
    }

    func testUnknownIDsChangeNothing() {
        let list = PhotoViewerList(ids: five, current: 2)
        XCTAssertEqual(list.removing(["zz"]), list)
        XCTAssertEqual(list.removing([]), list)
    }

    func testCurrentIsClamped() {
        XCTAssertEqual(PhotoViewerList(ids: five, current: 9).current, 4)
        XCTAssertEqual(PhotoViewerList(ids: five, current: -3).current, 0)
        XCTAssertNil(PhotoViewerList(ids: [], current: 0).currentID)
    }

    /// The viewer keeps ids, not positions: when the photos are rebuilt (a manifest applied while it is open, the
    /// deleted photos gone), its positions are looked up again and photos no longer listed leave it.
    func testResolvingAgainstARebuiltLibrary() {
        let list = PhotoViewerList(ids: five, current: 3)
        // The library after "c" left it: every photo after it moved down one place.
        let byID = ["a": 0, "b": 1, "d": 2, "e": 3]
        let r = list.resolved(in: byID)
        XCTAssertEqual(r.list.ids, ["a", "b", "d", "e"])
        XCTAssertEqual(r.list.currentID, "d")
        XCTAssertEqual(r.list.current, 2)
        XCTAssertEqual(r.indices, [0, 1, 2, 3])
    }

    func testResolvingWhenTheCurrentPhotoIsGone() {
        let r = PhotoViewerList(ids: five, current: 2).resolved(in: ["a": 10, "b": 11, "d": 12, "e": 13])
        XCTAssertEqual(r.list.currentID, "d")
        XCTAssertEqual(r.indices, [10, 11, 12, 13])
    }

    func testResolvingWhenNothingIsLeft() {
        let r = PhotoViewerList(ids: five, current: 2).resolved(in: [:])
        XCTAssertTrue(r.list.ids.isEmpty)
        XCTAssertTrue(r.indices.isEmpty)
        XCTAssertNil(r.list.currentID)
    }

    func testFromPositions() {
        let photos = ["p0", "p1", "p2", "p3"]
        let list = PhotoViewerList(indices: [3, 1, 0], current: 1) { photos[$0] }
        XCTAssertEqual(list.ids, ["p3", "p1", "p0"])
        XCTAssertEqual(list.currentID, "p1")
    }
}
