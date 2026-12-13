import Foundation
import XCTest
@testable import NowfrogCore

/// Edits on the phone and on Drive: the upload queue, the local store, the sync run, the Drive edits folder (strictly
/// under the library folder), the editor shared by Info and Claude, and the `photos.*` edit commands.
final class PhotoEditSyncTests: XCTestCase {
    private let entry = PhotoEntry(id: "p1", path: "2019/a.jpg", taken: "2019-08-14T18:32:05", kind: "photo", w: 40, h: 30,
                                   gps: [37.85, 15.28])

    // MARK: Queue

    func testQueueKeepsTheNewestRequestPerPhoto() {
        var q = PhotoEditQueue()
        let a = q.enqueue("p1", .upload)
        q.enqueue("p2", .upload)
        let b = q.enqueue("p1", .remove)
        XCTAssertEqual(q.items.map(\.id), ["p2", "p1"])
        XCTAssertEqual(q.pending("p1"), .remove)
        q.finish(a)
        XCTAssertEqual(q.items.count, 2, "an older request finishing does not drop the newer one")
        q.fail(b, "offline")
        XCTAssertEqual(q.items.last?.attempts, 1)
        XCTAssertEqual(q.items.last?.error, "offline")
        q.finish(b)
        XCTAssertNil(q.pending("p1"))
        XCTAssertEqual(q.pending("p2"), .upload)
    }

    // MARK: Store

    func testStoreSavesTheSharedFormatQueuesAndSurvivesAReload() async throws {
        let dir = try makeTempDir(self)
        let store = PhotoEditStore(directory: dir)
        var e = PhotoEdit.new(for: entry)
        e.rotate(by: 90)
        let saved = try await store.save(e, now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(saved.updated, "1970-01-01T00:00:00Z")
        let file = dir.appendingPathComponent("edits/p1.json")
        XCTAssertEqual(try PhotoEdit.decode(Data(contentsOf: file)), saved)
        await store.reload()
        let back = await store.edit("p1")
        XCTAssertEqual(back, saved)
        let q = await store.queue()
        XCTAssertEqual(q.items.map(\.op), [.upload])

        // Turned back: an empty edit is removed (its Drive files trashed).
        var undo = saved
        undo.rotate(by: -90)
        try await store.save(undo)
        let gone = await store.edit("p1")
        XCTAssertNil(gone)
        XCTAssertFalse(fileExists(file))
        let q2 = await store.queue()
        XCTAssertEqual(q2.items.map(\.op), [.remove])
        await XCTAssertThrowsAsync(try await store.save(PhotoEdit(id: "../x", path: "")))
    }

    func testStoreSkipsFilesThatAreNotEdits() async throws {
        let dir = try makeTempDir(self)
        let edits = dir.appendingPathComponent("edits")
        try FileManager.default.createDirectory(at: edits, withIntermediateDirectories: true)
        try Data("nope".utf8).write(to: edits.appendingPathComponent("bad.json"))
        try PhotoEdit(id: "other", path: "x").encoded().write(to: edits.appendingPathComponent("p9.json"))
        let all = await PhotoEditStore(directory: dir).all()
        XCTAssertTrue(all.isEmpty)
    }

    // MARK: Sync

    final class FakeEditDrive: PhotoEditDrive, @unchecked Sendable {
        let lock = NSLock()
        var log: [String] = []
        var failing: [String: Error] = [:]

        func uploadEdit(name: String, data: Data, mimeType: String) async throws {
            try lock.withLock {
                if let e = failing[name] { throw e }
                log.append("put \(name) \(mimeType) \(data.count)")
            }
        }

        func trashEdit(name: String) async throws {
            try lock.withLock {
                if let e = failing[name] { throw e }
                log.append("trash \(name)")
            }
        }
    }

    func testSyncUploadsTheRenderBeforeTheJSONAndTrashesAStaleRender() async throws {
        let store = PhotoEditStore(directory: try makeTempDir(self))
        let drive = FakeEditDrive()
        let sync = PhotoEditSync(store: store, drive: drive) { e in Data(repeating: 7, count: e.id == "p1" ? 5 : 3) }
        var e1 = PhotoEdit.new(for: entry)
        e1.setLook(PhotoEditRecipe(auto: true), rotate: 0)
        try await store.save(e1)
        var e2 = PhotoEdit(id: "p2", path: "2019/b.jpg")
        e2.rotate(by: 180)
        try await store.save(e2)
        try await store.remove("p3")
        let out = await sync.run()
        XCTAssertEqual(out.done, ["p1", "p2", "p3"])
        XCTAssertNil(out.blocking)
        let log = drive.lock.withLock { drive.log }
        XCTAssertEqual(log[0], "put p1.jpg image/jpeg 5")
        XCTAssertTrue(log[1].hasPrefix("put p1.json application/json"))
        XCTAssertEqual(log[2], "trash p2.jpg")
        XCTAssertTrue(log[3].hasPrefix("put p2.json application/json"))
        XCTAssertEqual(Array(log[4...]), ["trash p3.json", "trash p3.jpg"])
        let q = await store.queue()
        XCTAssertTrue(q.items.isEmpty)
    }

    func testSyncStopsWhenDriveIsNotReadyAndSkipsOtherFailures() async throws {
        let store = PhotoEditStore(directory: try makeTempDir(self))
        let drive = FakeEditDrive()
        let sync = PhotoEditSync(store: store, drive: drive) { _ in throw GoogleDriveError.notFound("2019/a.jpg") }
        var e1 = PhotoEdit.new(for: entry)
        e1.setLook(PhotoEditRecipe(filter: .noir), rotate: 0)
        try await store.save(e1)
        try await store.remove("p2")
        try await store.remove("p3")
        drive.failing["p3.json"] = GoogleDriveError.needsReconnect
        let out = await sync.run()
        XCTAssertEqual(out.failed["p1"], "Not found on Google Drive: 2019/a.jpg", "the original could not be read")
        XCTAssertEqual(out.done, ["p2"])
        XCTAssertEqual(out.blockingError, .needsReconnect)
        let q = await store.queue()
        XCTAssertEqual(q.items.map(\.id), ["p1", "p3"], "kept for the next run")
        XCTAssertEqual(q.items.map(\.attempts), [1, 1])

        drive.failing = ["p1.json": APIError.offline]
        let offline = await PhotoEditSync(store: store, drive: drive) { _ in Data([1]) }.run()
        XCTAssertEqual(offline.blocking, "offline")
    }

    // MARK: Drive edits folder

    final class EditsDrive: @unchecked Sendable {
        let lock = NSLock()
        var folders: [String: (name: String, parent: String)] = ["R": ("lib", "")]
        var files: [String: (name: String, parent: String)] = [:]
        var trashed: [String] = []
        var puts: [String: Data] = [:]
        var nextID = 1
        lazy var transport = MockTransport { [unowned self] req in self.lock.withLock { self.answer(req) } }

        private func json(_ o: Any) -> HTTPResponse {
            HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: try! JSONSerialization.data(withJSONObject: o))
        }

        func answer(_ req: HTTPRequest) -> HTTPResponse {
            let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = items.first { $0.name == "q" }?.value ?? ""
            if req.method == "GET", req.url.path == "/drive/v3/files" {
                if q.contains("name = '.nowfrog-photos'") { return json(["files": [["id": "M", "parents": ["R"]]]]) }
                let parent = q.split(separator: "'", omittingEmptySubsequences: false)[1]
                let name = q.components(separatedBy: "name = '")[1].split(separator: "'")[0]
                var out: [[String: Any]] = []
                for (id, f) in folders where f.parent == parent && f.name == name {
                    out.append(["id": id, "mimeType": "application/vnd.google-apps.folder", "parents": [f.parent]])
                }
                if !q.contains("mimeType =") {
                    for (id, f) in files where f.parent == parent && f.name == name {
                        out.append(["id": id, "mimeType": "image/jpeg", "parents": [f.parent]])
                    }
                }
                return json(["files": out])
            }
            if req.method == "POST", req.url.path == "/drive/v3/files" {
                let o = try! JSONSerialization.jsonObject(with: req.body!) as! [String: Any]
                let id = "F\(nextID)"
                nextID += 1
                folders[id] = (o["name"] as! String, (o["parents"] as! [String])[0])
                return json(["id": id])
            }
            if req.url.path == "/upload/drive/v3/files", req.method == "POST" {
                let o = try! JSONSerialization.jsonObject(with: req.body!) as! [String: Any]
                let id = "U\(nextID)"
                nextID += 1
                files[id] = (o["name"] as! String, (o["parents"] as! [String])[0])
                return HTTPResponse(status: 200, headers: ["location": "https://www.googleapis.com/upload/drive/v3/files?upload_id=\(id)"])
            }
            if req.url.path.hasPrefix("/upload/drive/v3/files/"), req.method == "PATCH" {
                let id = String(req.url.path.dropFirst("/upload/drive/v3/files/".count))
                return HTTPResponse(status: 200, headers: ["Location": "https://www.googleapis.com/upload/drive/v3/files?upload_id=\(id)"])
            }
            if req.method == "PUT" {
                let id = items.first { $0.name == "upload_id" }!.value!
                puts[id] = req.body
                return json(["id": id])
            }
            if req.method == "PATCH", req.url.path.hasPrefix("/drive/v3/files/") {
                let id = String(req.url.path.dropFirst("/drive/v3/files/".count))
                trashed.append(id)
                files[id] = nil
                return json(["id": id, "trashed": true])
            }
            return MockTransport.json(404, "{}")
        }
    }

    private func client(_ drive: EditsDrive, scope: String = GoogleOAuthConfig.scope + " " + GoogleOAuthConfig.deleteScope) -> GoogleDriveClient {
        GoogleDriveClient(config: GoogleOAuthConfig(clientID: "1234-abcd.apps.googleusercontent.com"), transport: drive.transport,
                          tokens: MemoryGoogleTokens(GoogleTokens(accessToken: "A1", expiresAt: .distantFuture, refreshToken: "R1", scope: scope)))
    }

    func testUploadCreatesTheEditsFolderUnderTheLibraryThenReplacesTheFile() async throws {
        let drive = EditsDrive()
        let c = client(drive)
        try await c.uploadEdit(name: "p1.json", data: Data("{}".utf8), mimeType: "application/json")
        var (folders, files, puts) = drive.lock.withLock { (drive.folders, drive.files, drive.puts) }
        let nf = try XCTUnwrap(folders.first { $0.value.name == ".nowfrog" })
        XCTAssertEqual(nf.value.parent, "R")
        let edits = try XCTUnwrap(folders.first { $0.value.name == "edits" })
        XCTAssertEqual(edits.value.parent, nf.key)
        let file = try XCTUnwrap(files.first)
        XCTAssertEqual(file.value.name, "p1.json")
        XCTAssertEqual(file.value.parent, edits.key)
        XCTAssertEqual(puts[file.key], Data("{}".utf8))

        try await c.uploadEdit(name: "p1.json", data: Data("{\"v\":1}".utf8), mimeType: "application/json")
        (folders, files, puts) = drive.lock.withLock { (drive.folders, drive.files, drive.puts) }
        XCTAssertEqual(folders.count, 3, "the folders are found again, not created twice")
        XCTAssertEqual(files.count, 1, "the file is replaced, not duplicated")
        XCTAssertEqual(puts[file.key], Data("{\"v\":1}".utf8))
        let open = drive.transport.requests.last { $0.headers["X-Upload-Content-Type"] != nil }!
        XCTAssertEqual(open.method, "PATCH")
        XCTAssertEqual(open.headers["X-Upload-Content-Type"], "application/json")

        try await c.trashEdit(name: "p1.json")
        try await c.trashEdit(name: "p1.jpg")
        let trashed = drive.lock.withLock { drive.trashed }
        XCTAssertEqual(trashed, [file.key], "a missing render is fine")
    }

    func testEditFilesAreGuarded() async throws {
        let drive = EditsDrive()
        let c = client(drive)
        for bad in ["../p1.json", "p1.png", "a/b.json", ".json", "2019/a.jpg"] {
            await XCTAssertThrowsAsync(try await c.uploadEdit(name: bad, data: Data(), mimeType: "image/jpeg"))
            await XCTAssertThrowsAsync(try await c.trashEdit(name: bad))
        }
        XCTAssertTrue(drive.transport.requests.isEmpty)
        let readOnly = client(drive, scope: GoogleOAuthConfig.scope)
        do {
            try await readOnly.uploadEdit(name: "p1.json", data: Data(), mimeType: "application/json")
            XCTFail("expected needsReconnect")
        } catch let e as GoogleDriveError {
            XCTAssertEqual(e, .needsReconnect)
        }
        // No edits folder yet: nothing to trash, nothing created.
        try await c.trashEdit(name: "p1.json")
        let folders = drive.lock.withLock { drive.folders }
        XCTAssertEqual(folders.count, 1)
        // A ".nowfrog" that is not directly in the library folder is not ours.
        drive.lock.withLock { drive.folders["X"] = (".nowfrog", "R"); drive.folders["Y"] = (".nowfrog", "R") }
        await XCTAssertThrowsAsync(try await c.uploadEdit(name: "p1.json", data: Data(), mimeType: "application/json"))
    }

    // MARK: Editor (Info and Claude)

    actor Changes {
        var ids: [String] = []
        func add(_ x: [String]) { ids += x }
    }

    private func editor(_ store: PhotoEditStore, _ photos: [PhotoEntry], changes: Changes) -> PhotoEditor {
        let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        return PhotoEditor(store: store, entry: { byID[$0] }, placeName: { _ in "Milan, IT" }, changed: { await changes.add($0) },
                           now: { Date(timeIntervalSince1970: 60) })
    }

    func testEditorChangesMetadataAndReverts() async throws {
        let store = PhotoEditStore(directory: try makeTempDir(self))
        let changes = Changes()
        let video = PhotoEntry(id: "v1", path: "2019/v.mov", taken: nil, kind: "video")
        let ed = editor(store, [entry, video], changes: changes)
        _ = try await ed.setDate("p1", "2020-01-02T03:04:05")
        let note = try await ed.setLocation("p1", PhotoEditLocation(lat: 45, lon: 9))
        XCTAssertEqual(note, "place: Milan, IT")
        _ = try await ed.rotate("p1", by: 90)
        var e = try await unwrapped(store.edit("p1"))
        XCTAssertEqual(e.metaVersion, 3)
        XCTAssertEqual(e.recipe.place, "Milan, IT")
        XCTAssertEqual(e.updated, "1970-01-01T00:01:00Z")
        await XCTAssertThrowsAsync(try await ed.rotate("v1", by: 90))
        await XCTAssertThrowsAsync(try await ed.setDate("zz", "2020-01-02T03:04:05"))
        await XCTAssertThrowsAsync(try await ed.setDate("p1", "2020-01-02"))

        // Nothing applied yet: Revert removes everything.
        _ = try await ed.revert("p1")
        let none = await store.edit("p1")
        XCTAssertNil(none)
        let pending = await store.queue().pending("p1")
        XCTAssertEqual(pending, .remove)
        await XCTAssertThrowsAsync(try await ed.revert("p1"))

        // The script applied a date: Revert trashes the files on Drive and keeps a local marker with the original date
        // until the manifest drops the photo's edit.
        var applied = entry
        applied.taken = "2020-01-02T03:04:05"
        applied.edit = PhotoManifestEdit(metaVersion: 1)
        let ed2 = editor(store, [applied], changes: changes)
        var edit = PhotoEdit.new(for: entry)
        edit.setDate("2020-01-02T03:04:05", current: entry)
        try await store.save(edit)
        _ = try await ed2.revert("p1")
        e = try await unwrapped(store.edit("p1"))
        XCTAssertTrue(e.isRestore)
        XCTAssertEqual(e.date, "2019-08-14T18:32:05")
        XCTAssertEqual(e.metaVersion, 2)
        let queued = await store.queue().pending("p1")
        XCTAssertEqual(queued, .remove, "the marker is never uploaded")
        let notYet = await ed2.finishRestores([applied])
        XCTAssertEqual(notYet, [])
        var restored = entry
        restored.edit = nil
        let done = await ed2.finishRestores([restored])
        XCTAssertEqual(done, ["p1"])
        let gone = await store.edit("p1")
        XCTAssertNil(gone)
        let stillQueued = await store.queue().pending("p1")
        XCTAssertEqual(stillQueued, .remove, "forgetting the marker queues nothing new")
        let ids = await changes.ids
        XCTAssertTrue(ids.contains("p1"))
    }

    // MARK: Claude's commands

    func testEditCommandsGoThroughTheEditor() async throws {
        let env = try makeCommandEnv(self)
        let edits = PhotoEditStore(directory: env.root.appendingPathComponent("Documents/Photos"))
        var stores = env.stores
        stores.photoEditor = editor(edits, [entry], changes: Changes())
        let applier = ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("Other"), stores: stores,
                                           calendar: env.cal, now: env.clock.closure)
        func run(_ type: String, _ args: String) async -> ClaudeCommandResult {
            await applier.apply([command(type, args)]).results[0]
        }
        await env.photos.setKnownIDs(["p1"])
        var r = await run("photos.set_date", #"{"photoId":"p1","date":"2021-05-06T07:08:09"}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        r = await run("photos.set_location", #"{"photoId":"p1","lat":45.5,"lon":9.2}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        r = await run("photos.rotate", #"{"photoId":"p1","degrees":270}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let e = try await unwrapped(edits.edit("p1"))
        XCTAssertEqual(e.date, "2021-05-06T07:08:09")
        XCTAssertEqual(e.location, PhotoEditLocation(lat: 45.5, lon: 9.2))
        XCTAssertEqual(e.rotate, 270)

        r = await run("photos.set_date", #"{"photoId":"p1","date":"2021-02-30T07:08:09"}"#)
        XCTAssertEqual(r.status, .failed)
        r = await run("photos.rotate", #"{"photoId":"p1","degrees":45}"#)
        XCTAssertEqual(r.status, .failed)
        r = await run("photos.set_location", #"{"photoId":"p1","lat":95,"lon":9}"#)
        XCTAssertEqual(r.status, .failed)
        r = await run("photos.rotate", #"{"photoId":"zz","degrees":90}"#)
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "photo not found")

        r = await run("photos.revert", #"{"photoId":"p1"}"#)
        XCTAssertEqual(r.status, .applied, r.message ?? "")
        let after = await edits.edit("p1")
        XCTAssertNil(after)
        r = await run("photos.revert", #"{"photoId":"p1"}"#)
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "the photo has no edits")

        stores.photoEditor = nil
        let bare = ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("Third"), stores: stores,
                                        calendar: env.cal, now: env.clock.closure)
        let no = await bare.apply([command("photos.rotate", #"{"photoId":"p1","degrees":90}"#)]).results[0]
        XCTAssertEqual(no.message, "Editing photos is not available on this device")
    }
}
