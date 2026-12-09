import XCTest
@testable import NowfrogCore

final class SectionGroupMemoryTests: XCTestCase {
    private let diary: [AppSection] = [.journal, .exploreit, .smileai]

    func testRestoresTheRememberedSection() {
        XCTAssertEqual(SectionGroupMemory.restore("smileai", among: diary, fallback: .journal), .smileai)
    }

    func testFallsBackWhenNothingIsStored() {
        XCTAssertEqual(SectionGroupMemory.restore(nil, among: diary, fallback: .journal), .journal)
        XCTAssertEqual(SectionGroupMemory.restore("", among: diary, fallback: .journal), .journal)
    }

    func testIgnoresUnknownOrForeignSections() {
        // A section that no longer exists, or one that moved to another group, never opens here.
        XCTAssertEqual(SectionGroupMemory.restore("gone", among: diary, fallback: .journal), .journal)
        XCTAssertEqual(SectionGroupMemory.restore("rss", among: diary, fallback: .journal), .journal)
    }

    func testFallbackOutsideTheGroupUsesTheFirstSection() {
        XCTAssertEqual(SectionGroupMemory.restore(nil, among: diary, fallback: .rss), .journal)
    }

    func testKeysArePerGroup() {
        XCTAssertEqual(SectionGroupMemory.storageKey(group: "diary"), "shell.group.diary.section")
        XCTAssertNotEqual(SectionGroupMemory.storageKey(group: "diary"), SectionGroupMemory.storageKey(group: "social"))
    }
}
