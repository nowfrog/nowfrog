import XCTest
@testable import NowfrogCore

/// Records every path the store asks to protect.
final class ProtectionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _paths: [String] = []
    var paths: [String] { lock.withLock { _paths } }
    var protection: JournalProtection {
        JournalProtection { [self] url in
            lock.withLock { _paths.append(url.standardizedFileURL.path) }
        }
    }
    func contains(_ url: URL) -> Bool { paths.contains(url.standardizedFileURL.path) }
}

final class JournalStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock, _ rec: ProtectionRecorder = ProtectionRecorder()) -> JournalStore {
        JournalStore(directory: dir, now: clock.closure, calendar: cal, protection: rec.protection)
    }

    private func draft(_ title: String = "Harbour", text: String = "Cold swim today.", date: Date? = nil) -> JournalDraft {
        JournalDraft(date: date ?? at(2026, 12, 9, 8, 30), title: title, text: text, mood: .pleasant, tags: ["sea"])
    }

    func testCreateWritesMarkdownInYearMonthFolderWithCompleteProtection() async throws {
        let dir = try makeTempDir(self)
        let rec = ProtectionRecorder()
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 9, 0)), rec)
        let e = try await store.create(draft())
        let url = dir.appendingPathComponent("2026/12/\(JournalFile.baseName(e, calendar: cal)).md")
        XCTAssertTrue(fileExists(url))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("title: Harbour"), text)
        XCTAssertTrue(rec.contains(url), "every entry file gets complete file protection")
        XCTAssertTrue(rec.contains(dir), "the Journal folder itself is protected, so new files inherit it")
        XCTAssertTrue(rec.contains(dir.appendingPathComponent("2026/12", isDirectory: true)))

        let again = makeStore(dir, TestClock(Date()))
        let report = await again.load()
        XCTAssertEqual(report.loaded, 1)
        let all = await again.all()
        XCTAssertEqual(all, [e])
    }

    func testDatesAreWholeSecondsAndTitleTrimmed() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9).addingTimeInterval(0.75)))
        let e = try await store.create(draft("  Hi  ", date: at(2026, 12, 9).addingTimeInterval(0.4)))
        XCTAssertEqual(e.title, "Hi")
        XCTAssertEqual(e.date.timeIntervalSince1970, e.date.timeIntervalSince1970.rounded(.down))
        XCTAssertEqual(e.createdAt.timeIntervalSince1970, e.createdAt.timeIntervalSince1970.rounded(.down))
    }

    func testEmptyEntryIsRejected() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        do {
            _ = try await store.create(JournalDraft(date: Date(), title: " ", text: "\n"))
            XCTFail("expected an error")
        } catch LifeStoreError.invalid {}
    }

    func testMovingTheDateMovesFileAndAttachments() async throws {
        let dir = try makeTempDir(self)
        let rec = ProtectionRecorder()
        let store = makeStore(dir, TestClock(at(2026, 12, 9)), rec)
        let e = try await store.create(draft())
        let photo = try await store.addAttachment(Data([1, 2, 3]), kind: .photo, fileExtension: "JPG", to: e.id)
        XCTAssertEqual(photo.fileName, "photo-1.jpg")
        let oldBase = JournalFile.baseName(e, calendar: cal)
        let oldPhoto = dir.appendingPathComponent("2026/12/\(oldBase)/photo-1.jpg")
        XCTAssertTrue(fileExists(oldPhoto))
        XCTAssertTrue(rec.contains(oldPhoto))

        var moved = try await store.entry(e.id)!
        moved.date = at(2026, 11, 20, 21)
        let saved = try await store.update(moved)
        let newBase = JournalFile.baseName(saved, calendar: cal)
        XCTAssertFalse(fileExists(dir.appendingPathComponent("2026/12/\(oldBase).md")))
        XCTAssertFalse(fileExists(oldPhoto))
        XCTAssertTrue(fileExists(dir.appendingPathComponent("2026/11/\(newBase).md")))
        let url = await store.attachmentURL(photo, of: e.id)
        XCTAssertEqual(url?.standardizedFileURL.path, dir.appendingPathComponent("2026/11/\(newBase)/photo-1.jpg").standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: url!), Data([1, 2, 3]))
    }

    func testAttachmentNamesNeverCollideAndRemoveDeletesTheFile() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let e = try await store.create(draft())
        let a = try await store.addAttachment(Data([1]), kind: .photo, fileExtension: "heic", to: e.id)
        let b = try await store.addAttachment(Data([2]), kind: .photo, fileExtension: "jpg", to: e.id)
        let c = try await store.addAttachment(Data([3]), kind: .audio, fileExtension: "m4a", to: e.id)
        XCTAssertEqual([a.fileName, b.fileName, c.fileName], ["photo-1.heic", "photo-2.jpg", "audio-1.m4a"])
        let url = await store.attachmentURL(a, of: e.id)!
        try await store.removeAttachment(a, from: e.id)
        XCTAssertFalse(fileExists(url))
        let d = try await store.addAttachment(Data([4]), kind: .photo, fileExtension: "jpg", to: e.id)
        XCTAssertEqual(d.fileName, "photo-3.jpg")
        let now = try await store.entry(e.id)!
        XCTAssertEqual(now.attachments.map(\.fileName), ["photo-2.jpg", "audio-1.m4a", "photo-3.jpg"])
    }

    func testDeleteMovesEverythingToTrash() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        let e = try await store.create(draft())
        _ = try await store.addAttachment(Data([1]), kind: .photo, fileExtension: "jpg", to: e.id)
        try await store.delete(e.id)
        let base = JournalFile.baseName(e, calendar: cal)
        XCTAssertFalse(fileExists(dir.appendingPathComponent("2026/12/\(base).md")))
        XCTAssertFalse(fileExists(dir.appendingPathComponent("2026/12/\(base)")))
        XCTAssertTrue(fileExists(dir.appendingPathComponent(".trash/\(base).md")))
        XCTAssertTrue(fileExists(dir.appendingPathComponent(".trash/\(base)/photo-1.jpg")))
        let all = await store.all()
        XCTAssertTrue(all.isEmpty)
    }

    func testLoadSkipsBrokenFilesAndProtectsWhatIsThere() async throws {
        let dir = try makeTempDir(self)
        let month = dir.appendingPathComponent("2025/06", isDirectory: true)
        try FileManager.default.createDirectory(at: month, withIntermediateDirectories: true)
        let good = month.appendingPathComponent("2025-06-01 restored.md")
        try "Restored from the backup.".write(to: good, atomically: true, encoding: .utf8)
        try "---\nid: x\n".write(to: month.appendingPathComponent("broken.md"), atomically: true, encoding: .utf8)
        try "ignored".write(to: month.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let rec = ProtectionRecorder()
        let store = makeStore(dir, TestClock(Date()), rec)
        let report = await store.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped.map(\.name), ["2025/06/broken.md"])
        XCTAssertTrue(rec.contains(good), "files restored from R2 or added in Files are protected on load")
        XCTAssertTrue(rec.contains(dir))
    }

    func testCloseForgetsEverythingUntilTheNextLoad() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        _ = try await store.create(draft())
        await store.close()
        let loaded = await store.isLoaded
        XCTAssertFalse(loaded)
        let cached = await store.cachedCount
        XCTAssertEqual(cached, 0)
        let all = await store.all()
        XCTAssertEqual(all.count, 1)
    }

    func testActivityLogHoldsNoContent() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9)))
        var e = try await store.create(draft("Secret title", text: "secret words here"))
        e.text = "even more secret words"
        _ = try await store.update(e)
        try await store.delete(e.id)
        let events = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(events.map(\.kind), [.created, .edited, .deleted])
        XCTAssertEqual(Set(events.map(\.section)), [.journal])
        XCTAssertTrue(events.allSatisfy { $0.title.isEmpty }, "the activity log never carries the entry's words")
        XCTAssertEqual(events.map(\.value), [3, 4, nil])
        let raw = try String(contentsOf: ActivityLog(directory: dir).url, encoding: .utf8)
        XCTAssertFalse(raw.lowercased().contains("secret"))
    }

    func testToggleBookmark() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(at(2026, 12, 9)))
        let e = try await store.create(draft())
        let b = try await store.setBookmarked(e.id, true)
        XCTAssertTrue(b.bookmarked)
    }

    func testSettingsRoundTrip() async throws {
        let dir = try makeTempDir(self)
        let rec = ProtectionRecorder()
        let store = makeStore(dir, TestClock(Date()), rec)
        let defaults = await store.settings()
        XCTAssertEqual(defaults, JournalSettings())
        var s = defaults
        s.reminderEnabled = true
        s.reminderHour = 21
        try await store.saveSettings(s)
        let back = await makeStore(dir, TestClock(Date())).settings()
        XCTAssertEqual(back, s)
        XCTAssertTrue(rec.contains(dir.appendingPathComponent(JournalStore.settingsFileName)))
    }
}

final class JournalScratchTests: XCTestCase {
    func testRecordingsGoToAProtectedHiddenFolderInsideTheJournal() throws {
        let journal = try makeTempDir(self)
        let rec = ProtectionRecorder()
        let url = try JournalScratch.newRecordingURL(in: journal, protection: rec.protection)
        let folder = journal.appendingPathComponent(JournalScratch.folderName, isDirectory: true)
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertTrue(url.lastPathComponent.hasPrefix(JournalScratch.prefix))
        XCTAssertEqual(url.pathExtension, "m4a")
        XCTAssertTrue(fileExists(folder))
        XCTAssertTrue(rec.contains(folder), "the scratch folder has complete protection, so the recording inherits it")
        XCTAssertTrue(JournalScratch.folderName.hasPrefix("."), "hidden: never in the backup, never read as an entry")
    }

    func testSweepRemovesLeftoversHereAndInTheOldTemporaryPlace() throws {
        let journal = try makeTempDir(self)
        let temp = try makeTempDir(self)
        let rec = ProtectionRecorder()
        let left = try JournalScratch.newRecordingURL(in: journal, protection: rec.protection)
        try Data([1]).write(to: left)
        let old = temp.appendingPathComponent("\(JournalScratch.prefix)ABC.m4a")
        try Data([2]).write(to: old)
        let unrelated = temp.appendingPathComponent("other.m4a")
        try Data([3]).write(to: unrelated)
        XCTAssertEqual(JournalScratch.sweep(journal: journal, temporary: temp), 2)
        XCTAssertFalse(fileExists(left))
        XCTAssertFalse(fileExists(old))
        XCTAssertTrue(fileExists(unrelated))
        XCTAssertEqual(JournalScratch.sweep(journal: journal, temporary: temp), 0)
    }
}
