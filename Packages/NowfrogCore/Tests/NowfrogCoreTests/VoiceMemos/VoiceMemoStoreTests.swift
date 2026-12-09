import XCTest
@testable import NowfrogCore

final class VoiceMemoStoreTests: XCTestCase {
    let cal = calendar()

    private func makeStore(_ dir: URL, _ clock: TestClock) -> VoiceMemoStore {
        VoiceMemoStore(directory: dir, now: clock.closure, fileDate: { _ in at(2026, 1, 2, 3) })
    }

    /// A finished recording waiting in the scratch folder, as the recorder leaves it.
    private func recorded(_ store: VoiceMemoStore, bytes: String = "audio") async throws -> URL {
        let url = try await store.newRecordingURL()
        try Data(bytes.utf8).write(to: url)
        return url
    }

    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    // MARK: Recording

    func testRecordingScratchIsHiddenAndSweptAtLaunch() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let url = try await recorded(store)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, ".recording")
        XCTAssertEqual(url.pathExtension, "m4a")
        let swept = await store.sweepRecordings()
        XCTAssertEqual(swept, 1)
        XCTAssertFalse(fileExists(url))
    }

    func testAddRecordingWritesAudioSidecarAndActivity() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        let temp = try await recorded(store)
        let memo = try await store.addRecording(from: temp, recordedAt: at(2026, 12, 9, 9, 30), duration: 90,
                                                levels: [0, 0.5, 1], folder: nil)
        XCTAssertEqual(memo.title, "New Recording")
        XCTAssertEqual(memo.duration, 90)
        XCTAssertEqual(memo.waveform, [0, 128, 255])
        XCTAssertNil(memo.folder)
        XCTAssertFalse(fileExists(temp), "moved, not copied")
        XCTAssertEqual(names(dir), ["New Recording.json", "New Recording.m4a", "activity.jsonl"])
        let json = try String(contentsOf: dir.appendingPathComponent("New Recording.json"), encoding: .utf8)
        XCTAssertTrue(json.contains("\"recordedAt\" : \"2026-12-09T08:30:00Z\""), json)
        XCTAssertTrue(json.contains("\"title\" : \"New Recording\""), json)

        let second = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 10),
                                                  duration: 5, levels: [], folder: nil)
        XCTAssertEqual(second.title, "New Recording 2")
        let all = await store.all()
        XCTAssertEqual(all.map(\.title), ["New Recording 2", "New Recording"], "newest first")

        let log = try await store.activity.read()
        XCTAssertEqual(log.events.map(\.kind), [.recorded, .recorded])
        XCTAssertEqual(log.events.first?.section, .voiceMemos)
        XCTAssertEqual(log.events.first?.value, Decimal(string: "1.5"), "minutes")
        XCTAssertEqual(log.events.first?.itemId, memo.id.uuidString)
    }

    func testLongWaveformsAreStoredAtTheCap() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let levels = (0..<5000).map { Float($0 % 10) / 10 }
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 500, levels: levels, folder: nil)
        XCTAssertEqual(memo.waveform.count, VoiceMemoWaveform.maxStoredPoints)
    }

    func testReloadReadsTheSameMemos() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        _ = try await store.createFolder("Ideas")
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 12.5, levels: [0.2], folder: "Ideas")
        try await store.setTranscript(memo.id, text: "ciao mondo", language: "it-IT")
        try await store.setFavorite(memo.id, true)

        let again = makeStore(dir, clock)
        let report = await again.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped, [])
        let maybe = await again.memo(memo.id)
        let loaded = try XCTUnwrap(maybe)
        XCTAssertEqual(loaded.title, "New Recording")
        XCTAssertEqual(loaded.folder, "Ideas")
        XCTAssertTrue(loaded.favorite)
        XCTAssertEqual(loaded.duration, 12.5)
        XCTAssertTrue(loaded.hasTranscript)
        XCTAssertEqual(loaded.transcriptLanguage, "it-IT")
        let text = await again.transcript(memo.id)
        XCTAssertEqual(text, "ciao mondo")
        let folders = await again.folders()
        XCTAssertEqual(folders, ["Ideas"])
        XCTAssertEqual(names(dir.appendingPathComponent("Ideas")), ["New Recording.json", "New Recording.m4a", "New Recording.txt"])
    }

    // MARK: Files made outside the app

    func testAudioDroppedInFilesIsAdopted() async throws {
        let dir = try makeTempDir(self)
        try Data("x".utf8).write(to: dir.appendingPathComponent("Lecture 3.m4a"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Uni"), withIntermediateDirectories: true)
        try Data("y".utf8).write(to: dir.appendingPathComponent("Uni/Exam.m4a"))
        try Data("note".utf8).write(to: dir.appendingPathComponent("Uni/Exam.txt"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("readme.md"))
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let report = await store.load()
        XCTAssertEqual(report.loaded, 2)
        let all = await store.all()
        XCTAssertEqual(Set(all.map(\.title)), ["Lecture 3", "Exam"])
        let exam = try XCTUnwrap(all.first { $0.title == "Exam" })
        XCTAssertEqual(exam.folder, "Uni")
        XCTAssertEqual(exam.duration, 0, "unknown until the app measures it")
        XCTAssertEqual(exam.recordedAt, at(2026, 1, 2, 3), "the file's date")
        XCTAssertTrue(exam.hasTranscript)
        XCTAssertTrue(fileExists(dir.appendingPathComponent("Uni/Exam.json")), "a sidecar is written so the id stays")

        try await store.setDuration(exam.id, 42, levels: [0.5])
        let again = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        await again.load()
        let reread = await again.memo(exam.id)
        XCTAssertEqual(reread?.duration, 42)
        XCTAssertEqual(reread?.waveform, [128])
    }

    func testBrokenSidecarIsReportedAndTheAudioStillListed() async throws {
        let dir = try makeTempDir(self)
        try Data("x".utf8).write(to: dir.appendingPathComponent("Memo.m4a"))
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("Memo.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("Lonely.json"))
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let report = await store.load()
        XCTAssertEqual(report.loaded, 1)
        XCTAssertEqual(report.skipped.map(\.name), ["Memo.json"])
        let all = await store.all()
        XCTAssertEqual(all.map(\.title), ["Memo"])
        let broken = try String(contentsOf: dir.appendingPathComponent("Memo.json"), encoding: .utf8)
        XCTAssertEqual(broken, "{ not json", "a file it cannot read is never overwritten")
    }

    func testCopiedFilesWithTheSameIdGetANewOne() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: nil)
        let fm = FileManager.default
        try fm.copyItem(at: dir.appendingPathComponent("New Recording.m4a"), to: dir.appendingPathComponent("Copy.m4a"))
        try fm.copyItem(at: dir.appendingPathComponent("New Recording.json"), to: dir.appendingPathComponent("Copy.json"))
        let again = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        await again.load()
        let all = await again.all()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(Set(all.map(\.id)).count, 2)
        XCTAssertTrue(all.contains { $0.id == memo.id })
    }

    // MARK: Editing

    func testRenameMovesAllFilesAndKeepsTheFullTitle() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: nil)
        try await store.setTranscript(memo.id, text: "hi", language: "en-US")
        let renamed = try await store.rename(memo.id, to: "Song: idea / bridge")
        XCTAssertEqual(renamed.title, "Song: idea / bridge")
        XCTAssertEqual(names(dir), ["Song- idea - bridge.json", "Song- idea - bridge.m4a", "Song- idea - bridge.txt", "activity.jsonl"])
        do {
            _ = try await store.rename(memo.id, to: "   ")
            XCTFail("empty title")
        } catch LifeStoreError.invalid {}
        // A second memo asking for the same name gets its own file.
        let other = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                 duration: 3, levels: [], folder: nil)
        _ = try await store.rename(other.id, to: "song- idea - bridge")
        XCTAssertTrue(fileExists(dir.appendingPathComponent("song- idea - bridge 2.m4a")))
        let url = await store.audioURL(other.id)
        XCTAssertEqual(url?.lastPathComponent, "song- idea - bridge 2.m4a")
        let log = try await store.activity.read()
        XCTAssertTrue(log.events.contains { $0.kind == .edited && $0.title == "Song: idea / bridge" })
    }

    func testFoldersCreateMoveRenameAndDelete() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let name = try await store.createFolder("  Band / practice ")
        XCTAssertEqual(name, "Band - practice")
        do {
            _ = try await store.createFolder("band - PRACTICE")
            XCTFail("exists")
        } catch LifeStoreError.invalid {}
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: nil)
        try await store.move(memo.id, toFolder: name)
        XCTAssertEqual(names(dir.appendingPathComponent(name)), ["New Recording.json", "New Recording.m4a"])
        var current = await store.memo(memo.id)
        XCTAssertEqual(current?.folder, name)

        try await store.renameFolder(name, to: "Band")
        current = await store.memo(memo.id)
        XCTAssertEqual(current?.folder, "Band")
        let folders = await store.folders()
        XCTAssertEqual(folders, ["Band"])

        try await store.move(memo.id, toFolder: nil)
        XCTAssertEqual(names(dir), ["Band", "New Recording.json", "New Recording.m4a", "activity.jsonl"])

        try await store.move(memo.id, toFolder: "Band")
        try await store.deleteFolder("Band")
        let after = await store.folders()
        XCTAssertEqual(after, [])
        let all = await store.all()
        XCTAssertEqual(all, [])
        let deleted = await store.recentlyDeleted()
        XCTAssertEqual(deleted.map(\.id), [memo.id], "a folder's recordings go to Recently Deleted")
    }

    func testDeleteRestoreAndErase() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 12, 9, 10))
        let store = makeStore(dir, clock)
        _ = try await store.createFolder("Ideas")
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: "Ideas")
        try await store.setTranscript(memo.id, text: "secret plan", language: "en-US")
        try await store.delete(memo.id)
        XCTAssertEqual(names(dir.appendingPathComponent("Ideas")), [], "out of the visible folder (and of the backup)")
        var deleted = await store.recentlyDeleted()
        XCTAssertEqual(deleted.first?.deletedAt, at(2026, 12, 9, 10))
        var items = await store.searchItems()
        XCTAssertEqual(items, [], "deleted memos are not searchable")

        // survives a reload
        let again = makeStore(dir, clock)
        await again.load()
        deleted = await again.recentlyDeleted()
        XCTAssertEqual(deleted.map(\.id), [memo.id])

        let restored = try await again.restore(memo.id)
        XCTAssertEqual(restored.folder, "Ideas")
        XCTAssertNil(restored.deletedAt)
        XCTAssertEqual(names(dir.appendingPathComponent("Ideas")), ["New Recording.json", "New Recording.m4a", "New Recording.txt"])
        items = await again.searchItems()
        XCTAssertEqual(items.count, 1)

        try await again.delete(memo.id)
        try await again.erase(memo.id)
        deleted = await again.recentlyDeleted()
        XCTAssertEqual(deleted, [])
        let hidden = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".deleted").path)) ?? []
        XCTAssertEqual(hidden, [])
    }

    func testRestoreIntoAFolderThatIsGoneRecreatesIt() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        _ = try await store.createFolder("Old")
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: "Old")
        try await store.deleteFolder("Old")
        let restored = try await store.restore(memo.id)
        XCTAssertEqual(restored.folder, "Old")
        let folders = await store.folders()
        XCTAssertEqual(folders, ["Old"])
    }

    func testExpiredRecentlyDeletedArePurged() async throws {
        let dir = try makeTempDir(self)
        let clock = TestClock(at(2026, 11, 1, 10))
        let store = makeStore(dir, clock)
        let old = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 11, 1, 9),
                                               duration: 3, levels: [], folder: nil)
        try await store.delete(old.id)
        clock.now = at(2026, 11, 25, 10)
        let recent = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 11, 25, 9),
                                                  duration: 3, levels: [], folder: nil)
        try await store.delete(recent.id)
        clock.now = at(2026, 12, 9, 10)
        let purged = await store.purgeExpired(after: 30)
        XCTAssertEqual(purged, 1)
        let deleted = await store.recentlyDeleted()
        XCTAssertEqual(deleted.map(\.id), [recent.id])
        let none = await store.purgeExpired(after: 0)
        XCTAssertEqual(none, 0, "0 days = keep forever")
    }

    func testReplaceAudioAfterTrimDropsTheStaleTranscript() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let memo = try await store.addRecording(from: try await recorded(store, bytes: "long"), recordedAt: at(2026, 12, 9, 9),
                                                duration: 60, levels: [0.1, 0.2], folder: nil)
        try await store.setTranscript(memo.id, text: "all of it", language: "en-US")
        let trimmed = try await store.newRecordingURL()
        try Data("short".utf8).write(to: trimmed)
        let updated = try await store.replaceAudio(memo.id, with: trimmed, duration: 20, levels: [0.9])
        XCTAssertEqual(updated.duration, 20)
        XCTAssertEqual(updated.waveform, [230])
        XCTAssertFalse(updated.hasTranscript)
        XCTAssertNotNil(updated.editedAt)
        let audioURL = await store.audioURL(memo.id)
        let audio = try Data(contentsOf: XCTUnwrap(audioURL))
        XCTAssertEqual(String(decoding: audio, as: UTF8.self), "short")
        XCTAssertFalse(fileExists(trimmed))
        XCTAssertFalse(fileExists(dir.appendingPathComponent("New Recording.txt")))
    }

    func testDuplicateCopiesEverything() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 3, levels: [], folder: nil)
        try await store.setTranscript(memo.id, text: "hello", language: "en-US")
        let copy = try await store.duplicate(memo.id)
        XCTAssertNotEqual(copy.id, memo.id)
        XCTAssertEqual(copy.title, "New Recording copy")
        XCTAssertEqual(copy.recordedAt, memo.recordedAt)
        let text = await store.transcript(copy.id)
        XCTAssertEqual(text, "hello")
    }

    func testMissingMemoThrowsNotFound() async throws {
        let store = makeStore(try makeTempDir(self), TestClock(Date()))
        do {
            _ = try await store.rename(UUID(), to: "x")
            XCTFail("expected an error")
        } catch LifeStoreError.notFound {}
    }

    // MARK: Search

    func testSearchItemsCarryTitleFolderDurationAndTranscript() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        _ = try await store.createFolder("Ideas")
        let memo = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                                duration: 75, levels: [], folder: "Ideas")
        try await store.setTranscript(memo.id, text: "something like Kate Bush", language: "en-US")
        let items = await store.searchItems()
        XCTAssertEqual(items, [SearchItem(id: "voiceMemos:\(memo.id.uuidString)", section: .voiceMemos, title: "New Recording",
                                          subtitle: "Ideas · 1:15", body: "something like Kate Bush", date: at(2026, 12, 9, 9))])

        let index = SearchIndex()
        await index.replace(section: .voiceMemos, items: items)
        let found = await index.search("kate")
        XCTAssertEqual(found.first?.items.first?.id, "voiceMemos:\(memo.id.uuidString)")
    }

    func testQueryFiltersByScopeAndText() async throws {
        let a = VoiceMemo(id: UUID(), title: "Guitar riff", recordedAt: at(2026, 12, 1), duration: 3, folder: "Music", favorite: true)
        let b = VoiceMemo(id: UUID(), title: "Shopping", recordedAt: at(2026, 12, 2), duration: 3, folder: nil, favorite: false)
        let c = VoiceMemo(id: UUID(), title: "Call notes", recordedAt: at(2026, 12, 3), duration: 3, folder: "Work", favorite: false)
        let memos = [a, b, c]
        let transcripts = [c.id: "Talked about the città budget"]
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .all, text: "", transcripts: transcripts).map(\.title),
                       ["Call notes", "Shopping", "Guitar riff"])
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .favorites, text: "", transcripts: transcripts), [a])
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .folder("Work"), text: "", transcripts: transcripts), [c])
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .all, text: "citta", transcripts: transcripts), [c], "accent-insensitive, transcripts too")
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .all, text: "GUITAR", transcripts: transcripts), [a])
        XCTAssertEqual(VoiceMemoQuery.filter(memos, scope: .all, text: "music", transcripts: transcripts), [a], "folder names match")
    }

    // MARK: Settings

    func testSettingsRoundTripWithDefaults() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        var settings = await store.settings()
        XCTAssertEqual(settings, VoiceMemoSettings())
        XCTAssertTrue(settings.autoTranscribe)
        XCTAssertEqual(settings.keepDeletedDays, 30)
        settings.autoTranscribe = false
        settings.language = "it-IT"
        try await store.saveSettings(settings)
        let again = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let reread = await again.settings()
        XCTAssertEqual(reread, settings)
        // tolerant of hand edits
        try Data("{\"language\":\"en-GB\"}".utf8).write(to: dir.appendingPathComponent("settings.json"))
        let third = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let partial = await third.settings()
        XCTAssertEqual(partial, VoiceMemoSettings(autoTranscribe: true, language: "en-GB", keepDeletedDays: 30))
    }

    // MARK: Today

    func testTodayHasALastMemoCardThatSlotsInForOldPreferences() throws {
        XCTAssertEqual(TodayCard.voiceMemos.section, .voiceMemos)
        XCTAssertEqual(TodayCard.voiceMemos.title, "Voice Memos")
        let saved = Data("{\"version\":1,\"order\":[\"lifeClock\",\"subscriptions\",\"calendar\"]}".utf8)
        let prefs = try JSONFileStore.makeDecoder().decode(TodayPreferences.self, from: saved)
        let i = try XCTUnwrap(prefs.order.firstIndex(of: .voiceMemos))
        XCTAssertEqual(prefs.order[i - 1], .subscriptions, "after the card it follows by default")
    }

    func testChangesStreamSendsSnapshots() async throws {
        let dir = try makeTempDir(self)
        let store = makeStore(dir, TestClock(at(2026, 12, 9, 10)))
        let stream = await store.changes()
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.memos, [])
        _ = try await store.addRecording(from: try await recorded(store), recordedAt: at(2026, 12, 9, 9),
                                         duration: 3, levels: [], folder: nil)
        let second = await iterator.next()
        XCTAssertEqual(second?.memos.count, 1)
    }
}
