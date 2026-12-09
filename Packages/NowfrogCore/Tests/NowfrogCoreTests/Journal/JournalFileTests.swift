import XCTest
@testable import NowfrogCore

final class JournalFileTests: XCTestCase {
    let cal = calendar()

    func sample() -> JournalEntry {
        JournalEntry(id: UUID(uuidString: "8F3A0000-1111-2222-3333-444455556666")!,
                     date: at(2026, 12, 9, 8, 30), createdAt: at(2026, 12, 9, 8, 31), updatedAt: at(2026, 12, 9, 9, 0),
                     title: "A day at the harbour", text: "Walked to the port.\n\n---\nThen a swim: cold!",
                     mood: .pleasant, feelings: ["Calm", "Grateful"], tags: ["harbour", "family"], bookmarked: true,
                     location: JournalLocation(name: "Messina, Italy", latitude: 38.19, longitude: 15.55),
                     weather: JournalWeather(temperatureC: 18.5, code: 3),
                     attachments: [JournalAttachment(kind: .photo, fileName: "photo-1.jpg"),
                                   JournalAttachment(kind: .audio, fileName: "audio-1.m4a")],
                     prompt: "What made you smile?")
    }

    func testRoundTrip() throws {
        let e = sample()
        let text = JournalFile.render(e)
        XCTAssertTrue(text.hasPrefix("---\n"), text)
        XCTAssertTrue(text.contains("\ntitle: A day at the harbour\n"), text)
        XCTAssertTrue(text.contains("\nmood: pleasant\n"), text)
        XCTAssertTrue(text.contains("\ntags: harbour, family\n"), text)
        XCTAssertTrue(text.hasSuffix("Walked to the port.\n\n---\nThen a swim: cold!\n"), text)
        let back = try JournalFile.parse(text, fileName: "2026-12-09-8f3a0000.md", calendar: cal)
        XCTAssertEqual(back, e)
    }

    func testMinimalEntryRoundTrips() throws {
        let e = JournalEntry(id: UUID(), date: at(2026, 1, 2), createdAt: at(2026, 1, 2), updatedAt: at(2026, 1, 2),
                             title: "", text: "")
        XCTAssertEqual(try JournalFile.parse(JournalFile.render(e), fileName: "x.md", calendar: cal), e)
    }

    func testSingleLineFieldsAreCleaned() throws {
        var e = sample()
        e.title = "Line one\nline two"
        e.tags = ["a, b", " c ", "", "c"]
        e.feelings = ["Happy, Calm"]
        let back = try JournalFile.parse(JournalFile.render(e), fileName: "x.md", calendar: cal)
        XCTAssertEqual(back.title, "Line one line two")
        XCTAssertEqual(back.tags, ["a b", "c"])
        XCTAssertEqual(back.feelings, ["Happy Calm"])
    }

    func testHandWrittenFileWithoutFrontMatter() throws {
        let a = try JournalFile.parse("Just some thoughts.\nSecond line.", fileName: "2026-03-05 notes.md", calendar: cal)
        XCTAssertEqual(a.text, "Just some thoughts.\nSecond line.")
        XCTAssertEqual(wall(a.date), "2026-03-05 12:00")
        let b = try JournalFile.parse("Again", fileName: "2026-03-05 notes.md", calendar: cal)
        XCTAssertEqual(a.id, b.id, "the id comes from the file name, so it is stable across loads")
    }

    func testPlainDateAndUnknownKeysAreAccepted() throws {
        let text = "---\nid: 8F3A0000-1111-2222-3333-444455556666\ndate: 2026-02-01\nfuture-key: whatever\nmood: nope\n---\nBody"
        let e = try JournalFile.parse(text, fileName: "x.md", calendar: cal)
        XCTAssertEqual(wall(e.date), "2026-02-01 12:00")
        XCTAssertNil(e.mood)
        XCTAssertEqual(e.text, "Body")
    }

    func testUnterminatedFrontMatterIsRejected() {
        XCTAssertThrowsError(try JournalFile.parse("---\nid: x\ntitle: y\n", fileName: "x.md", calendar: cal))
    }

    func testBaseNameUsesTheLocalDay() {
        let e = sample()
        XCTAssertEqual(JournalFile.baseName(e, calendar: cal), "2026-12-09-8f3a0000")
        // 00:30 in Rome is still the previous day in UTC: the local day wins.
        var late = e
        late.date = at(2026, 12, 10, 0, 30)
        XCTAssertEqual(JournalFile.baseName(late, calendar: cal), "2026-12-10-8f3a0000")
    }

    func testWordCount() {
        XCTAssertEqual(sample().wordCount, 8) // the text only; "---" is not a word
        XCTAssertEqual(JournalEntry(id: UUID(), date: Date(), createdAt: Date(), updatedAt: Date(), title: "", text: "  ").wordCount, 0)
    }
}
