import Foundation
import XCTest
@testable import NowfrogCore

final class SocialQueueTests: XCTestCase {
    func testComposedTextIsTitleThenLink() {
        let item = SocialQueueItem(title: "  Frogs win  ", url: URL(string: "https://f.example/1")!, source: .rss)
        XCTAssertEqual(item.composedText, "Frogs win\nhttps://f.example/1")
        let bare = SocialQueueItem(title: " ", url: URL(string: "https://f.example/1")!, source: .rss)
        XCTAssertEqual(bare.composedText, "https://f.example/1")
        let note = SocialQueueItem(title: "T", url: URL(string: "https://f.example/1")!, note: "Must read", source: .rss)
        XCTAssertEqual(note.composedText, "Must read\n\nT\nhttps://f.example/1")
    }

    func testARecordingSinkCollectsItems() async throws {
        let sink = RecordingSocialQueueSink()
        let item = SocialQueueItem(title: "T", url: URL(string: "https://f.example/1")!, source: .rss)
        let outcome = try await sink.enqueue(item)
        XCTAssertEqual(outcome, .queued)
        let items = await sink.items
        XCTAssertEqual(items, [item])
    }
}
