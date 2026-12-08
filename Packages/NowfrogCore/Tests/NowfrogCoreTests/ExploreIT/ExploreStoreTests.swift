import XCTest
@testable import NowfrogCore

final class ExploreStoreTests: XCTestCase {
    struct Rig {
        let store: ExploreStore
        let queue: SyncQueue
        let mirrors: MirrorStore
        let dir: URL
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let nowMs: Int64 = 1_800_000_000_000

    func rig(dir existing: URL? = nil) throws -> Rig {
        let dir = try existing ?? makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let mirrors = MirrorStore(store: state)
        let store = ExploreStore(mirrors: mirrors, queue: queue, activityDirectory: dir.appendingPathComponent("ExploreIT"),
                                 filesDirectory: dir.appendingPathComponent("files"), cacheDirectory: dir.appendingPathComponent("cache"),
                                 now: { Self.now })
        return Rig(store: store, queue: queue, mirrors: mirrors, dir: dir)
    }

    func server(_ id: String, _ tags: String = "", rating: Int = 0, ts: Int64 = 1) -> ExplorePhoto {
        ExplorePhoto(id: id, filename: "\(id).jpg", hashtags: tags, rating: rating, timestamp: ts, createdAt: nil)
    }

    func kinds(_ r: Rig) async -> [String] { await r.queue.pending(for: .exploreit).map(\.kind) }

    // MARK: Uploads

    func testAddingAPhotoStagesItQueuesTheUploadAndLogsIt() async throws {
        let r = try rig()
        let result = try await r.store.addPhoto(data: Data("jpeg-bytes".utf8), ext: "JPG", hashtags: "beach, Sun", rating: 0)
        guard case .added(let photo) = result else { return XCTFail("not added") }
        XCTAssertTrue(photo.pendingUpload)
        XCTAssertEqual(photo.filename, "\(photo.id).jpg")
        XCTAssertEqual(photo.hashtags, "#beach #sun")
        XCTAssertEqual(photo.timestamp, Self.nowMs)
        XCTAssertEqual(photo.createdAt, Self.nowMs)
        let staged = await r.store.uploadFile(photo.id)
        XCTAssertEqual(try staged.map { try Data(contentsOf: $0) }, Data("jpeg-bytes".utf8))
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.upload"])
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [.created])
        XCTAssertEqual(events.first?.section, .exploreit)
    }

    func testTheSameFileTwiceIsADuplicateWhileWaiting() async throws {
        let r = try rig()
        _ = try await r.store.addPhoto(data: Data("same".utf8), ext: "jpg", hashtags: "", rating: 0)
        let again = try await r.store.addPhoto(data: Data("same".utf8), ext: "jpg", hashtags: "", rating: 0)
        XCTAssertEqual(again, .duplicate)
        let count = await r.store.snapshot().photos.count
        XCTAssertEqual(count, 1)
    }

    func testEditingAWaitingUploadChangesTheUploadNotAPut() async throws {
        let r = try rig()
        guard case .added(let photo) = try await r.store.addPhoto(data: Data("x".utf8), ext: "jpg", hashtags: "", rating: 0) else { return XCTFail() }
        try await r.store.setLiked(photo.id, true)
        try await r.store.setHashtags(photo.id, "late tag")
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.upload"])
        let now = await r.store.photo(photo.id)
        XCTAssertEqual(now?.rating, 5)
        XCTAssertEqual(now?.hashtags, "#late #tag")
    }

    func testDeletingAWaitingUploadDropsItWithoutCallingTheServer() async throws {
        let r = try rig()
        guard case .added(let photo) = try await r.store.addPhoto(data: Data("x".utf8), ext: "jpg", hashtags: "", rating: 0) else { return XCTFail() }
        try await r.store.delete(photo.id)
        let k = await kinds(r)
        XCTAssertEqual(k, [])
        let file = await r.store.uploadFile(photo.id)
        XCTAssertNil(file)
    }

    func testUploadedPhotoTakesTheServersNameAndKeepsTheOriginalInTheCache() async throws {
        let r = try rig()
        guard case .added(let photo) = try await r.store.addPhoto(data: Data("orig".utf8), ext: "jpg", hashtags: "#a", rating: 0) else { return XCTFail() }
        let fromServer = ExplorePhoto(id: "srv", filename: "srv.jpg", hashtags: "#a", rating: 0, timestamp: 42, createdAt: nil)
        await r.store.applyUploaded(localId: photo.id, server: fromServer, sentHashtags: "#a", sentRating: 0)
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.photos.map(\.id), ["srv"])
        XCTAssertFalse(snap.photos[0].pendingUpload)
        XCTAssertEqual(snap.photos[0].createdAt, Self.nowMs, "the upload time stays the photo's date")
        let cached = await r.store.localOriginal("srv.jpg")
        XCTAssertEqual(try cached.map { try Data(contentsOf: $0) }, Data("orig".utf8))
        let staged = await r.store.uploadFile(photo.id)
        XCTAssertNil(staged)
    }

    func testAChangeMadeDuringTheUploadIsSentAfterIt() async throws {
        let r = try rig()
        guard case .added(let photo) = try await r.store.addPhoto(data: Data("o".utf8), ext: "jpg", hashtags: "#a", rating: 0) else { return XCTFail() }
        try await r.store.setLiked(photo.id, true) // while the upload (sent with rating 0) is in flight
        let fromServer = ExplorePhoto(id: "srv", filename: "srv.jpg", hashtags: "#a", rating: 0, timestamp: 42, createdAt: nil)
        await r.store.applyUploaded(localId: photo.id, server: fromServer, sentHashtags: "#a", sentRating: 0)
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.photos.first?.rating, 5)
        let pending = await r.queue.pending(for: .exploreit)
        XCTAssertEqual(pending.map(\.kind), ["photo.upload", "photo.put"], "the upload change itself is removed by the engine")
    }

    func testAPhotoDeletedDuringItsUploadIsDeletedOnTheServer() async throws {
        let r = try rig()
        guard case .added(let photo) = try await r.store.addPhoto(data: Data("o".utf8), ext: "jpg", hashtags: "", rating: 0) else { return XCTFail() }
        try await r.store.delete(photo.id)
        await r.store.applyUploaded(localId: photo.id, server: server("srv"), sentHashtags: "", sentRating: 0)
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.delete"])
        let count = await r.store.snapshot().photos.count
        XCTAssertEqual(count, 0)
    }

    // MARK: Edits

    func testLikeSendsBothFieldsWithAFreshTimestamp() async throws {
        let r = try rig()
        try await r.store.merge(photos: [server("a", "#x", rating: 3, ts: 5)], settings: [:])
        try await r.store.setLiked("a", true)
        try await r.store.setLiked("a", true) // no change, nothing queued
        let a = await r.store.photo("a")
        XCTAssertEqual(a?.rating, 5)
        XCTAssertEqual(a?.timestamp, Self.nowMs)
        try await r.store.setLiked("a", false)
        let b = await r.store.photo("a")
        XCTAssertEqual(b?.rating, 0)
        XCTAssertEqual(b?.timestamp, Self.nowMs + 1, "every edit is later than the one before")
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.put"], "puts read the photo when sent: one queued put covers both")
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind.rawValue), ["liked", "unliked"])
    }

    func testDeleteQueuesTheDeleteAndThePullDoesNotBringItBack() async throws {
        let r = try rig()
        try await r.store.merge(photos: [server("a"), server("b")], settings: [:])
        try await r.store.delete("a")
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.delete"])
        try await r.store.merge(photos: [server("a"), server("b")], settings: [:])
        let ids = await r.store.snapshot().photos.map(\.id)
        XCTAssertEqual(ids, ["b"])
    }

    func testUnlikingRekeysTheProfileCaptions() async throws {
        let r = try rig()
        let photos = (1...4).map { server("p\($0)", rating: 5, ts: Int64(10 - $0)) }
        let texts = ExploreSettingValue(value: #"{"0":"one","1":"two"}"#, timestamp: 1)
        let order = ExploreSettingValue(value: #"["p1","p2","p3","p4"]"#, timestamp: 1)
        try await r.store.merge(photos: photos, settings: [ExploreSettingKey.rowTexts: texts, ExploreSettingKey.order: order])
        try await r.store.setLiked("p1", false)
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.rowTexts, [0: "one\ntwo"])
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.put", "setting.put"])
    }

    func testSaveProfileQueuesBothSettings() async throws {
        let r = try rig()
        try await r.store.saveProfile(order: ["b", "a"], rowTexts: [0: "hi"])
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.order, ["b", "a"])
        XCTAssertEqual(snap.rowTexts, [0: "hi"])
        let payloads = await r.queue.pending(for: .exploreit).map { String(decoding: $0.payload, as: UTF8.self) }
        XCTAssertEqual(payloads.count, 2)
        XCTAssertTrue(payloads[0].contains("row_texts"))
        XCTAssertTrue(payloads[1].contains("profile_photo_order"))
        let text = await r.store.settingForPush(ExploreSettingKey.rowTexts)
        XCTAssertEqual(text?.value, #"{"0":"hi"}"#)
        XCTAssertEqual(text?.timestamp, Self.nowMs)
    }

    // MARK: Pull

    func testMergeTakesTheServerButKeepsQueuedChangesAndWaitingUploads() async throws {
        let r = try rig()
        try await r.store.merge(photos: [server("a", "#old"), server("b"), server("c")], settings: [:])
        try await r.store.setHashtags("a", "#mine")
        guard case .added(let up) = try await r.store.addPhoto(data: Data("u".utf8), ext: "png", hashtags: "", rating: 0) else { return XCTFail() }
        // b was edited elsewhere, c deleted elsewhere
        try await r.store.merge(photos: [server("a", "#theirs", ts: 99), server("b", "#web", ts: 99)], settings: [:])
        let snap = await r.store.snapshot()
        XCTAssertEqual(Set(snap.photos.map(\.id)), ["a", "b", up.id])
        XCTAssertEqual(snap.photos.first { $0.id == "a" }?.hashtags, "#mine")
        XCTAssertEqual(snap.photos.first { $0.id == "b" }?.hashtags, "#web")
    }

    func testSettingsAreLastWriteWinsUnlessQueued() async throws {
        let r = try rig()
        try await r.store.merge(photos: [], settings: [ExploreSettingKey.rowTexts: .init(value: #"{"0":"a"}"#, timestamp: 5)])
        try await r.store.merge(photos: [], settings: [ExploreSettingKey.rowTexts: .init(value: #"{"0":"b"}"#, timestamp: 4)])
        var t = await r.store.snapshot().rowTexts
        XCTAssertEqual(t, [0: "a"], "older server copy loses")
        try await r.store.merge(photos: [], settings: [ExploreSettingKey.rowTexts: .init(value: #"{"0":"c"}"#, timestamp: 6)])
        t = await r.store.snapshot().rowTexts
        XCTAssertEqual(t, [0: "c"])
        try await r.store.saveProfile(order: [], rowTexts: [0: "mine"])
        try await r.store.merge(photos: [], settings: [ExploreSettingKey.rowTexts: .init(value: #"{"0":"d"}"#, timestamp: Self.nowMs + 50)])
        t = await r.store.snapshot().rowTexts
        XCTAssertEqual(t, [0: "mine"], "a queued save is not overwritten")
    }

    func testTheMirrorSurvivesARestart() async throws {
        let r = try rig()
        try await r.store.merge(photos: [server("a", "#x", rating: 5)], settings: [:])
        _ = try await r.store.addPhoto(data: Data("u".utf8), ext: "jpg", hashtags: "", rating: 0)
        let again = try rig(dir: r.dir)
        await again.store.load()
        let snap = await again.store.snapshot()
        XCTAssertEqual(snap.photos.count, 2)
        XCTAssertEqual(snap.photos.filter(\.pendingUpload).count, 1)
    }

    func testSearchItemsCoverPhotosAndTags() async throws {
        let r = try rig()
        try await r.store.merge(photos: [server("a", "#sea #sun", rating: 5), server("b", "#sea")], settings: [:])
        let items = await r.store.searchItems()
        XCTAssertTrue(items.allSatisfy { $0.section == .exploreit })
        XCTAssertTrue(items.contains { $0.id == "exploreit:tag:sea" && $0.title == "#sea" && $0.subtitle == "2 posts" })
        XCTAssertTrue(items.contains { $0.id == "exploreit:a" && $0.title == "#sea #sun" })
    }

    // MARK: Inbox (Shortcuts)

    func testInboxEntriesBecomeUploads() async throws {
        let r = try rig()
        let inbox = ExploreInbox(directory: r.dir.appendingPathComponent("inbox"))
        try inbox.add(data: Data("one".utf8), ext: "jpg", hashtags: "#trip", rating: 5)
        try inbox.add(data: Data("two".utf8), ext: "png", hashtags: "", rating: 0)
        XCTAssertEqual(inbox.entries().count, 2)
        let added = try await r.store.importInbox(inbox)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(inbox.entries().count, 0)
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.photos.filter(\.pendingUpload).count, 2)
        XCTAssertEqual(snap.photos.filter { $0.rating == 5 }.map(\.hashtags), ["#trip"])
        let k = await kinds(r)
        XCTAssertEqual(k, ["photo.upload", "photo.upload"])
    }

    func testAnUnfinishedInboxEntryIsIgnored() async throws {
        let r = try rig()
        let dir = r.dir.appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("half".utf8).write(to: dir.appendingPathComponent("abc.jpg"))
        let inbox = ExploreInbox(directory: dir)
        XCTAssertEqual(inbox.entries().count, 0)
        let added = try await r.store.importInbox(inbox)
        XCTAssertEqual(added, 0)
    }
}
