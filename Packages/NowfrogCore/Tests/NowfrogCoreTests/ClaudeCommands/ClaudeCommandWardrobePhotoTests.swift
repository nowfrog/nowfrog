import Foundation
import XCTest
@testable import NowfrogCore

/// Staged files the Worker keeps for one command: what the Worker serves, recorded deletes.
final class FakeCommandFiles: ClaudeCommandFiles, @unchecked Sendable {
    private let lock = NSLock()
    private var _files: [String: Data]
    private var _deleted: [String] = []
    var failDownload: Error?

    init(_ files: [String: Data] = [:]) {
        _files = files
    }

    var deleted: [String] { lock.withLock { _deleted } }
    var waiting: [String] { lock.withLock { Array(_files.keys) } }

    func download(_ fileId: String) async throws -> Data {
        if let failDownload { throw failDownload }
        guard let d = lock.withLock({ _files[fileId] }) else { throw APIError.rejected(status: 404, message: "Not found") }
        return d
    }

    func delete(_ fileId: String) async throws {
        lock.withLock {
            _deleted.append(fileId)
            _files[fileId] = nil
        }
    }
}

/// New Item's pipeline stand-in: "CUT…" data has a subject, "PLAIN…" has none, anything else is unreadable.
struct FakeWardrobePhotos: WardrobePhotoPreparing {
    func prepare(_ data: Data) async -> WardrobePreparedPhoto? {
        let text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("CUT") {
            return WardrobePreparedPhoto(photo: WardrobePhoto(original: Data("jpeg:\(text)".utf8), cutout: Data("png:\(text)".utf8)), colors: ["navy"])
        }
        if text.hasPrefix("PLAIN") {
            return WardrobePreparedPhoto(photo: WardrobePhoto(original: Data("jpeg:\(text)".utf8), cutout: nil), colors: ["grey"])
        }
        return nil
    }
}

final class ClaudeCommandWardrobePhotoTests: XCTestCase {
    private func photoApplier(_ env: CommandEnv, photos: (any WardrobePhotoPreparing)? = FakeWardrobePhotos()) -> ClaudeCommandApplier {
        var stores = env.stores
        stores.wardrobePhotos = photos
        return ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("PhotoState", isDirectory: true),
                                    stores: stores, calendar: env.cal, now: env.clock.closure)
    }

    private func run(_ applier: ClaudeCommandApplier, _ c: ClaudeCommand, _ files: FakeCommandFiles?) async -> ClaudeCommandResult {
        await applier.apply([c], files: files).results[0]
    }

    private func photoFile(_ env: CommandEnv, _ name: String?) throws -> String {
        let name = try XCTUnwrap(name)
        let url = env.root.appendingPathComponent("Documents/Wardrobe/Items/\(name)")
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    func testStagedFileRefDecodesAndChecksTheId() throws {
        let ref = try JSONDecoder().decode(StagedFileRef.self, from: Data(#"{"fileId":"6f7c8f3e-1b7d-4c55-9d1e-0a3c2b4d5e6f","mime":"image/heic","bytes":12}"#.utf8))
        XCTAssertEqual(ref, StagedFileRef(fileId: "6f7c8f3e-1b7d-4c55-9d1e-0a3c2b4d5e6f", mime: "image/heic", bytes: 12))
        XCTAssertTrue(ref.isValid)
        XCTAssertFalse(StagedFileRef(fileId: "../conn.json").isValid)
    }

    func testWorkerCommandFilesUsesTheAppTokenAndTheStagingRoute() async throws {
        let id = UUID().uuidString.lowercased()
        let web = MockTransport { req in
            req.method == "GET" ? HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data("CUT".utf8))
                : MockTransport.json(200, #"{"deleted":true}"#)
        }
        let files = WorkerCommandFiles(api: APIClient(baseURL: URL(string: "https://w.example/")!, auth: .bearer("app-token"), transport: web))
        let data = try await files.download(id)
        try await files.delete(id)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "CUT")
        XCTAssertEqual(web.requests.map(\.method), ["GET", "DELETE"])
        XCTAssertEqual(web.requests.map { $0.url.absoluteString }, ["https://w.example/commands/files/\(id)", "https://w.example/commands/files/\(id)"])
        XCTAssertEqual(web.requests.map { $0.headers["Authorization"] }, ["Bearer app-token", "Bearer app-token"])
    }

    func testCreateWithPhotoRunsThePipelineAndDeletesTheStagedFile() async throws {
        let env = try makeCommandEnv(self)
        let applier = photoApplier(env)
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("CUT tee".utf8)])
        let id = UUID()
        let r = await run(applier, command("wardrobe.item_create", """
            {"itemId":"\(id)","category":"tops","subcategory":"T-shirt","photo":{"fileId":"\(file)","mime":"image/jpeg","bytes":7},"removeBackground":true}
            """), files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        XCTAssertNil(r.message)
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertTrue(item.usesCutout)
        XCTAssertEqual(item.colors, ["navy"], "colours guessed from the photo when none were given")
        XCTAssertEqual(try photoFile(env, item.cutoutPhoto), "png:CUT tee")
        XCTAssertEqual(try photoFile(env, item.originalPhoto), "jpeg:CUT tee")
        XCTAssertEqual(item.displayPhoto, item.cutoutPhoto)
        XCTAssertEqual(files.deleted, [file])
        XCTAssertTrue(files.waiting.isEmpty)
    }

    func testCreateKeepingTheBackgroundAndGivenColours() async throws {
        let env = try makeCommandEnv(self)
        let applier = photoApplier(env)
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("CUT jeans".utf8)])
        let id = UUID()
        let r = await run(applier, command("wardrobe.item_create", """
            {"itemId":"\(id)","category":"bottoms","colors":["blue"],"photo":{"fileId":"\(file)"},"removeBackground":false}
            """), files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertFalse(item.usesCutout, "shown as sent, the cut-out kept for later")
        XCTAssertNotNil(item.cutoutPhoto)
        XCTAssertEqual(item.displayPhoto, item.originalPhoto)
        XCTAssertEqual(item.colors, ["blue"])
    }

    func testNoSubjectFallsBackToTheOriginal() async throws {
        let env = try makeCommandEnv(self)
        let applier = photoApplier(env)
        let file = UUID().uuidString
        let id = UUID()
        let r = await run(applier, command("wardrobe.item_create", #"{"itemId":"\#(id)","category":"shoes","photo":{"fileId":"\#(file)"}}"#),
                          FakeCommandFiles([file: Data("PLAIN boots".utf8)]))
        XCTAssertEqual(r.status, .applied)
        XCTAssertEqual(r.message, "no subject found: the photo is shown as sent")
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertNil(item.cutoutPhoto)
        XCTAssertEqual(item.displayPhoto, item.originalPhoto)
        XCTAssertEqual(try photoFile(env, item.originalPhoto), "jpeg:PLAIN boots")
    }

    func testCreateWhosePhotoCannotBeHadStillAddsTheItem() async throws {
        let env = try makeCommandEnv(self)
        let applier = photoApplier(env)
        let gone = UUID(), unreadable = UUID(), noWorker = UUID()
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("GIF89a".utf8)])

        var r = await run(applier, command("wardrobe.item_create", #"{"itemId":"\#(gone)","category":"tops","photo":{"fileId":"\#(UUID())"}}"#), files)
        XCTAssertEqual(r.status, .applied)
        XCTAssertEqual(r.message, "added without its photo: the photo is no longer on the nowfrog server; send it again")

        r = await run(applier, command("wardrobe.item_create", #"{"itemId":"\#(unreadable)","category":"tops","photo":{"fileId":"\#(file)"}}"#), files)
        XCTAssertEqual(r.message, "added without its photo: the photo is not an image nowfrog can read")
        XCTAssertEqual(files.deleted, [file], "deleted also when it could not be used")

        r = await run(applier, command("wardrobe.item_create", #"{"itemId":"\#(noWorker)","category":"tops","photo":{"fileId":"\#(UUID())"}}"#), nil)
        XCTAssertEqual(r.message, "added without its photo: the photo could not be downloaded (not connected to the nowfrog server)")

        for id in [gone, unreadable, noWorker] {
            let item = try unwrapped(await env.wardrobe.snapshot().item(id))
            XCTAssertNil(item.displayPhoto)
        }
    }

    func testItemPhotoReplacesThePhoto() async throws {
        let env = try makeCommandEnv(self)
        let applier = photoApplier(env)
        let id = UUID()
        _ = try await env.wardrobe.createItem({ var d = WardrobeItemDraft(); d.category = .tops; return d }(), photo: WardrobePhoto(original: Data("old".utf8), cutout: nil), id: id)
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("CUT new".utf8)])
        let r = await run(applier, command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(file)"},"removeBackground":true}"#), files)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertTrue(item.usesCutout)
        XCTAssertEqual(try photoFile(env, item.displayPhoto), "png:CUT new")
        XCTAssertEqual(item.colors, ["navy"])
        XCTAssertEqual(files.deleted, [file])

        let again = UUID().uuidString
        let kept = await run(applier, command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(again)"},"removeBackground":false}"#),
                             FakeCommandFiles([again: Data("CUT newer".utf8)]))
        XCTAssertEqual(kept.status, .applied)
        let after = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertFalse(after.usesCutout)
        XCTAssertEqual(try photoFile(env, after.displayPhoto), "jpeg:CUT newer")
        XCTAssertEqual(after.colors, ["navy"], "colours already set are kept")
    }

    func testItemPhotoFailures() async throws {
        let env = try makeCommandEnv(self)
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: Data("CUT".utf8)])

        var r = await run(photoApplier(env), command("wardrobe.item_photo", #"{"itemId":"\#(UUID())","photo":{"fileId":"\#(file)"}}"#), files)
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "item not found")

        let id = UUID()
        _ = try await env.wardrobe.createItem({ var d = WardrobeItemDraft(); d.category = .tops; return d }(), photo: nil, id: id)
        r = await run(photoApplier(env), command("wardrobe.item_photo", #"{"itemId":"\#(id)"}"#), files)
        XCTAssertEqual(r.message, "Bad arguments: missing \"photo\"")
        r = await run(photoApplier(env), command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"../x"}}"#), files)
        XCTAssertEqual(r.message, "Bad arguments: bad fileId")
        r = await run(photoApplier(env, photos: nil), command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(file)"}}"#), files)
        XCTAssertEqual(r.message, "this nowfrog cannot prepare wardrobe photos")

        files.failDownload = APIError.server(status: 503)
        r = await run(photoApplier(env), command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(file)"}}"#), files)
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message?.hasPrefix("the photo could not be downloaded") == true, r.message ?? "")
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertNil(item.displayPhoto)
    }
}
