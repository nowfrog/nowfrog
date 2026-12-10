import XCTest
@testable import NowfrogCore

final class NoteMarkdownTests: XCTestCase {
    private func block(_ kind: NoteBlockKind, _ runs: [NoteRun], indent: Int = 0, checked: Bool = false) -> NoteBlock {
        NoteBlock(kind: kind, runs: runs, indent: indent, checked: checked)
    }

    private func roundTrip(_ doc: NoteDocument, file: StaticString = #filePath, line: UInt = #line) {
        let md = NoteMarkdown.render(doc, attachmentsPath: "_Attachments/X")
        let back = NoteMarkdown.parse(md)
        XCTAssertEqual(back, doc.normalized(), "markdown was:\n\(md)", file: file, line: line)
    }

    // MARK: Rendering

    func testRendersEveryBlockKind() {
        let doc = NoteDocument(blocks: [
            block(.title, [NoteRun("Shopping")]),
            block(.heading, [NoteRun("Food")]),
            block(.subheading, [NoteRun("Fresh")]),
            block(.checklist, [NoteRun("milk")]),
            block(.checklist, [NoteRun("eggs")], checked: true),
            block(.bulleted, [NoteRun("one")]),
            block(.bulleted, [NoteRun("nested")], indent: 1),
            block(.numbered, [NoteRun("first")]),
            block(.numbered, [NoteRun("second")]),
            block(.quote, [NoteRun("wise words")]),
            block(.monospaced, [NoteRun("let x = 1")]),
            block(.monospaced, [NoteRun("  y")]),
            block(.body, [NoteRun("plain "), NoteRun("bold", bold: true), NoteRun(" and "), NoteRun("it", italic: true),
                          NoteRun(" "), NoteRun("u", underline: true), NoteRun(" "), NoteRun("gone", strikethrough: true)]),
            NoteBlock(kind: .image, runs: [], attachment: "IMG 1.jpg"),
            NoteBlock(kind: .attachment, runs: [], attachment: "Report.pdf"),
            block(.body, []),
        ])
        let md = NoteMarkdown.render(doc, attachmentsPath: "_Attachments/X")
        XCTAssertEqual(md, """
        # Shopping
        ## Food
        ### Fresh
        - [ ] milk
        - [x] eggs
        - one
            - nested
        1. first
        2. second
        > wise words
        ```
        let x = 1
          y
        ```
        plain **bold** and *it* <u>u</u> ~~gone~~
        ![IMG 1.jpg](_Attachments/X/IMG%201.jpg)
        [Report.pdf](_Attachments/X/Report.pdf)


        """)
        roundTrip(doc)
    }

    func testNumberingRestartsAfterOtherBlocksAndCountsPerLevel() {
        let doc = NoteDocument(blocks: [
            block(.numbered, [NoteRun("a")]),
            block(.numbered, [NoteRun("a1")], indent: 1),
            block(.numbered, [NoteRun("a2")], indent: 1),
            block(.numbered, [NoteRun("b")]),
            block(.body, [NoteRun("break")]),
            block(.numbered, [NoteRun("c")]),
        ])
        let md = NoteMarkdown.render(doc, attachmentsPath: "")
        XCTAssertEqual(md, "1. a\n    1. a1\n    2. a2\n2. b\nbreak\n1. c\n")
        roundTrip(doc)
    }

    func testEscapesMarkdownInText() {
        let doc = NoteDocument(blocks: [
            block(.body, [NoteRun("# not a heading")]),
            block(.body, [NoteRun("- not a bullet")]),
            block(.body, [NoteRun("1. not a number")]),
            block(.body, [NoteRun("> not a quote")]),
            block(.body, [NoteRun("```")]),
            block(.body, [NoteRun("2*3 = 6, a~b, [x](y), <u>, back\\slash, `tick`")]),
            block(.body, [NoteRun("    - spaced")]),
            block(.body, [NoteRun("-")]),
            block(.body, [NoteRun("---")]),
            block(.bulleted, [NoteRun("[ ] not a checkbox")]),
        ])
        roundTrip(doc)
    }

    func testMixedStylesRoundTrip() {
        let doc = NoteDocument(blocks: [
            block(.body, [NoteRun("a", bold: true, italic: true), NoteRun("b", bold: true), NoteRun("c", italic: true),
                          NoteRun("d", underline: true, strikethrough: true), NoteRun("e")]),
            block(.checklist, [NoteRun("call "), NoteRun("Mum", bold: true)], indent: 2, checked: true),
            block(.quote, [NoteRun("q", italic: true)]),
        ])
        roundTrip(doc)
    }

    func testLinksRoundTripAndBareURLsStayText() {
        let doc = NoteDocument(blocks: [
            block(.body, [NoteRun("see "), NoteRun("the site", link: "https://example.com/a b"), NoteRun(" now")]),
            block(.body, [NoteRun("bold link", bold: true, link: "https://x.org/(1)")]),
            block(.body, [NoteRun("https://plain.example.com")]),
        ])
        let md = NoteMarkdown.render(doc, attachmentsPath: "")
        XCTAssertTrue(md.contains("[the site](https://example.com/a%20b)"), md)
        XCTAssertTrue(md.contains("https://plain.example.com"), md)
        roundTrip(doc)
    }

    func testAttachmentsPathIsRelativeAndNameIsRecovered() {
        let doc = NoteDocument(blocks: [NoteBlock(kind: .image, runs: [], attachment: "a(1).png")])
        let md = NoteMarkdown.render(doc, attachmentsPath: "../_Attachments/ID")
        XCTAssertEqual(md, "![a(1).png](../_Attachments/ID/a%281%29.png)\n")
        XCTAssertEqual(NoteMarkdown.parse(md).blocks.first?.attachment, "a(1).png")
        XCTAssertEqual(NoteMarkdown.parse(md).blocks.first?.kind, .image)
    }

    func testAttachmentNamesThatLeaveTheFolderAreRejected() {
        for bad in ["%2E%2E%2Fsecret", "..%2Fx", "a%2Fb", "..%5Cx", "%2Ehidden", "..", "%2E%2E", "a%00b"] {
            let doc = NoteMarkdown.parse("![x](_Attachments/ID/\(bad))")
            XCTAssertNil(doc.blocks.first?.attachment, bad)
            XCTAssertNotEqual(doc.blocks.first?.kind, .image, bad)
            let file = NoteMarkdown.parse("[x](_Attachments/ID/\(bad))")
            XCTAssertNil(file.blocks.first?.attachment, bad)
        }
        let good = NoteMarkdown.parse("![x](_Attachments/ID/photo%201.jpg)")
        XCTAssertEqual(good.blocks.first?.attachment, "photo 1.jpg")
        for name in ["../x", "a/b", "..\\x", ".hidden", "..", ".", "", "a\u{0}b"] {
            XCTAssertNil(NoteMarkdown.safeAttachmentName(name), name)
        }
        XCTAssertEqual(NoteMarkdown.safeAttachmentName("photo 1.jpg"), "photo 1.jpg")
    }

    // MARK: Parsing what other apps write

    func testParsesCommonMarkdownVariants() {
        let md = """
        Groceries
        * apple
          + pear
        2) two
        - [X] done
        #### small
        _plain_
        ![web](https://example.com/p.png)
        """
        let doc = NoteMarkdown.parse(md)
        XCTAssertEqual(doc.blocks.map(\.kind), [.body, .bulleted, .bulleted, .numbered, .checklist, .subheading, .body, .body])
        XCTAssertEqual(doc.blocks[2].indent, 1)
        XCTAssertTrue(doc.blocks[4].checked)
        XCTAssertEqual(doc.blocks[6].text, "_plain_")
        XCTAssertEqual(doc.blocks[7].runs, [NoteRun("web", link: "https://example.com/p.png")])
    }

    func testUnclosedMarkersStyleToTheEndOfTheLine() {
        let doc = NoteMarkdown.parse("a **b\nc")
        XCTAssertEqual(doc.blocks[0].runs, [NoteRun("a "), NoteRun("b", bold: true)])
        XCTAssertEqual(doc.blocks[1].runs, [NoteRun("c")])
    }

    func testCRLFAndTrailingNewline() {
        let doc = NoteMarkdown.parse("# T\r\nbody\r\n")
        XCTAssertEqual(doc.blocks.map(\.text), ["T", "body"])
    }

    // MARK: Derived text

    func testTitlePreviewAndPlainText() {
        let doc = NoteDocument(blocks: [
            block(.body, []),
            block(.title, [NoteRun("  Trip  ")]),
            NoteBlock(kind: .image, runs: [], attachment: "a.jpg"),
            block(.body, [NoteRun("   ")]),
            block(.checklist, [NoteRun("passport")], checked: true),
            block(.numbered, [NoteRun("x")]),
            block(.bulleted, [NoteRun("y")], indent: 1),
        ])
        XCTAssertEqual(doc.title, "Trip")
        XCTAssertEqual(doc.preview, "passport")
        XCTAssertEqual(doc.attachments, ["a.jpg"])
        XCTAssertEqual(doc.plainText, "\n  Trip  \n[Image]\n   \n☑ passport\n1. x\n\t• y")
        XCTAssertFalse(doc.isEmpty)
        XCTAssertTrue(NoteDocument(blocks: [block(.title, [NoteRun(" ")])]).isEmpty)
        XCTAssertEqual(NoteDocument().title, "")
    }

    func testPlainTextDocumentAndAppend() {
        var doc = NoteDocument.plain("Hello\nworld")
        XCTAssertEqual(doc.blocks.map(\.kind), [.title, .body])
        doc.append(NoteMarkdown.parse("- [ ] milk"))
        XCTAssertEqual(doc.blocks.map(\.kind), [.title, .body, .checklist])
        var empty = NoteDocument()
        empty.append(NoteDocument.plain("x"))
        XCTAssertEqual(empty.blocks.count, 1)
    }

    func testNormalizedMergesRunsAndDropsEmptyOnes() {
        let b = block(.body, [NoteRun("a"), NoteRun(""), NoteRun("b"), NoteRun("c", bold: true), NoteRun("d", bold: true)])
        XCTAssertEqual(NoteDocument(blocks: [b]).normalized().blocks[0].runs, [NoteRun("ab"), NoteRun("cd", bold: true)])
    }

    // MARK: Front matter

    func testFrontMatterRoundTrip() {
        let meta = NoteMeta(id: UUID(uuidString: "6F1C2A7E-0000-4000-8000-000000000001")!, created: at(2026, 12, 10, 10),
                            modified: at(2026, 12, 10, 10, 5), pinned: true, locked: true)
        let text = NoteFileFormat.write(meta: meta, body: "# T\nx")
        XCTAssertEqual(text, """
        ---
        id: 6F1C2A7E-0000-4000-8000-000000000001
        created: 2026-12-10T09:00:00Z
        modified: 2026-12-10T09:05:00Z
        pinned: true
        locked: true
        ---
        # T
        x
        """)
        let read = NoteFileFormat.read(text)
        XCTAssertEqual(read.meta, meta)
        XCTAssertEqual(read.body, "# T\nx")
    }

    func testFrontMatterOptionalAndFailsClosed() {
        let none = NoteFileFormat.read("# Hand made\nbody")
        XCTAssertNil(none.meta.id)
        XCTAssertFalse(none.meta.locked)
        XCTAssertEqual(none.body, "# Hand made\nbody")

        XCTAssertTrue(NoteFileFormat.read("---\nid: x\n# never closed").meta.locked, "unclosed front matter fails closed")
        XCTAssertTrue(NoteFileFormat.read("---\nlocked: yes\n---\nx").meta.locked)
        XCTAssertFalse(NoteFileFormat.read("---\nlocked: false\n---\nx").meta.locked)

        let deleted = NoteMeta(id: UUID(), deletedAt: at(2026, 12, 1), deletedFrom: "Work: Q4")
        let back = NoteFileFormat.read(NoteFileFormat.write(meta: deleted, body: "")).meta
        XCTAssertEqual(back.deletedAt, deleted.deletedAt)
        XCTAssertEqual(back.deletedFrom, "Work: Q4")
    }
}
