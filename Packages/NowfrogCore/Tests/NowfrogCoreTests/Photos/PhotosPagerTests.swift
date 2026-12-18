import XCTest
@testable import NowfrogCore

final class PhotosPagerTests: XCTestCase {
    func testPagesNameThemselvesAndEachOther() {
        XCTAssertEqual(PhotosPage.library.title, "Library")
        XCTAssertEqual(PhotosPage.collections.title, "Collections")
        XCTAssertEqual(PhotosPage.library.other, .collections)
        XCTAssertEqual(PhotosPage.collections.other, .library)
        XCTAssertEqual(PhotosPage.library.switchTitle, "Show Collections")
        XCTAssertEqual(PhotosPage.collections.switchTitle, "Show Library")
    }

    func testThePageIsTheOneCoveringMostOfTheScreen() {
        XCTAssertEqual(PhotosPage.at(offset: 0, width: 390), .library)
        XCTAssertEqual(PhotosPage.at(offset: 194, width: 390), .library)
        XCTAssertEqual(PhotosPage.at(offset: 196, width: 390), .collections)
        XCTAssertEqual(PhotosPage.at(offset: 390, width: 390), .collections)
        // Pulled past either end.
        XCTAssertEqual(PhotosPage.at(offset: -60, width: 390), .library)
        XCTAssertEqual(PhotosPage.at(offset: 450, width: 390), .collections)
        // Not laid out yet: no page.
        XCTAssertNil(PhotosPage.at(offset: 0, width: 0))
    }

    func testCollectionsIsBuiltWhenTheSwipeStartsAndFilledWhenItRests() {
        var s = PhotosPagerState(page: .library)
        XCTAssertFalse(s.collectionsMounted)
        s.began()
        XCTAssertTrue(s.collectionsMounted)
        XCTAssertFalse(s.collectionsRested)
        s.moved(to: .collections)
        XCTAssertEqual(s.page, .collections)
        XCTAssertFalse(s.collectionsRested)
        s.settled()
        XCTAssertTrue(s.collectionsRested)
    }

    func testASwipeGivenUpStaysOnLibraryAndKeepsCollectionsBuilt() {
        var s = PhotosPagerState(page: .library)
        s.began()
        s.moved(to: .collections)
        s.moved(to: .library)
        s.settled()
        XCTAssertEqual(s.page, .library)
        XCTAssertTrue(s.collectionsMounted)
        XCTAssertFalse(s.collectionsRested)
    }

    func testGoingBackKeepsWhatWasBuilt() {
        var s = PhotosPagerState(page: .collections)
        XCTAssertTrue(s.collectionsMounted)
        XCTAssertTrue(s.collectionsRested)
        s.began()
        s.moved(to: .library)
        s.settled()
        XCTAssertEqual(s.page, .library)
        XCTAssertTrue(s.collectionsMounted)
        XCTAssertTrue(s.collectionsRested)
    }

    /// Opening on Collections: the first layout passes report offset 0 before the position applies.
    func testLayoutBeforeAnyMovementDoesNotChangeThePage() {
        var s = PhotosPagerState(page: .collections)
        s.moved(to: .library)
        XCTAssertEqual(s.page, .collections)
    }

    func testARequestScrollsOnlyToAnotherPage() {
        var s = PhotosPagerState(page: .library)
        XCTAssertFalse(s.request(.library))
        XCTAssertFalse(s.collectionsMounted)
        XCTAssertTrue(s.request(.collections))
        XCTAssertEqual(s.page, .collections)
        XCTAssertTrue(s.collectionsMounted)
        // The swipe already got there: writing the page back must not scroll again.
        var t = PhotosPagerState(page: .library)
        t.began()
        t.moved(to: .collections)
        XCTAssertFalse(t.request(.collections))
    }
}
