import XCTest
@testable import NowfrogCore

final class JournalHashtagTests: XCTestCase {
    func testExtractFindsWordsAfterAHash() {
        let text = """
        Went to the #beach with #Family_2 today, then #café-time! #beach again and #Beach.
        Not tags: #1, a#b, http://x.com/page#frag, ## Heading, # heading, &#38; and a lone #.
        End of line #sea
        """
        XCTAssertEqual(JournalHashtags.extract(text), ["beach", "Family_2", "café-time", "sea"])
    }

    func testExtractIgnoresTrailingPunctuationAndHeadingLines() {
        XCTAssertEqual(JournalHashtags.extract("#road-trip. (#sun) \"#rain\" #2026goals"), ["road-trip", "sun", "rain", "2026goals"])
        XCTAssertEqual(JournalHashtags.extract("#Heading words\n#tag"), ["Heading", "tag"],
                       "a word glued to # is a tag even at the start of a line (Markdown needs a space for a heading)")
        XCTAssertEqual(JournalHashtags.extract(""), [])
    }

    func testMergeAddsOnlyNewTagsCaseInsensitively() {
        XCTAssertEqual(JournalHashtags.merge(["Apple Journal", "beach"], from: "At the #Beach, #sea"),
                       ["Apple Journal", "beach", "sea"])
        XCTAssertEqual(JournalHashtags.merge([], from: "no tags here"), [])
    }

    func testSegmentsKeepEveryCharacter() {
        let s = "Day at the #beach, with #Marta."
        let parts = JournalHashtags.segments(s)
        XCTAssertEqual(parts.map(\.text).joined(), s)
        XCTAssertEqual(parts.filter { $0.tag != nil }.map(\.text), ["#beach", "#Marta"])
        XCTAssertEqual(parts.compactMap(\.tag), ["beach", "Marta"])
    }
}

final class JournalTagIndexTests: XCTestCase {
    func entry(_ day: Int, text: String = "x", tags: [String] = []) -> JournalEntry {
        let d = at(2026, 12, day)
        return JournalEntry(id: UUID(), date: d, createdAt: d, updatedAt: d, title: "", text: text, tags: tags)
    }

    func testCountsStoredTagsAndHashtagsInText() {
        let a = entry(1, tags: ["Sea", "Apple Journal"])
        let b = entry(2, text: "Swim in the #sea with #Marta", tags: ["Apple Journal"])
        let c = entry(3, text: "#marta came over", tags: [])
        let d = entry(4, text: "#Sea #sea", tags: ["sea"])
        let index = JournalQuery.tagCounts([a, b, c, d])
        XCTAssertEqual(index, [JournalTagCount(name: "Apple Journal", count: 2),
                               JournalTagCount(name: "Marta", count: 2),
                               JournalTagCount(name: "Sea", count: 3)],
                       "alphabetical, case-folded, one count per entry, first spelling wins")
    }

    func testTagFilterAndAllTagsSeeHashtagsInText() {
        let a = entry(1, text: "Lunch at the #harbour")
        let b = entry(2, tags: ["Harbour"])
        let c = entry(3, text: "nothing")
        XCTAssertEqual(Set(JournalQuery.filter([a, b, c], .tag("harbour")).map(\.id)), [a.id, b.id])
        XCTAssertEqual(JournalQuery.allTags([a, c]), ["harbour"])
        XCTAssertEqual(a.allTags, ["harbour"])
    }
}

final class JournalMarkdownTests: XCTestCase {
    func testBlocks() {
        let text = """
        First line
        second line

        - one
          - nested
        1. first
        2. second
        - [ ] to do
        - [x] done
        * star
        > quoted
            indented
        """
        XCTAssertEqual(JournalMarkdown.blocks(text), [
            .paragraph("First line\nsecond line"),
            .blank,
            .bullet(level: 0, "one"),
            .bullet(level: 1, "nested"),
            .numbered(level: 0, number: "1.", "first"),
            .numbered(level: 0, number: "2.", "second"),
            .check(level: 0, checked: false, "to do"),
            .check(level: 0, checked: true, "done"),
            .bullet(level: 0, "star"),
            .paragraph("> quoted\nindented"),
        ], "quotes and indented lines stay plain paragraphs: nothing is drawn in a box")
    }
}

final class AppleJournalListAndTagImportTests: XCTestCase {
    let cal = calendar()

    static func page(body: String, extra: String = "") -> String {
        """
        <html><body><p class="p1"><span class="s1"><div class='pageContainer'><div class="pageHeader">Sunday, 3 November 2024</div>\
        <div class="assetGrid"></div>\(extra)<div class='title'>Trip #holiday</div><div class='bodyText'></span></p>
        \(body)
        <p class="p1"><span class="s1"></div></div></span></p></body></html>
        """
    }

    func testListsBecomeMarkdown() {
        let html = Self.page(body: """
        <p class="p2"><span class="s2">To pack:</span></p>
        <ul class="ul1">
        <li class="li2"><span class="s2"></span>Towel</li>
        <li class="li2"><span class="s2"></span>Sun <b>cream</b></li>
        <ul class="ul2">
        <li class="li2">SPF 50</li>
        </ul>
        </ul>
        <ol class="ol1">
        <li class="li2">Book ferry</li>
        <li class="li2">Call &amp; confirm</li>
        </ol>
        <ul class="ul1 checklist">
        <li class="li2 checked"><input type="checkbox" checked>Tickets</li>
        <li class="li2"><input type="checkbox">Passport</li>
        <li class="li2">☐ Charger</li>
        <li class="li2">☑ Keys</li>
        </ul>
        <p class="p2"><span class="s2">After.</span></p>
        """)
        let p = AppleJournalImport.parse(html: html, fileName: "a.html", calendar: cal)
        XCTAssertEqual(p.text, """
        To pack:
        - Towel
        - Sun cream
          - SPF 50
        1. Book ferry
        2. Call & confirm
        - [x] Tickets
        - [ ] Passport
        - [ ] Charger
        - [x] Keys
        After.
        """)
    }

    func testHashtagsBecomeTagsAndStayInText() {
        let html = Self.page(body: """
        <p class="p2"><span class="s2">Swim at the <span class="hashtag">#beach</span> with #Marta &amp; #sea-life.</span></p>
        """, extra: "<div class='tags'>#family, #summer</div>")
        let p = AppleJournalImport.parse(html: html, fileName: "a.html", calendar: cal)
        XCTAssertEqual(p.text, "Swim at the #beach with #Marta & #sea-life.", "the text stays readable, hashtags included")
        XCTAssertEqual(p.tags, ["family", "summer", "holiday", "beach", "Marta", "sea-life"])
    }

    func testImportedEntryGetsTheTagsAndReimportRefreshesUntouchedEntries() async throws {
        let root = try makeTempDir(self)
        let export = root.appendingPathComponent("Export", isDirectory: true)
        let entries = export.appendingPathComponent("Entries", isDirectory: true)
        try FileManager.default.createDirectory(at: entries, withIntermediateDirectories: true)
        let html = Self.page(body: "<p class=\"p2\">Day at the #beach</p><ul><li>Towel</li></ul>")
        try html.write(to: entries.appendingPathComponent("2024-11-03.html"), atomically: true, encoding: .utf8)
        let clock = JournalTestClock(at(2026, 12, 9))
        let store = JournalStore(directory: root.appendingPathComponent("Journal", isDirectory: true),
                                 now: { clock.now }, calendar: cal, protection: ProtectionRecorder().protection)
        _ = try await store.importAppleJournal(from: export)
        var e = await store.all()[0]
        XCTAssertEqual(e.tags, ["Apple Journal", "holiday", "beach"])
        XCTAssertEqual(e.text, "Day at the #beach\n- Towel")

        // An entry imported by the older importer (no tags, list lost) and never edited: a new import refreshes it.
        var old = e
        old.text = "Day at the #beach"
        old.tags = ["Apple Journal"]
        try await store.writeAsIs(old)
        clock.now = at(2026, 12, 10)
        let again = try await store.importAppleJournal(from: export)
        XCTAssertEqual(again.imported, 0)
        XCTAssertEqual(again.alreadyThere, 1)
        XCTAssertEqual(again.refreshed, 1)
        e = await store.all()[0]
        XCTAssertEqual(e.text, "Day at the #beach\n- Towel")
        XCTAssertEqual(e.tags, ["Apple Journal", "holiday", "beach"])

        // Once Andrea edits it, a new import only adds missing tags and never touches his text.
        var mine = e
        mine.text = "My own words"
        mine.tags = ["Apple Journal"]
        mine = try await store.update(mine)
        clock.now = at(2026, 12, 11)
        let third = try await store.importAppleJournal(from: export)
        XCTAssertEqual(third.refreshed, 1)
        e = await store.all()[0]
        XCTAssertEqual(e.text, "My own words")
        XCTAssertEqual(e.tags, ["Apple Journal", "holiday", "beach"])
        let fourth = try await store.importAppleJournal(from: export)
        XCTAssertEqual(fourth.refreshed, 0, "nothing left to change")
    }

    func testSavingAnEntryAddsItsHashtagsToTags() async throws {
        let root = try makeTempDir(self)
        let store = JournalStore(directory: root, now: { at(2026, 12, 9) }, calendar: cal,
                                 protection: ProtectionRecorder().protection)
        var e = try await store.create(JournalDraft(date: at(2026, 12, 9), title: "Run", text: "5 km #running", tags: ["sport"]))
        XCTAssertEqual(e.tags, ["sport", "running"])
        e.text += " with #Marta"
        e = try await store.update(e)
        XCTAssertEqual(e.tags, ["sport", "running", "Marta"])
    }
}

/// A clock the test moves forward.
final class JournalTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ d: Date) { value = d }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
