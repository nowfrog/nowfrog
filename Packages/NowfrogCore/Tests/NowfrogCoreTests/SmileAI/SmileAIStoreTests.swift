import XCTest
@testable import NowfrogCore

final class SmileAIStoreTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    struct Rig {
        let store: SmileAIStore
        let queue: SyncQueue
        let mirrors: MirrorStore
        let dir: URL
    }

    func rig() throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let mirrors = MirrorStore(store: state)
        let store = SmileAIStore(mirrors: mirrors, queue: queue, activityDirectory: dir.appendingPathComponent("SmileAI"),
                                 filesDirectory: dir.appendingPathComponent("files"),
                                 cacheDirectory: dir.appendingPathComponent("cache"),
                                 inboxDirectory: dir.appendingPathComponent("inbox"), now: { Self.now })
        return Rig(store: store, queue: queue, mirrors: mirrors, dir: dir)
    }

    func seed(_ r: Rig, _ media: [SmileMedia], favorites: Set<String>? = nil) async throws {
        try await r.store.merge(SmileServerState(gallery: media.filter { $0.folder == .ai }, shorts: media.filter { $0.folder == .tiky },
                                                 promptsSupported: true, favorites: favorites, storage: nil))
    }

    func kinds(_ r: Rig) async -> [String] { await r.queue.pending(for: .smileai).map(\.kind) }

    func testMergeMirrorsAndSurvivesARestart() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg", tag: "landscape"), smileItem("s.mp4", folder: .tiky)])
        let reopened = SmileAIStore(mirrors: r.mirrors, queue: r.queue, activityDirectory: r.dir.appendingPathComponent("SmileAI"),
                                    filesDirectory: r.dir.appendingPathComponent("files"), cacheDirectory: r.dir.appendingPathComponent("cache"),
                                    inboxDirectory: r.dir.appendingPathComponent("inbox"), now: { Self.now })
        let snap = await reopened.loadedSnapshot()
        XCTAssertEqual(snap.media.map(\.key).sorted(), ["ai/a.jpg", "tiky/s.mp4"])
    }

    func testCategorizeIsLocalFirstQueuedCoalescedAndLogged() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg")])
        try await r.store.categorize("ai/a.jpg", tag: " landscape ", model: "Flux", prompt: "  ")
        try await r.store.categorize("ai/a.jpg", tag: "portrait", model: "Flux", prompt: nil)
        let m = await r.store.media("ai/a.jpg")
        XCTAssertEqual(m?.tag, "portrait")
        XCTAssertEqual(m?.model, "Flux")
        XCTAssertNil(m?.prompt)
        XCTAssertEqual(m?.categorized, true)
        let k = await kinds(r)
        XCTAssertEqual(k, ["ai.categorize"], "a second edit rides on the queued one")
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [.edited, .edited])
        XCTAssertEqual(events.first?.section, .smileai)
    }

    func testCategorizeRefusesShorts() async throws {
        let r = try rig()
        try await seed(r, [smileItem("s.mp4", folder: .tiky)])
        do {
            try await r.store.categorize("tiky/s.mp4", tag: "x", model: nil, prompt: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SmileAIStoreError, .invalid("Shorts have no tags"))
        }
    }

    func testDeleteQueuesTheRightCall() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg"), smileItem("s.mp4", folder: .tiky)], favorites: ["ai/a.jpg"])
        try await r.store.delete("ai/a.jpg")
        try await r.store.delete("tiky/s.mp4")
        let snap = await r.store.snapshot()
        XCTAssertTrue(snap.media.isEmpty)
        XCTAssertTrue(snap.favorites.isEmpty)
        let k = await kinds(r)
        XCTAssertEqual(k, ["ai.delete", "short.delete"])
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [.deleted, .deleted])
    }

    func testStageUploadMakesAUniqueSafeNameAndQueues() async throws {
        let r = try rig()
        try await seed(r, [smileItem("pic.jpg")])
        let m = try await r.store.stageUpload(data: Data([1, 2, 3]), originalName: "pic.jpg", folder: .ai)
        XCTAssertEqual(m.name, "pic-2.jpg")
        XCTAssertTrue(m.pendingUpload)
        XCTAssertEqual(m.date, Self.now)
        let local = await r.store.localFile(m.key)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(local)), Data([1, 2, 3]))
        let weird = try await r.store.stageUpload(data: Data([9]), originalName: "a/b?.png", folder: .ai)
        XCTAssertEqual(weird.name, "a_b_.png")
        let k = await kinds(r)
        XCTAssertEqual(k, ["upload", "upload"])
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [.created, .created])
    }

    func testStageUploadRefusesPhotosInShorts() async throws {
        let r = try rig()
        do {
            _ = try await r.store.stageUpload(data: Data([1]), originalName: "x.jpg", folder: .tiky)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SmileAIStoreError, .invalid("Shorts only take videos (x.jpg)"))
        }
    }

    func testUploadsOverCloudflaresBodyLimitAreRefused() async throws {
        let r = try rig()
        let small = SmileAIStore(mirrors: r.mirrors, queue: r.queue, activityDirectory: r.dir.appendingPathComponent("SmileAI"),
                                 filesDirectory: r.dir.appendingPathComponent("files"), cacheDirectory: r.dir.appendingPathComponent("cache"),
                                 inboxDirectory: r.dir.appendingPathComponent("inbox"), maxUploadBytes: 4, now: { Self.now })
        do {
            _ = try await small.stageUpload(data: Data(repeating: 1, count: 5), originalName: "long.mp4", folder: .tiky)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SmileAIStoreError, .invalid("long.mp4 is larger than 100 MB, the most the server accepts"))
        }
        let k = await kinds(r)
        XCTAssertEqual(k, [])
        XCTAssertEqual(SmileNames.maxUploadBytes, 100_000_000)
    }

    func testDeletingAPendingUploadDropsItWithoutServerCall() async throws {
        let r = try rig()
        let m = try await r.store.stageUpload(data: Data([1]), originalName: "new.mp4", folder: .tiky)
        try await r.store.delete(m.key)
        let k = await kinds(r)
        XCTAssertEqual(k, [])
        let local = await r.store.localFile(m.key)
        XCTAssertNil(local)
    }

    func testUploadSucceededMovesTheFileToTheCache() async throws {
        let r = try rig()
        let m = try await r.store.stageUpload(data: Data([5, 6]), originalName: "v.mp4", folder: .tiky)
        await r.store.uploadSucceeded(m.key, SmileUploadResult(key: m.key, name: m.name, size: 2))
        let after = await r.store.media(m.key)
        XCTAssertEqual(after?.pendingUpload, false)
        let local = try XCTUnwrap(r.store.localFile(m.key))
        XCTAssertTrue(local.path.contains("cache"), local.path)
    }

    func testRenamePendingAfterAConflict() async throws {
        let r = try rig()
        let m = try await r.store.stageUpload(data: Data([5]), originalName: "dup.jpg", folder: .ai)
        let renamed = try await r.store.renamePending(m.key)
        XCTAssertEqual(renamed?.name, "dup-2.jpg")
        let old = await r.store.media(m.key)
        XCTAssertNil(old)
        let file = await r.store.localFile("ai/dup-2.jpg")
        XCTAssertNotNil(file)
    }

    func testMergeKeepsPendingEditsDeletesAndUploads() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")])
        try await r.store.categorize("ai/a.jpg", tag: "mine", model: nil, prompt: nil)
        try await r.store.delete("ai/b.jpg")
        let up = try await r.store.stageUpload(data: Data([1]), originalName: "c.jpg", folder: .ai)
        // The server still has the old state.
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")])
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.media.map(\.key).sorted(), ["ai/a.jpg", up.key])
        XCTAssertEqual(snap.media.first { $0.key == "ai/a.jpg" }?.tag, "mine")
    }

    func testMergeDropsUploadsNoLongerQueued() async throws {
        let r = try rig()
        let up = try await r.store.stageUpload(data: Data([1]), originalName: "c.jpg", folder: .ai)
        for c in await r.queue.pending(for: .smileai) { await r.queue.remove(c.id) }
        try await seed(r, [])
        let m = await r.store.media(up.key)
        XCTAssertNil(m)
    }

    func testMergeKeepsLocalPromptsWhenTheServerHasNone() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg", prompt: "kept")])
        try await r.store.merge(SmileServerState(gallery: [smileItem("a.jpg", tag: "t")], shorts: [], promptsSupported: false,
                                                 favorites: nil, storage: nil))
        let m = await r.store.media("ai/a.jpg")
        XCTAssertEqual(m?.prompt, "kept")
        XCTAssertEqual(m?.tag, "t")
    }

    func testFavoritesStayLocalUntilTheServerHasTheRouteThenUploadOnce() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")], favorites: nil)
        try await r.store.setFavorite("ai/a.jpg", true)
        for c in await r.queue.pending(for: .smileai) { await r.queue.remove(c.id) }   // sent while the route was missing
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")], favorites: nil)
        var snap = await r.store.snapshot()
        XCTAssertEqual(snap.favorites, ["ai/a.jpg"])
        // The patched server arrives with its own favourite: union, and the local one goes up.
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")], favorites: ["ai/b.jpg"])
        snap = await r.store.snapshot()
        XCTAssertEqual(snap.favorites, ["ai/a.jpg", "ai/b.jpg"])
        let k = await kinds(r)
        XCTAssertEqual(k, ["favorite.set"])
        for c in await r.queue.pending(for: .smileai) { await r.queue.remove(c.id) }
        // From now on the server decides.
        try await seed(r, [smileItem("a.jpg"), smileItem("b.jpg")], favorites: ["ai/b.jpg"])
        snap = await r.store.snapshot()
        XCTAssertEqual(snap.favorites, ["ai/b.jpg"])
    }

    func testPendingFavoriteWinsOverThePull() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg")], favorites: [])
        try await r.store.setFavorite("ai/a.jpg", true)
        try await seed(r, [smileItem("a.jpg")], favorites: [])
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.favorites, ["ai/a.jpg"])
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [SmileAIActivity.favorited])
    }

    func testSearchItems() async throws {
        let r = try rig()
        try await seed(r, [smileItem("a.jpg", tag: "landscape", model: "Flux", prompt: "lake"), smileItem("s.mp4", folder: .tiky)])
        let items = await r.store.searchItems().sorted { $0.id < $1.id }
        XCTAssertEqual(items.map(\.id), ["smileai:ai/a.jpg", "smileai:tiky/s.mp4"])
        XCTAssertEqual(items[0].section, .smileai)
        XCTAssertEqual(items[0].subtitle, "Photo · landscape · Flux")
        XCTAssertEqual(items[0].body, "lake")
        XCTAssertEqual(items[1].subtitle, "Short")
    }

    func testWatchedIsLoggedForVideosOnly() async throws {
        let r = try rig()
        try await seed(r, [smileItem("s.mp4", folder: .tiky), smileItem("a.jpg")])
        await r.store.recordWatched("tiky/s.mp4", seconds: 12)
        await r.store.recordWatched("ai/a.jpg", seconds: 12)
        let events = await r.store.allActivity()
        XCTAssertEqual(events.map(\.kind), [.watched])
        XCTAssertEqual(events.first?.value, 12)
        XCTAssertEqual(events.first?.title, "s.mp4")
    }

    func testInboxFilesFromShortcutsAreStaged() async throws {
        let r = try rig()
        let inbox = r.dir.appendingPathComponent("inbox")
        try SmileInbox.drop(Data([1]), filename: "from shortcut.mp4", folder: .tiky, inbox: inbox)
        try SmileInbox.drop(Data([2]), filename: "pic.png", folder: .ai, inbox: inbox)
        try SmileInbox.drop(Data([3]), filename: "wrong.jpg", folder: .tiky, inbox: inbox)
        let result = await r.store.ingestInbox()
        XCTAssertEqual(result.staged, 2)
        XCTAssertEqual(result.refused, ["wrong.jpg"])
        let snap = await r.store.snapshot()
        XCTAssertEqual(snap.media.map(\.key).sorted(), ["ai/pic.png", "tiky/from shortcut.mp4"])
        let again = await r.store.ingestInbox()
        XCTAssertEqual(again.staged, 0, "the inbox is emptied")
    }
}
