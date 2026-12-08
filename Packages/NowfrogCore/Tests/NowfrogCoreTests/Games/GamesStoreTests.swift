import XCTest
@testable import NowfrogCore

final class GamesStoreTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t: Double
        init(_ t: Double) { self.t = t }
        var now: Date { lock.withLock { Date(timeIntervalSince1970: t) } }
        func advance(_ s: Double) { lock.withLock { t += s } }
    }

    struct Env {
        let store: GamesStore
        let queue: SyncQueue
        let mirrors: MirrorStore
        let dir: URL
        let clock: Clock
    }

    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Rome")!
        return c
    }

    func make() throws -> Env {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let mirrors = MirrorStore(store: state)
        let clock = Clock(1_800_000_000)
        let store = GamesStore(mirrors: mirrors, queue: queue, activityDirectory: dir.appendingPathComponent("Games"),
                               filesDirectory: dir.appendingPathComponent("files"), now: { clock.now }, calendar: cal)
        return Env(store: store, queue: queue, mirrors: mirrors, dir: dir, clock: clock)
    }

    func kinds(_ q: SyncQueue) async -> [String] { await q.pending(for: .halffrog).map(\.kind) }

    func testCreateStampsTimesQueuesAPutAndLogsAddition() async throws {
        let e = try make()
        var draft = GameRecord.new(id: "", title: "Hades", nowMs: 0, today: "")
        draft.status = .completed
        let g = try await e.store.create(draft)
        XCTAssertFalse(g.id.isEmpty)
        XCTAssertEqual(g.ts, 1_800_000_000_000)
        XCTAssertEqual(g.added, 1_800_000_000_000)
        XCTAssertEqual(g.addedDate, "2027-01-15")
        XCTAssertEqual(g.completedDate, "2027-01-15", "completing without a date means today")
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put"])
        let log = try ActivityLog(directory: e.dir.appendingPathComponent("Games")).read().events
        XCTAssertEqual(log.map(\.kind.rawValue), ["created", "completed"])
        XCTAssertEqual(log.first?.section, .games)
        XCTAssertEqual(log.first?.title, "Hades")

        // survives a restart
        let reopened = GamesStore(mirrors: e.mirrors, queue: e.queue, activityDirectory: e.dir.appendingPathComponent("Games"),
                                  filesDirectory: e.dir.appendingPathComponent("files"), now: { e.clock.now }, calendar: cal)
        await reopened.load()
        let back = await reopened.game(g.id)
        XCTAssertEqual(back?.title, "Hades")
    }

    func testStatusChangesSetDatesAndLogEvents() async throws {
        let e = try make()
        let g = try await e.store.create(GameRecord.new(id: "g1", title: "Celeste", nowMs: 0, today: ""))
        e.clock.advance(60)
        try await e.store.setStatus(g.id, .playing)
        var now = await e.store.game(g.id)!
        XCTAssertEqual(now.startedDate, "2027-01-15", "first time playing sets the start date")
        XCTAssertEqual(now.ts, 1_800_000_060_000)
        e.clock.advance(86_400)
        try await e.store.setStatus(g.id, .completed)
        now = await e.store.game(g.id)!
        XCTAssertEqual(now.completedDate, "2027-01-16")
        XCTAssertEqual(now.startedDate, "2027-01-15")
        try await e.store.setStatus(g.id, .completed)
        try await e.store.setRating(g.id, 8.5)
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put"], "puts of the same game in a row collapse into one")
        let log = try ActivityLog(directory: e.dir.appendingPathComponent("Games")).read().events.map(\.kind.rawValue)
        XCTAssertEqual(log, ["created", "started", "completed", "rated"])
    }

    func testFormEditKeepsUnknownFields() async throws {
        let e = try make()
        var g = GameRecord.new(id: "g1", title: "Myst", nowMs: 0, today: "")
        g.raw["completedDateEstimated"] = .bool(true)
        g.raw["format"] = .string("Physical")
        g = try await e.store.create(g)
        var edited = g
        edited.title = "Myst (1993)"
        try await e.store.update(edited)
        let back = await e.store.game("g1")!
        XCTAssertEqual(back.title, "Myst (1993)")
        XCTAssertEqual(back.raw["completedDateEstimated"], .bool(true))
        XCTAssertEqual(back.raw["format"], .string("Physical"))
    }

    func testDeleteRemovesLocallyQueuesDeleteAndDropsPendingUploads() async throws {
        let e = try make()
        let g = try await e.store.create(GameRecord.new(id: "g1", title: "Portal", nowMs: 0, today: ""))
        let r = try await e.store.addScreenshot(gameId: g.id, data: Data("img".utf8), ext: "jpg", thumb: nil)
        XCTAssertEqual(r, .added(filename: "g1_\(SHA256.hex(Data("img".utf8)).prefix(8)).jpg"))
        try await e.store.delete(g.id)
        let gone = await e.store.game("g1")
        XCTAssertNil(gone)
        let shots = await e.store.snapshot().screenshots
        XCTAssertTrue(shots.isEmpty)
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put", "game.delete"])
        let log = try ActivityLog(directory: e.dir.appendingPathComponent("Games")).read().events.map(\.kind.rawValue)
        XCTAssertEqual(log.last, "deleted")
    }

    func testScreenshotDedupeAndStaging() async throws {
        let e = try make()
        _ = try await e.store.create(GameRecord.new(id: "g1", title: "Portal", nowMs: 0, today: ""))
        let first = try await e.store.addScreenshot(gameId: "g1", data: Data("img".utf8), ext: "PNG", thumb: (Data("t".utf8), "image/webp"))
        guard case .added(let name) = first else { return XCTFail() }
        XCTAssertTrue(name.hasSuffix(".png"))
        let again = try await e.store.addScreenshot(gameId: "g1", data: Data("img".utf8), ext: "png", thumb: nil)
        XCTAssertEqual(again, .duplicate)
        let staged = await e.store.localFile(.screenshots, name)
        XCTAssertNotNil(staged)
        let shot = await e.store.snapshot().screenshots.first
        XCTAssertEqual(shot?.pendingUpload, true)
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put", "screenshot.upload"])
    }

    func testTagsDeleteRemovesTheLabelFromGamesAndRenameRewritesIt() async throws {
        let e = try make()
        let tag = try await e.store.createTag(label: "VN")
        var g = GameRecord.new(id: "g1", title: "Doki", nowMs: 0, today: "")
        g.tags = ["VN", "Other"]
        _ = try await e.store.create(g)
        try await e.store.renameTag(tag.id, to: "Visual Novels")
        var back = await e.store.game("g1")!
        XCTAssertEqual(back.tags, ["Visual Novels", "Other"])
        try await e.store.deleteTag(tag.id)
        back = await e.store.game("g1")!
        XCTAssertEqual(back.tags, ["Other"])
        let tags = await e.store.snapshot().tags
        XCTAssertTrue(tags.isEmpty)
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["tags.put", "game.put", "tags.put", "game.put", "tag.delete", "game.put"])
    }

    func testCustomCoverIsStagedAndReplacesTheIGDBCover() async throws {
        let e = try make()
        var g = GameRecord.new(id: "g1", title: "X", nowMs: 0, today: "")
        g.coverUrl = "https://images.igdb.com/a.jpg"
        _ = try await e.store.create(g)
        try await e.store.setCustomCover(gameId: "g1", jpeg: Data([0xFF, 0xD8]))
        let back = await e.store.game("g1")!
        XCTAssertTrue(back.cover.hasPrefix("cover_g1_"))
        XCTAssertTrue(back.cover.hasSuffix(".jpg"))
        XCTAssertEqual(back.coverUrl, "", "the web prefers coverUrl, so a custom cover must clear it to be seen")
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put", "cover.upload", "game.put"])
    }

    func testSaveUsesTheSharedNameAndAvoidsCollisions() async throws {
        let e = try make()
        var a = GameRecord.new(id: "aaaaaa11", title: "Myst", nowMs: 0, today: "")
        a.platform = "PC"
        a.saveFile = "Myst (PC).zip"
        _ = try await e.store.create(a)
        var b = GameRecord.new(id: "bbbbbb22", title: "Myst", nowMs: 0, today: "")
        b.platform = "PC"
        _ = try await e.store.create(b)
        try await e.store.attachSave(gameId: "bbbbbb22", zip: Data([0x50, 0x4B]))
        let back = await e.store.game("bbbbbb22")!
        XCTAssertEqual(back.saveFile, "Myst (PC) [bbbbbb].zip")
        try await e.store.removeSave(gameId: "bbbbbb22")
        let cleared = await e.store.game("bbbbbb22")!
        XCTAssertEqual(cleared.saveFile, "")
        let k = await kinds(e.queue)
        XCTAssertEqual(k, ["game.put", "game.put", "save.upload", "game.put", "save.delete", "game.put"])
    }

    func testPullMergesRespectsPendingAndTombstonesAndAdvancesTheCursor() async throws {
        let e = try make()
        _ = try await e.store.create(GameRecord.new(id: "mine", title: "Pending", nowMs: 0, today: ""))
        var remoteMine = GameRecord.new(id: "mine", title: "Server", nowMs: 0, today: "")
        remoteMine.ts = 1_900_000_000_000
        var newer = GameRecord.new(id: "r1", title: "From the web", nowMs: 0, today: "")
        newer.ts = 5
        let state = HalfFrogAPI.SyncState(games: [remoteMine, newer], tags: [GameTag(id: "1", label: "VN", hidden: false, ts: 3)],
                                          screenshots: [GameScreenshot(filename: "r1_aaaaaaaa.jpg", gameId: "r1", timestamp: 10)],
                                          deletedGames: [], deletedScreenshots: [], deletedTags: [], cursor: 777, full: false)
        let toPush = try await e.store.merge(state, pending: ["mine"])
        XCTAssertEqual(toPush, [])
        let mine = await e.store.game("mine")
        XCTAssertEqual(mine?.title, "Pending", "a queued edit is never overwritten by a pull")
        let r1 = await e.store.game("r1")
        XCTAssertEqual(r1?.title, "From the web")
        let snap = await e.store.snapshot()
        XCTAssertEqual(snap.tags.map(\.label), ["VN"])
        XCTAssertEqual(snap.screenshots.map(\.filename), ["r1_aaaaaaaa.jpg"])
        let cursor = await e.store.cursor
        XCTAssertEqual(cursor, 777)

        // a later delta deletes r1 and its screenshot; a re-uploaded screenshot newer than its tombstone stays (bug 8.4)
        let del = HalfFrogAPI.SyncState(games: [], tags: [], screenshots: [GameScreenshot(filename: "mine_bbbbbbbb.jpg", gameId: "mine", timestamp: 50)],
                                        deletedGames: [MergeTombstone(id: "r1", timestamp: 9)],
                                        deletedScreenshots: [MergeTombstone(id: "r1_aaaaaaaa_jpg", timestamp: 20),
                                                             MergeTombstone(id: "mine_bbbbbbbb_jpg", timestamp: 40)],
                                        deletedTags: [], cursor: 800, full: false)
        _ = try await e.store.merge(del, pending: [])
        let r1gone = await e.store.game("r1")
        XCTAssertNil(r1gone)
        let shots = await e.store.snapshot().screenshots.map(\.filename)
        XCTAssertEqual(shots, ["mine_bbbbbbbb.jpg"])
    }

    func testFullPullPushesLocalOnlyGamesAndPullReturnsThem() async throws {
        let e = try make()
        // A game that exists only here (e.g. queue lost) is pushed again after a full pull.
        _ = try await e.store.create(GameRecord.new(id: "only-here", title: "Local", nowMs: 0, today: ""))
        let full = HalfFrogAPI.SyncState(games: [], tags: [], screenshots: [], deletedGames: [], deletedScreenshots: [],
                                         deletedTags: [], cursor: 1, full: true)
        let push = try await e.store.merge(full, pending: [])
        XCTAssertEqual(push, ["only-here"])
    }

    func testPutOutcomes() async throws {
        let e = try make()
        _ = try await e.store.create(GameRecord.new(id: "g", title: "Mine", nowMs: 0, today: ""))
        var server = GameRecord.new(id: "g", title: "Theirs", nowMs: 0, today: "")
        server.ts = 1_900_000_000_000
        await e.store.applyPut(id: "g", outcome: .older(serverCopy: server))
        let replaced = await e.store.game("g")
        XCTAssertEqual(replaced?.title, "Theirs")
        await e.store.applyPut(id: "g", outcome: .older(serverCopy: nil))
        let needsFull = await e.store.needsFullPull
        XCTAssertTrue(needsFull)
        await e.store.applyPut(id: "g", outcome: .deleted)
        let gone = await e.store.game("g")
        XCTAssertNil(gone)
    }

    func testPlaySessionsAndActivityForAGame() async throws {
        let e = try make()
        _ = try await e.store.create(GameRecord.new(id: "g", title: "Tetris", nowMs: 0, today: ""))
        try await e.store.logSession(gameId: "g", minutes: 45, at: e.clock.now)
        let events = await e.store.activity(for: "g")
        XCTAssertEqual(events.first?.kind, .played, "newest first")
        XCTAssertEqual(events.first?.value, 45)
        XCTAssertThrowsError(try { throw GamesStoreError.invalid("x") }())
        do {
            try await e.store.logSession(gameId: "g", minutes: 0, at: e.clock.now)
            XCTFail("zero minutes")
        } catch {}
    }

    func testSearchItemsFollowTheStore() async throws {
        let e = try make()
        _ = try await e.store.create(GameRecord.new(id: "g", title: "Outer Wilds", nowMs: 0, today: ""))
        let items = await e.store.searchItems()
        XCTAssertEqual(items.map(\.title), ["Outer Wilds"])
    }
}
