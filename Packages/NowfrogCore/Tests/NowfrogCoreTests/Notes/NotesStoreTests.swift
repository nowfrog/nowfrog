import XCTest
@testable import NowfrogCore

final class NotesStoreTests: XCTestCase {
    private func makeStore(_ dir: URL, _ clock: TestClock) -> NotesStore {
        NotesStore(directory: dir, now: clock.closure)
    }

    private func doc(_ markdown: String) -> NoteDocument { NoteMarkdown.parse(markdown) }

    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    // MARK: Creating and saving

    func testCreateWritesMarkdownWithFrontMatterAndLogsActivity() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        let note = try await store.create(doc("# Shopping\n- [ ] milk\n"), folder: nil)
        XCTAssertEqual(note.title, "Shopping")
        XCTAssertEqual(note.preview, "milk")
        XCTAssertTrue(note.hasChecklist)
        XCTAssertEqual(names(dir), ["Shopping.md", "activity.jsonl"])
        let text = try read(dir.appendingPathComponent("Shopping.md"))
        XCTAssertEqual(text, "---\nid: \(note.id.uuidString)\ncreated: 2026-12-10T09:00:00Z\nmodified: 2026-12-10T09:00:00Z\n---\n# Shopping\n- [ ] milk\n")
        let log = try await store.activity.read()
        XCTAssertEqual(log.events.map(\.kind), [.created])
        XCTAssertEqual(log.events.first?.section, .notes)

        let again = try await store.create(doc("# Shopping\n"), folder: nil)
        XCTAssertEqual(again.fileBase, "Shopping 2")
        let untitled = try await store.create(NoteDocument(blocks: [NoteBlock(kind: .image, attachment: "a.jpg")]), folder: nil)
        XCTAssertEqual(untitled.fileBase, "New Note")
    }

    func testSaveRenamesFileWhenTitleChangesAndUpdatesModified() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        let note = try await store.create(doc("# Draft\nx\n"), folder: nil)
        clock.now = clock.now.addingTimeInterval(60)
        let unchanged = try await store.save(note.id, document: doc("# Draft\nx\n"))
        XCTAssertEqual(unchanged.modifiedAt, note.modifiedAt, "saving the same text changes nothing")
        let saved = try await store.save(note.id, document: doc("# Final: v2\nx\n"))
        XCTAssertEqual(saved.title, "Final: v2")
        XCTAssertEqual(saved.fileBase, "Final- v2")
        XCTAssertEqual(saved.modifiedAt, at(2026, 12, 10, 10, 1))
        XCTAssertEqual(saved.createdAt, note.createdAt)
        XCTAssertEqual(names(dir), ["Final- v2.md", "activity.jsonl"])
        let stored = await store.document(note.id)
        XCTAssertEqual(stored, doc("# Final: v2\nx\n"))
        let log = try await store.activity.read()
        XCTAssertEqual(log.events.map(\.kind), [.created], "the first hour of typing is the creation")
        clock.now = clock.now.addingTimeInterval(3600)
        _ = try await store.save(note.id, document: doc("# Final: v2\ny\n"))
        _ = try await store.save(note.id, document: doc("# Final: v2\nz\n"))
        let log2 = try await store.activity.read()
        XCTAssertEqual(log2.events.map(\.kind), [.created, .edited], "edits are logged once an hour per note")
    }

    func testReloadReadsEverythingBack() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        _ = try await store.createFolder("Work")
        let a = try await store.create(doc("# A\n**bold**\n"), folder: "Work")
        try await store.setPinned(a.id, true)
        let b = try await store.create(doc("# B\n"), folder: nil)
        try await store.setLocked(b.id, true)
        let text = try read(dir.appendingPathComponent("Work/A.md"))
        XCTAssertTrue(text.contains("pinned: true"), text)

        let fresh = makeStore(dir, clock)
        let report = await fresh.load()
        XCTAssertEqual(report.loaded, 2)
        let snap = await fresh.snapshot()
        XCTAssertEqual(snap.folders, ["Work"])
        let ra = try XCTUnwrap(snap.notes.first { $0.id == a.id })
        XCTAssertEqual(ra.folder, "Work")
        XCTAssertTrue(ra.pinned)
        XCTAssertTrue(try XCTUnwrap(snap.notes.first { $0.id == b.id }).locked)
        let docA = await fresh.document(a.id)
        XCTAssertEqual(docA, doc("# A\n**bold**\n"))
    }

    func testAdoptsHandMadeFilesAndFailsClosed() async throws {
        let dir = try makeTempDir(self)
        try "Groceries\n- eggs".write(to: dir.appendingPathComponent("list.md"), atomically: true, encoding: .utf8)
        try "---\nid: nope\n# broken".write(to: dir.appendingPathComponent("odd.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("_Attachments/x"), withIntermediateDirectories: true)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        await store.load()
        let snap = await store.snapshot()
        XCTAssertEqual(snap.folders, [], "the attachments folder is not a notes folder")
        XCTAssertEqual(Set(snap.notes.map(\.title)), ["Groceries", "---"])
        let adopted = try XCTUnwrap(snap.notes.first { $0.title == "Groceries" })
        XCTAssertFalse(adopted.locked)
        XCTAssertTrue(try read(dir.appendingPathComponent("list.md")).hasPrefix("---\nid: \(adopted.id.uuidString)\n"))
        let odd = try XCTUnwrap(snap.notes.first { $0.title != "Groceries" })
        XCTAssertTrue(odd.locked, "front matter that never closes reads as locked")
        XCTAssertEqual(try read(dir.appendingPathComponent("odd.md")), "---\nid: nope\n# broken", "left untouched")
        let again = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        await again.load()
        let oddAgain = await again.snapshot().notes.first { $0.locked }
        XCTAssertEqual(oddAgain?.id, odd.id, "a stable id across launches")
    }

    func testCopiedFileGetsItsOwnID() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let n = try await store.create(doc("# Orig\n"), folder: nil)
        try FileManager.default.copyItem(at: dir.appendingPathComponent("Orig.md"), to: dir.appendingPathComponent("Orig copy.md"))
        let fresh = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        await fresh.load()
        let ids = await fresh.snapshot().notes.map(\.id)
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertTrue(ids.contains(n.id))
    }

    // MARK: Folders, deleting

    func testFoldersMoveAndRecentlyDeleted() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        _ = try await store.createFolder("Home")
        await XCTAssertThrowsErrorAsync(try await store.createFolder("home"))
        await XCTAssertThrowsErrorAsync(try await store.createFolder("_attachments"))
        let n = try await store.create(doc("# Plan\n"), folder: nil)
        try await store.move(n.id, toFolder: "Home")
        XCTAssertEqual(names(dir.appendingPathComponent("Home")), ["Plan.md"])
        try await store.renameFolder("Home", to: "House")
        let moved = await store.note(n.id)
        XCTAssertEqual(moved?.folder, "House")

        try await store.delete(n.id)
        var snap = await store.snapshot()
        XCTAssertTrue(snap.notes.isEmpty)
        XCTAssertEqual(snap.deleted.map(\.id), [n.id])
        XCTAssertEqual(names(dir.appendingPathComponent("House")), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".deleted/\(n.id.uuidString).md").path))

        // survives a relaunch, then comes back to its folder
        let fresh = makeStore(dir, clock)
        await fresh.load()
        let v1 = await fresh.snapshot().deleted.map(\.id)
        XCTAssertEqual(v1, [n.id])
        let back = try await fresh.restore(n.id)
        XCTAssertEqual(back.folder, "House")
        XCTAssertEqual(names(dir.appendingPathComponent("House")), ["Plan.md"])

        try await fresh.deleteFolder("House")
        snap = await fresh.snapshot()
        XCTAssertEqual(snap.folders, [])
        XCTAssertEqual(snap.deleted.count, 1)
    }

    func testPurgeAfterThirtyDaysRemovesFileAndAttachments() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 1, 10))
        let store = makeStore(dir, clock)
        let n = try await store.create(doc("# Pic\n"), folder: nil)
        let name = try await store.addAttachment(to: n.id, data: Data([1, 2, 3]), name: "photo.jpg")
        XCTAssertEqual(name, "photo.jpg")
        let second = try await store.addAttachment(to: n.id, data: Data([4]), name: "photo.jpg")
        XCTAssertEqual(second, "photo 2.jpg")
        let attachments = dir.appendingPathComponent("_Attachments/\(n.id.uuidString)")
        XCTAssertEqual(names(attachments), ["photo 2.jpg", "photo.jpg"])
        try await store.delete(n.id)
        clock.now = clock.now.addingTimeInterval(29 * 86_400)
        let v2 = await store.purgeExpired(after: 30)
        XCTAssertEqual(v2, 0)
        clock.now = clock.now.addingTimeInterval(86_400)
        let v3 = await store.purgeExpired(after: 30)
        XCTAssertEqual(v3, 1)
        let v4 = await store.snapshot().deleted.isEmpty
        XCTAssertTrue(v4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachments.path))
    }

    func testAttachmentPathsStayInsideTheNotesFolder() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 1, 10)))
        let id = UUID()
        let folder = await store.attachmentsDirectory(id)
        for bad in ["../x", "a/b", "..\\x", ".hidden", "..", "../../secret.txt"] {
            let url = await store.attachmentURL(id, name: bad)
            XCTAssertNil(url, bad)
        }
        let ok = await store.attachmentURL(id, name: "photo 1.jpg")
        XCTAssertEqual(ok?.deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path)
        // Imports never write outside the note's folder either.
        let a = try await store.addAttachment(to: id, data: Data([1]), name: "../../evil.txt")
        let b = try await store.addAttachment(to: id, data: Data([1]), name: "..")
        let c = try await store.addAttachment(to: id, data: Data([1]), name: ".secret")
        for name in [a, b, c] {
            XCTAssertNotNil(NoteMarkdown.safeAttachmentName(name), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil.txt").path))
    }

    func testPruneAttachmentsKeepsOnlyThoseInTheNote() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 1, 10)))
        let n = try await store.create(doc("# Pic\n"), folder: "")
        let keep = try await store.addAttachment(to: n.id, data: Data([1]), name: "keep.png")
        _ = try await store.addAttachment(to: n.id, data: Data([2]), name: "drop.png")
        var d = doc("# Pic\n")
        d.blocks.append(NoteBlock(kind: .image, attachment: keep))
        _ = try await store.save(n.id, document: d)
        await store.pruneAttachments(n.id)
        XCTAssertEqual(names(dir.appendingPathComponent("_Attachments/\(n.id.uuidString)")), ["keep.png"])
        let text = try read(dir.appendingPathComponent("Pic.md"))
        XCTAssertTrue(text.hasSuffix("![keep.png](_Attachments/\(n.id.uuidString)/keep.png)\n"), text)
    }

    // MARK: Privacy

    func testSearchItemsHideLockedNotes() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let open = try await store.create(doc("# Recipes\nflour and sugar\n"), folder: nil)
        let secret = try await store.create(doc("# Bank PIN\n1234\n"), folder: nil)
        try await store.setLocked(secret.id, true)
        let items = await store.searchItems()
        let o = try XCTUnwrap(items.first { $0.id == "notes:\(open.id.uuidString)" })
        XCTAssertEqual(o.title, "Recipes")
        XCTAssertTrue(o.body.contains("flour"))
        let s = try XCTUnwrap(items.first { $0.id == "notes:\(secret.id.uuidString)" })
        XCTAssertEqual(s.title, "Locked note")
        XCTAssertEqual(s.body, "")
        XCTAssertFalse(s.subtitle.contains("1234"))
        let snap = await store.snapshot()
        XCTAssertNil(snap.texts[secret.id], "the list's search text holds nothing of a locked note")
        XCTAssertEqual(SearchRoutes.route(searchID: o.id), .note(open.id))
        let log = try await store.activity.read()
        XCTAssertFalse(log.events.contains { $0.title.contains("PIN") && $0.kind != .created }, "after locking, activity uses no title")
    }

    func testLockedNoteActivityHasNoTitle() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        let n = try await store.create(doc("# Diary of a secret\n"), folder: nil)
        try await store.setLocked(n.id, true)
        clock.now = clock.now.addingTimeInterval(7200)
        _ = try await store.save(n.id, document: doc("# Diary of a secret\nmore\n"))
        try await store.delete(n.id)
        let events = try await store.activity.read().events
        XCTAssertEqual(events.map(\.kind), [.created, .edited, .deleted])
        XCTAssertEqual(events.dropFirst().map(\.title), ["Locked note", "Locked note"])
    }

    // MARK: Appending, Claude's inbox

    func testAppendAndInbox() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 10, 10))
        let store = makeStore(dir, clock)
        let n = try await store.create(doc("# Groceries\n- [ ] milk\n"), folder: nil)
        _ = try await store.append(n.id, NoteMarkdown.parse("- [ ] eggs"))
        let d = await store.document(n.id)
        XCTAssertEqual(d?.blocks.map(\.text), ["Groceries", "milk", "eggs"])

        let locked = try await store.create(doc("# Secret\n"), folder: nil)
        try await store.setLocked(locked.id, true)
        let ops = [
            NotesInboxOp(id: "1", op: "create", title: "Ideas", text: "- one\n- two", folder: "Claude", noteId: nil),
            NotesInboxOp(id: "2", op: "append", title: "Groceries", text: "bread", folder: nil, noteId: n.id.uuidString),
            NotesInboxOp(id: "3", op: "append", title: "Secret", text: "leak", folder: nil, noteId: locked.id.uuidString),
            NotesInboxOp(id: "4", op: "explode", title: nil, text: nil, folder: nil, noteId: nil),
            NotesInboxOp(id: "5", op: "append", title: "Groceries", text: "jam", folder: nil, noteId: nil, path: "Groceries.md"),
        ]
        let done = await store.applyInbox(ops)
        XCTAssertEqual(done, ["1", "2", "3", "4", "5"])
        let snap = await store.snapshot()
        XCTAssertEqual(snap.folders, ["Claude"])
        let ideas = try XCTUnwrap(snap.notes.first { $0.title == "Ideas" })
        XCTAssertEqual(ideas.folder, "Claude")
        let ideasDoc = await store.document(ideas.id)
        XCTAssertEqual(ideasDoc?.blocks.map(\.kind), [.title, .bulleted, .bulleted])
        let v5 = await store.document(n.id)?.blocks.last?.text
        XCTAssertEqual(v5, "jam", "by its file when the backup had no id")
        let v6 = await store.document(locked.id)?.blocks.map(\.text)
        XCTAssertEqual(v6, ["Secret"], "a locked note is never changed from outside")
        XCTAssertNotNil(snap.notes.first { $0.title == "Secret" && !$0.locked }, "the text went into a new note instead")

        let decoded = try JSONDecoder().decode(NotesInbox.self, from: Data(#"{"ops":[{"id":"a","op":"create","title":"T","addedAt":"2026-12-10T09:00:00Z"}]}"#.utf8))
        XCTAssertEqual(decoded.ops.first?.title, "T")
    }

    func testPullInboxAppliesAndAcknowledges() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let worker = MockTransport { req in
            switch (req.method, req.url.path) {
            case ("GET", "/notes/inbox"):
                return MockTransport.json(200, #"{"ops":[{"id":"op1","op":"create","title":"From Claude","text":"- [ ] a","addedAt":"2026-12-10T09:00:00Z"}]}"#)
            case ("POST", "/notes/inbox/ack"): return MockTransport.json(200, #"{"ops":[]}"#)
            default: return MockTransport.json(404, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: worker)
        let n = try await store.pullInbox(api)
        XCTAssertEqual(n, 1)
        let titles = await store.snapshot().notes.map(\.title)
        XCTAssertEqual(titles, ["From Claude"])
        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/notes/inbox/ack" })
        let acked = try JSONSerialization.jsonObject(with: XCTUnwrap(ack.body)) as? [String: [String]]
        XCTAssertEqual(acked?["ids"], ["op1"])
    }

    func testSharedFileGoesIntoANoteOrANewOne() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 13, 10)))
        let src = try makeTempDir(self)
        let pdf = src.appendingPathComponent("Ticket.pdf")
        try Data("pdf".utf8).write(to: pdf)
        let jpg = src.appendingPathComponent("IMG_1.JPG")
        try Data("jpg".utf8).write(to: jpg)

        // nothing picked: a new note named after the file, the file as an attachment line
        let made = try await store.attachShared(pdf, name: "Ticket.pdf", to: nil, newTitle: nil)
        XCTAssertEqual(made.title, "Ticket")
        let madeRaw = await store.document(made.id)
        let madeDoc = try XCTUnwrap(madeRaw)
        XCTAssertEqual(madeDoc.blocks.last?.kind, .attachment)
        XCTAssertEqual(madeDoc.attachments, ["Ticket.pdf"])
        let madeDir = await store.attachmentsDirectory(made.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: madeDir.appendingPathComponent("Ticket.pdf").path))

        // a new note with a name typed in the sheet
        let named = try await store.attachShared(pdf, name: "Ticket.pdf", to: nil, newTitle: "Trip")
        XCTAssertEqual(named.title, "Trip")

        // an existing note: appended at the end, pictures inline
        let n = try await store.create(doc("# Ideas\nfirst\n"), folder: nil)
        let after = try await store.attachShared(jpg, name: "IMG_1.JPG", to: n.id, newTitle: nil)
        XCTAssertEqual(after.id, n.id)
        let dRaw = await store.document(n.id)
        let d = try XCTUnwrap(dRaw)
        XCTAssertEqual(d.title, "Ideas")
        XCTAssertEqual(d.blocks.last?.kind, .image)
        XCTAssertEqual(d.attachments, ["IMG_1.JPG"])

        // a locked note takes nothing
        try await store.setLocked(n.id, true)
        do {
            _ = try await store.attachShared(pdf, name: "Ticket.pdf", to: n.id, newTitle: nil)
            XCTFail("a locked note must refuse")
        } catch {}
        let stillRaw = await store.document(n.id)
        let still = try XCTUnwrap(stillRaw)
        XCTAssertEqual(still.attachments, ["IMG_1.JPG"])
    }

    func testDiscardIfEmpty() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let n = try await store.create(doc("# x\n"), folder: nil)
        let kept = await store.discardIfEmpty(n.id)
        XCTAssertFalse(kept)
        _ = try await store.save(n.id, document: NoteDocument())
        let gone = await store.discardIfEmpty(n.id)
        XCTAssertTrue(gone)
        XCTAssertEqual(names(dir), ["activity.jsonl"])
        let snap = await store.snapshot()
        XCTAssertTrue(snap.notes.isEmpty && snap.deleted.isEmpty)
    }

    func testSettingsPersist() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let v7 = await store.settings()
        XCTAssertEqual(v7, NotesSettings())
        try await store.saveSettings(NotesSettings(sort: .title, groupByDate: false, keepDeletedDays: 30))
        let fresh = makeStore(dir, TestClock(at(2026, 12, 10, 10)))
        let v8 = await fresh.settings().sort
        XCTAssertEqual(v8, .title)
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {}
}
