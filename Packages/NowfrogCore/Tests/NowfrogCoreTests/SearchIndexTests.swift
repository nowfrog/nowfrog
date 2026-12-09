import XCTest
@testable import NowfrogCore

final class SearchIndexTests: XCTestCase {
    func item(_ id: String, _ section: AppSection, _ title: String, sub: String = "", body: String = "", day: Double = 0) -> SearchItem {
        SearchItem(id: "\(section.rawValue):\(id)", section: section, title: title, subtitle: sub, body: body,
                   date: Date(timeIntervalSince1970: day * 86_400))
    }

    func testAccentAndCaseInsensitive() async {
        let idx = SearchIndex()
        await idx.replace(section: .exploreit, items: [item("1", .exploreit, "Città di Messina")])
        await idx.replace(section: .music, items: [item("2", .music, "Kate Bush", sub: "Artist")])
        let a = await idx.search("citta")
        XCTAssertEqual(a.first?.items.first?.title, "Città di Messina")
        let b = await idx.search("KATE")
        XCTAssertEqual(b.first?.items.first?.title, "Kate Bush")
    }

    func testAllWordsMustMatch() async {
        let idx = SearchIndex()
        await idx.replace(section: .music, items: [
            item("1", .music, "Running Up That Hill", sub: "Kate Bush"),
            item("2", .music, "Kate Bush", sub: "Artist"),
        ])
        let r = await idx.search("kate hill")
        XCTAssertEqual(r.flatMap(\.items).map(\.title), ["Running Up That Hill"])
    }

    func testBodyMatchesTranscript() async {
        let idx = SearchIndex()
        await idx.upsert(item("1", .voiceMemos, "Guitar riff", body: "something like Kate Bush"))
        let r = await idx.search("kate")
        XCTAssertEqual(r.first?.section, .voiceMemos)
    }

    func testGroupedRankedLimitedAndFiltered() async {
        let idx = SearchIndex()
        await idx.replace(section: .books, items: [
            item("1", .books, "Wuthering Heights", sub: "Emily Brontë · kate's pick"),
            item("2", .books, "Another kate book", day: 2),
        ])
        await idx.replace(section: .music, items: [item("1", .music, "Kate Bush")])
        let r = await idx.search("kate", limitPerSection: 1)
        XCTAssertEqual(r.map(\.section), [.music, .books]) // title word-prefix beats subtitle-only
        XCTAssertEqual(r[1].items.count, 1)
        let onlyBooks = await idx.search("kate", sections: [.books])
        XCTAssertEqual(onlyBooks.map(\.section), [.books])
    }

    func testTieBrokenByNewerDate() async {
        let idx = SearchIndex()
        await idx.replace(section: .exploreit, items: [item("old", .exploreit, "Harbour walk", day: 1),
                                                     item("new", .exploreit, "Harbour swim", day: 9)])
        let r = await idx.search("harbour")
        XCTAssertEqual(r.first?.items.map(\.title), ["Harbour swim", "Harbour walk"])
    }

    func testRemoveAndEmptyQuery() async {
        let idx = SearchIndex()
        await idx.upsert(item("1", .rss, "Destination governance"))
        await idx.remove(id: "rss:1")
        let gone = await idx.search("governance")
        XCTAssertTrue(gone.isEmpty)
        let empty = await idx.search("   ")
        XCTAssertTrue(empty.isEmpty)
    }
}
