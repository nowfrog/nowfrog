import XCTest
@testable import NowfrogCore

final class ShareInboxTests: XCTestCase {
    private func inbox() throws -> ShareInbox {
        ShareInbox(directory: try makeTempDir(self).appendingPathComponent("Inbox", isDirectory: true))
    }

    func testFilesTextsAndLinksComeBackOldestFirst() throws {
        let box = try inbox()
        let source = try makeTempDir(self).appendingPathComponent("IMG_1.JPG")
        try Data([1, 2, 3]).write(to: source)
        let t0 = Date(timeIntervalSince1970: 1_000)
        try box.addFile(at: source, move: false, filename: "IMG_1.JPG", kind: .image, destination: .smileAI, origin: .shareSheet, at: t0)
        try box.addText("Buy milk", destination: .reminders, origin: .shareSheet, at: t0.addingTimeInterval(1))
        try box.addLink(URL(string: "https://example.com/feed")!, title: "Blog", destination: .rss, origin: .shortcuts,
                        at: t0.addingTimeInterval(2))
        let entries = box.entries()
        XCTAssertEqual(entries.map(\.meta.destination), [.smileAI, .reminders, .rss])
        XCTAssertEqual(entries[0].file.map { try? Data(contentsOf: $0) }, Data([1, 2, 3]))
        XCTAssertEqual(entries[0].file?.lastPathComponent, "IMG_1.JPG")
        XCTAssertEqual(entries[0].meta.kind, .image)
        XCTAssertEqual(entries[1].meta.text, "Buy milk")
        XCTAssertNil(entries[1].file)
        XCTAssertEqual(entries[2].meta.url, "https://example.com/feed")
        XCTAssertEqual(entries[2].meta.title, "Blog")
        XCTAssertEqual(entries[2].meta.origin, .shortcuts)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "copied, not moved")
    }

    func testSmileAIFolderTravelsWithTheEntryAndOldEntriesHaveNone() throws {
        let box = try inbox()
        let source = try makeTempDir(self).appendingPathComponent("clip.mov")
        try Data([1]).write(to: source)
        let t0 = Date(timeIntervalSince1970: 1_000)
        try box.addFile(at: source, move: false, filename: "clip.mov", kind: .video, destination: .smileAI, origin: .shareSheet,
                        smileFolder: .tiky, at: t0)
        try box.addData(Data([2]), filename: "b.mov", kind: .video, destination: .smileAI, origin: .shortcuts,
                        smileFolder: .ai, at: t0.addingTimeInterval(1))
        try box.addFile(at: source, move: false, filename: "c.mov", kind: .video, destination: .smileAI, origin: .shareSheet,
                        at: t0.addingTimeInterval(2))
        XCTAssertEqual(box.entries().map(\.meta.smileFolder), [.tiky, .ai, nil])

        // an item.json written before the field existed
        let old = box.directory.appendingPathComponent("legacy1", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data([3]).write(to: old.appendingPathComponent("d.mov"))
        let json = #"{"kind":"video","destination":"smileai","filename":"d.mov","origin":"shareSheet","addedAt":"2030-01-01T00:00:00Z","attempts":0}"#
        try Data(json.utf8).write(to: old.appendingPathComponent("item.json"))
        let legacy = try XCTUnwrap(box.entries().first { $0.id == "legacy1" })
        XCTAssertNil(legacy.meta.smileFolder)
    }

    func testTheTargetTravelsWithTheEntryAndCanBeSetLater() throws {
        let box = try inbox()
        let source = try makeTempDir(self).appendingPathComponent("Emerald.sav")
        try Data([7]).write(to: source)
        let t0 = Date(timeIntervalSince1970: 1_000)
        let zelda = ShareTarget(id: "g1", title: "Zelda", role: .save, replaceConfirmed: true)
        try box.addFile(at: source, move: false, filename: "Emerald.sav", kind: .gameSave, destination: .games, origin: .shareSheet,
                        target: zelda, at: t0)
        try box.addData(Data([8]), filename: "b.srm", kind: .gameSave, destination: .games, origin: .shortcuts,
                        at: t0.addingTimeInterval(1))
        var entries = box.entries()
        XCTAssertEqual(entries[0].meta.target, zelda)
        XCTAssertEqual(entries[0].meta.kind, .gameSave)
        XCTAssertNil(entries[1].meta.target, "Shortcuts picks no game: the app asks")
        try box.recordAttempt(entries[1], note: "pick the game")
        entries = box.entries()
        let new = try XCTUnwrap(ShareTarget.new("Metroid", role: .save))
        try box.setTarget(entries[1], new)
        entries = box.entries()
        XCTAssertEqual(entries[1].meta.target, new)
        XCTAssertNil(entries[1].meta.lastProblem)

        // an entry written by an older version has no "target" key
        let folder = box.directory.appendingPathComponent("old-entry", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = #"{"kind":"text","destination":"reminders","text":"x","origin":"shareSheet","addedAt":"2026-01-01T00:00:00Z","attempts":0}"#
        try Data(json.utf8).write(to: folder.appendingPathComponent("item.json"))
        XCTAssertNil(box.entries().first { $0.id == "old-entry" }?.meta.target)
        XCTAssertNotNil(box.entries().first { $0.id == "old-entry" })
    }

    func testMovingTakesTheFileAway() throws {
        let box = try inbox()
        let source = try makeTempDir(self).appendingPathComponent("a.pdf")
        try Data("pdf".utf8).write(to: source)
        try box.addFile(at: source, move: true, filename: "a.pdf", kind: .pdf, destination: .books, origin: .shareSheet)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(box.entries().count, 1)
    }

    func testAnEntryWithoutItsJSONIsUnfinishedAndIgnored() throws {
        let box = try inbox()
        let half = box.directory.appendingPathComponent("abc", isDirectory: true)
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        try Data([1]).write(to: half.appendingPathComponent("x.jpg"))
        XCTAssertTrue(box.entries().isEmpty)
    }

    func testUnsafeNamesAreCleaned() throws {
        let box = try inbox()
        let source = try makeTempDir(self).appendingPathComponent("s.jpg")
        try Data([9]).write(to: source)
        try box.addFile(at: source, move: false, filename: "../../evil/..jpg", kind: .image, destination: .smileAI, origin: .shareSheet)
        try box.addFile(at: source, move: false, filename: "", kind: .image, destination: .smileAI, origin: .shareSheet)
        for e in box.entries() {
            let name = try XCTUnwrap(e.file?.lastPathComponent)
            XCTAssertFalse(name.hasPrefix("."), name)
            XCTAssertFalse(name.contains("/"), name)
            XCTAssertEqual(e.file?.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path,
                           box.directory.standardizedFileURL.path)
        }
        XCTAssertEqual(ShareInbox.safeName("../../evil/photo.jpg", fallbackExt: "jpg"), "photo.jpg")
        XCTAssertEqual(ShareInbox.safeName("", fallbackExt: "jpg"), "file.jpg")
        XCTAssertEqual(ShareInbox.safeName("..", fallbackExt: "pdf"), "file.pdf")
        XCTAssertEqual(ShareInbox.safeName("a:b?.pdf", fallbackExt: "pdf"), "a_b_.pdf")
        XCTAssertEqual(ShareInbox.safeName("Città.epub", fallbackExt: "epub"), "Città.epub")
    }

    func testRemoveAndAttempts() throws {
        let box = try inbox()
        try box.addText("a", destination: .reminders, origin: .shareSheet, at: Date(timeIntervalSince1970: 10))
        try box.addText("b", destination: .socialQueue, origin: .shareSheet, at: Date(timeIntervalSince1970: 20))
        var entries = box.entries()
        try box.recordAttempt(entries[0], note: "offline")
        entries = box.entries()
        XCTAssertEqual(entries[0].meta.attempts, 1)
        XCTAssertEqual(entries[0].meta.lastProblem, "offline")
        box.remove(entries[0])
        XCTAssertEqual(box.entries().map(\.meta.text), ["b"])
    }

    func testChangeDestination() throws {
        let box = try inbox()
        try box.addLink(URL(string: "https://www.imdb.com/title/tt1")!, title: nil, destination: .movies, origin: .shareSheet)
        let e = try XCTUnwrap(box.entries().first)
        try box.setDestination(e, .tvShows)
        XCTAssertEqual(box.entries().first?.meta.destination, .tvShows)
    }

    func testSweepDropsUnfinishedLeftovers() throws {
        let box = try inbox()
        let half = box.directory.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        try box.addText("keep", destination: .reminders, origin: .shareSheet)
        let removed = box.sweepUnfinished(olderThan: Date().addingTimeInterval(60))
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(box.entries().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: half.path))
    }

    func testEmptyInbox() throws {
        XCTAssertTrue(try inbox().entries().isEmpty)
    }
}
