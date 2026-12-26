import Foundation
import XCTest
@testable import NowfrogCore

/// The editor's picture pipeline stand-in: "IMG…" data is an image (stored as "jpeg:IMG…"), anything else is not.
struct FakeNoteImages: NoteImagePreparing {
    func prepare(_ data: Data) async -> Data? {
        let text = String(decoding: data, as: UTF8.self)
        return text.hasPrefix("IMG") ? Data("jpeg:\(text)".utf8) : nil
    }
}

/// Photos Claude sends to Notes (`notes.add_image`) and Music (`music.playlist_cover`), staged on the Worker.
final class ClaudeCommandNoteMusicPhotoTests: XCTestCase {
    private func applier(_ env: CommandEnv, images: (any NoteImagePreparing)? = FakeNoteImages()) -> ClaudeCommandApplier {
        var stores = env.stores
        stores.noteImages = images
        return ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("PhotoState", isDirectory: true),
                                    stores: stores, calendar: env.cal, now: env.clock.closure)
    }

    private func run(_ applier: ClaudeCommandApplier, _ c: ClaudeCommand, _ files: FakeCommandFiles?) async -> ClaudeCommandResult {
        await applier.apply([c], files: files).results[0]
    }

    private func photo(_ id: String) -> String { #""photo":{"fileId":"\#(id)","mime":"image/jpeg","bytes":9}"# }

    // MARK: Notes

    func testAddImageAppendsThePictureAsTheEditorStoresIt() async throws {
        let env = try makeCommandEnv(self)
        let applier = applier(env)
        let n = try await env.notes.create(NoteMarkdown.parse("# Trip\nday one\n"), folder: nil)
        let first = UUID().uuidString, second = UUID().uuidString
        let files = FakeCommandFiles([first: Data("IMG beach".utf8), second: Data("IMG hill".utf8)])

        let r = await run(applier, command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Trip.md",\#(photo(first))}"#), files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        // Found by path too (a stale id falls back to it), as the other notes commands.
        let r2 = await run(applier, command("notes.add_image", #"{"noteId":"\#(UUID())","path":"Trip.md",\#(photo(second))}"#), files)
        XCTAssertEqual(r2.status, .applied, r2.message ?? "")

        let doc = try unwrapped(await env.notes.document(n.id))
        XCTAssertEqual(doc.title, "Trip")
        XCTAssertEqual(doc.blocks.map(\.kind), [.title, .body, .image, .image])
        XCTAssertEqual(doc.attachments, ["Image.jpg", "Image 2.jpg"])
        let url = try unwrapped(await env.notes.attachmentURL(n.id, name: "Image.jpg"))
        XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), "jpeg:IMG beach", "the editor's JPEG, not the bytes sent")
        let url2 = try unwrapped(await env.notes.attachmentURL(n.id, name: "Image 2.jpg"))
        XCTAssertEqual(String(decoding: try Data(contentsOf: url2), as: UTF8.self), "jpeg:IMG hill")
        XCTAssertEqual(files.deleted, [first, second])
        XCTAssertTrue(files.waiting.isEmpty)
        // The note file names its pictures, so the backup (and read_note) carries them.
        let md = try String(contentsOf: try unwrapped(await env.notes.fileURL(n.id)), encoding: .utf8)
        XCTAssertTrue(md.contains("![Image.jpg]("), md)
        XCTAssertTrue(md.contains("![Image 2.jpg]("), md)
    }

    func testAddImageNeverTouchesALockedNote() async throws {
        let env = try makeCommandEnv(self)
        let applier = applier(env)
        let n = try await env.notes.create(NoteMarkdown.parse("# Secret\nhidden\n"), folder: nil)
        try await env.notes.setLocked(n.id, true)
        let file = try unwrapped(await env.notes.fileURL(n.id))
        let before = try Data(contentsOf: file)
        let id = UUID().uuidString
        let files = FakeCommandFiles([id: Data("IMG x".utf8)])
        let r = await run(applier, command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Secret.md",\#(photo(id))}"#), files)
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "the note is locked")
        XCTAssertEqual(try Data(contentsOf: file), before)
        let attachments = await env.notes.attachmentsDirectory(n.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachments.path))
        XCTAssertTrue(files.deleted.isEmpty, "never downloaded; the Worker deletes it when the failure is acknowledged")
    }

    func testTheStoreRefusesAPictureForALockedNote() async throws {
        let env = try makeCommandEnv(self)
        let n = try await env.notes.create(NoteMarkdown.parse("# Secret\n"), folder: nil)
        try await env.notes.setLocked(n.id, true)
        do {
            try await env.notes.appendImage(n.id, jpeg: Data("x".utf8))
            XCTFail("a locked note took a picture")
        } catch {
            XCTAssertEqual(error as? LifeStoreError, .invalid("That note is locked."))
        }
        let doc = await env.notes.document(n.id)
        XCTAssertEqual(doc?.attachments, [])
    }

    func testAddImageFailuresSayWhy() async throws {
        let env = try makeCommandEnv(self)
        let n = try await env.notes.create(NoteMarkdown.parse("# Trip\n"), folder: nil)
        let bad = UUID().uuidString, gone = UUID().uuidString, plain = UUID().uuidString
        let files = FakeCommandFiles([bad: Data("GIF89a".utf8), plain: Data("IMG y".utf8)])

        let notImage = await run(applier(env), command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Trip.md",\#(photo(bad))}"#), files)
        XCTAssertEqual(notImage.status, .failed)
        XCTAssertEqual(notImage.message, "the photo is not an image nowfrog can read")
        XCTAssertEqual(files.deleted, [bad])

        let missing = await run(applier(env), command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Trip.md",\#(photo(gone))}"#), files)
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(missing.message, "the photo is no longer on the nowfrog server; send it again")

        let noNote = await run(applier(env), command("notes.add_image", #"{"path":"Nope.md",\#(photo(plain))}"#), files)
        XCTAssertEqual(noNote.status, .failed)
        XCTAssertEqual(noNote.message, "note not found")

        let noPipeline = await run(applier(env, images: nil), command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Trip.md",\#(photo(plain))}"#), files)
        XCTAssertEqual(noPipeline.status, .failed)
        XCTAssertEqual(noPipeline.message, "this nowfrog cannot prepare note pictures")

        let noPhoto = await run(applier(env), command("notes.add_image", #"{"noteId":"\#(n.id)","path":"Trip.md"}"#), files)
        XCTAssertEqual(noPhoto.status, .failed)

        let doc = await env.notes.document(n.id)
        XCTAssertEqual(doc?.attachments, [])
    }

    // MARK: Music

    func testPlaylistCoverByIdAndByRef() async throws {
        let env = try makeCommandEnv(self)
        let applier = applier(env)
        let library = try await env.music.library()
        let gym = try await library.createPlaylist("Gym")
        let a = UUID().uuidString, b = UUID().uuidString, c = UUID().uuidString
        let files = FakeCommandFiles([a: Data("IMG one".utf8), b: Data("IMG two".utf8), c: Data("IMG three".utf8)])

        let r = await run(applier, command("music.playlist_cover", #"{"playlistId":\#(gym),\#(photo(a))}"#), files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        var p = try unwrapped(try await library.playlist(gym))
        XCTAssertEqual(p.coverPath, "covers/playlist-\(gym)-1.jpg")
        // A new photo replaces the one the playlist has (the app removes the old file).
        let r2 = await run(applier, command("music.playlist_cover", #"{"playlistId":\#(gym),\#(photo(b))}"#), files)
        XCTAssertEqual(r2.status, .applied, r2.message ?? "")
        p = try unwrapped(try await library.playlist(gym))
        XCTAssertEqual(p.coverPath, "covers/playlist-\(gym)-2.jpg")

        // A playlist Claude created is found by its ref.
        let ref = UUID().uuidString
        let made = await run(applier, command("music.playlist_create", #"{"playlistRef":"\#(ref)","name":"Run"}"#), files)
        XCTAssertEqual(made.status, .applied, made.message ?? "")
        let r3 = await run(applier, command("music.playlist_cover", #"{"playlistRef":"\#(ref)",\#(photo(c))}"#), files)
        XCTAssertEqual(r3.status, .applied, r3.message ?? "")

        let covers = await env.music.covers
        XCTAssertEqual(covers.map { String(decoding: $0.2, as: UTF8.self) }, ["IMG one", "IMG two", "IMG three"])
        XCTAssertEqual(covers.map { $0.1 }, [nil, "covers/playlist-\(gym)-1.jpg", nil], "the cover each one replaced")
        XCTAssertNotEqual(covers[2].0, gym)
        XCTAssertEqual(files.deleted, [a, b, c])
    }

    func testPlaylistCoverFailuresSayWhy() async throws {
        let env = try makeCommandEnv(self)
        let applier = applier(env)
        let library = try await env.music.library()
        let gym = try await library.createPlaylist("Gym")
        let bad = UUID().uuidString, other = UUID().uuidString
        let files = FakeCommandFiles([bad: Data("GIF89a".utf8), other: Data("IMG x".utf8)])

        let notImage = await run(applier, command("music.playlist_cover", #"{"playlistId":\#(gym),\#(photo(bad))}"#), files)
        XCTAssertEqual(notImage.status, .failed)
        XCTAssertEqual(notImage.message, "the photo is not an image nowfrog can read")
        XCTAssertEqual(files.deleted, [bad])

        let gone = await run(applier, command("music.playlist_cover", #"{"playlistId":\#(gym + 99),\#(photo(other))}"#), files)
        XCTAssertEqual(gone.status, .failed)
        XCTAssertEqual(gone.message, "playlist not found")
        XCTAssertEqual(files.waiting, [other], "not downloaded: the Worker deletes it when the failure is acknowledged")

        let p = try unwrapped(try await library.playlist(gym))
        XCTAssertNil(p.coverPath)
    }
}
