import XCTest
@testable import NowfrogCore

/// A fake FrogShop Worker: answers the phone routes from a small in-memory table and records what it was asked.
final class FakeFrogShop: @unchecked Sendable {
    let lock = NSLock()
    var hasMirror = true
    var nextId = 1_000_000
    var created: [String: Int] = [:]
    var log: [String] = []
    var photoBodies: [Data] = []
    var mirrorAnswer = #"{"adesso":"2026-12-08T10:00:00.000Z","completo":true,"righe":{"recipiente":[{"id":1,"numero":"1"}],"oggetto":[{"id":5,"titolo":"Vecchio","recipiente_id":1,"stato":"in_vendita","creato_il":"2026-09-01T00:00:00.000Z"}]},"cancellazioni":[]}"#
    var failNext: HTTPResponse?

    func handle(_ r: HTTPRequest) throws -> HTTPResponse {
        try lock.withLock {
            let path = r.url.path
            log.append("\(r.method) \(path)")
            if let f = failNext { failNext = nil; return f }
            if r.headers["Cookie"] != "sessione=tok" && path != "/api/accesso" { return MockTransport.json(401, #"{"errore":"non autorizzato"}"#) }
            switch (r.method, path) {
            case ("POST", "/api/accesso"):
                return HTTPResponse(status: 200, headers: ["Set-Cookie": "sessione=tok; HttpOnly; Path=/"], body: Data(#"{"dentro":true}"#.utf8))
            case ("GET", "/api/specchio"):
                return hasMirror ? MockTransport.json(200, mirrorAnswer) : HTTPResponse(status: 404)
            case ("GET", "/api/stanza"):
                return MockTransport.json(200, #"{"misure":{"larghezza":5.25,"altezza":2.28,"profondita":7.69},"recipienti":[{"id":1,"numero":"1","pos_x":0.2,"pos_y":0,"pos_z":3}]}"#)
            case ("GET", "/api/recipiente/1"):
                return MockTransport.json(200, #"{"risultati":[{"id":5,"titolo":"Vecchio","stato":"in_vendita","cestinato_il":null,"recipiente_numero":"1","recipiente_nome":null,"foto_id":77}]}"#)
            case ("GET", "/api/cestino"):
                return MockTransport.json(200, #"{"risultati":[{"id":6,"titolo":"Venduto","stato":"venduto","cestinato_il":"2026-11-01T00:00:00.000Z","recipiente_numero":"1","recipiente_nome":null,"foto_id":null}]}"#)
            case ("POST", "/api/articolo"):
                let body = try JSONSerialization.jsonObject(with: r.body ?? Data()) as! [String: Any]
                let ref = body["rif"] as? String ?? UUID().uuidString
                let id = created[ref] ?? { nextId += 1; return nextId }()
                created[ref] = id
                return MockTransport.json(200, #"{"oggetto_id":\#(id),"annuncio_id":null}"#)
            case ("GET", _) where path.hasPrefix("/api/oggetto/"):
                let id = path.split(separator: "/").last!
                return MockTransport.json(200, #"{"oggetto":{"id":\#(id),"titolo":"Bici","stato":"in_vendita","creato_il":"2026-12-08T09:00:00.000Z"},"foto":[],"annunci":[]}"#)
            case ("POST", _) where path.hasSuffix("/foto"):
                photoBodies.append(r.body ?? Data())
                return MockTransport.json(200, #"{"foto_id":2000001}"#)
            case ("POST", _) where path.hasPrefix("/api/oggetto/"):
                if path.hasSuffix("/correggi"), let body = r.body, String(decoding: body, as: UTF8.self).contains("\"titolo\":\"\"") {
                    return MockTransport.json(400, #"{"errore":"serve un titolo"}"#)
                }
                return MockTransport.json(200, #"{"fatto":true}"#)
            default:
                return HTTPResponse(status: 404)
            }
        }
    }
}

final class ShopSyncTests: XCTestCase {
    struct Rig {
        let store: ShopStore
        let adapter: ShopSyncAdapter
        let queue: SyncQueue
        let engine: SyncEngine
        let monitor: ConnectionMonitor
        let server: FakeFrogShop
        let transport: MockTransport
        let dir: URL
    }

    func makeRig(loggedIn: Bool = true) throws -> Rig {
        let dir = try makeTempDir(self)
        let state = JSONFileStore(directory: dir.appendingPathComponent("state"))
        let queue = SyncQueue(store: state)
        let monitor = ConnectionMonitor(store: state)
        let server = FakeFrogShop()
        let transport = MockTransport { try server.handle($0) }
        let store = ShopStore(mirrors: MirrorStore(store: state), stateStore: state, queue: queue,
                              activityDirectory: dir.appendingPathComponent("Shop"),
                              uploadsDirectory: dir.appendingPathComponent("uploads"),
                              photoCacheDirectory: dir.appendingPathComponent("cache"),
                              now: { ShopDate.parse("2026-12-08T10:00:00.000Z")! })
        let base = URL(string: "https://shop.example")!
        let adapter = ShopSyncAdapter(store: store) {
            loggedIn ? FrogShopAPI(baseURL: base, session: "tok", transport: transport) : nil
        }
        let engine = SyncEngine(queue: queue, monitor: monitor, adapters: [adapter], now: { Date() })
        return Rig(store: store, adapter: adapter, queue: queue, engine: engine, monitor: monitor, server: server,
                   transport: transport, dir: dir)
    }

    func testLoginReturnsTheSessionCookie() async throws {
        let server = FakeFrogShop()
        let t = MockTransport { try server.handle($0) }
        let token = try await FrogShopAPI.login(baseURL: URL(string: "https://shop.example")!, password: "pw", transport: t)
        XCTAssertEqual(token, "tok")
        XCTAssertEqual(t.requests.first?.body, Data(#"{"password":"pw"}"#.utf8))
    }

    func testOfflineCreateThenPhotoIsSentInOrderWithTheServerId() async throws {
        let rig = try makeRig()
        let id = try await rig.store.create(title: "Bici", containerId: nil, link: nil)
        XCTAssertLessThan(id, 0)
        try await rig.store.addPhoto(itemId: id, jpeg: Data([0xFF, 0xD8, 0xFF, 0x01]))
        var catalog = await rig.store.catalog()
        XCTAssertEqual(catalog.item(id)?.title, "Bici")
        XCTAssertEqual(catalog.photos(of: id).first?.isLocal, true)
        let pending = await rig.queue.pendingCount(for: .frogshop)
        XCTAssertEqual(pending, 2)

        await rig.engine.sync(.frogshop)

        let left = await rig.queue.pendingCount(for: .frogshop)
        XCTAssertEqual(left, 0)
        XCTAssertTrue(rig.server.log.contains("POST /api/oggetto/1000001/foto"), "\(rig.server.log)")
        XCTAssertEqual(rig.server.photoBodies.first, Data([0xFF, 0xD8, 0xFF, 0x01]))
        let serverId = await rig.store.serverId(for: id)
        XCTAssertEqual(serverId, 1_000_001)
        // The upload became the cached thumbnail and left the uploads folder.
        XCTAssertTrue(fileExists(rig.dir.appendingPathComponent("cache/2000001.jpg")))
        let uploads = (try? FileManager.default.contentsOfDirectory(atPath: rig.dir.appendingPathComponent("uploads").path)) ?? []
        XCTAssertEqual(uploads, [])
        catalog = await rig.store.catalog()
        XCTAssertNotNil(catalog.item(5))                            // the mirror arrived
        let status = await rig.monitor.status(.frogshop)
        XCTAssertEqual(status.state, .synced)
    }

    func testCreateRetrySendsTheSameRef() async throws {
        let rig = try makeRig()
        _ = try await rig.store.create(title: "Bici", containerId: nil, link: nil)
        rig.server.failNext = HTTPResponse(status: 503)
        await rig.engine.sync(.frogshop)
        await rig.engine.sync(.frogshop)
        XCTAssertEqual(rig.server.created.count, 1)
        let refs = rig.transport.requests.filter { $0.url.path == "/api/articolo" }.map { r -> String in
            let body = try? JSONSerialization.jsonObject(with: r.body ?? Data()) as? [String: Any]
            return body?["rif"] as? String ?? ""
        }
        XCTAssertEqual(refs.count, 2)
        XCTAssertEqual(Set(refs).count, 1)
        XCTAssertFalse(refs[0].isEmpty)
    }

    func testServerRefusalIsSetAsideWithItsMessage() async throws {
        let rig = try makeRig()
        await rig.engine.sync(.frogshop)
        try await rig.store.perform(.setNote(itemId: 5, note: "x"))
        rig.server.failNext = MockTransport.json(400, #"{"errore":"serve un titolo"}"#)
        await rig.engine.sync(.frogshop)
        let failed = await rig.queue.failed()
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(failed.first?.reason, FrogShopError.needsServerUpdate.errorDescription)
    }

    func testMarkSoldShowsAtOnceAndLogsTheSaleAfterSync() async throws {
        let rig = try makeRig()
        await rig.engine.sync(.frogshop)
        try await rig.store.perform(.sold(itemId: 5, amount: Decimal(string: "9.99"), listingId: nil))
        var catalog = await rig.store.catalog()
        XCTAssertTrue(catalog.item(5)!.isSold)
        // The server now says it is sold.
        rig.server.mirrorAnswer = #"{"adesso":"2026-12-08T10:05:00.000Z","completo":false,"righe":{"oggetto":[{"id":5,"titolo":"Vecchio","recipiente_id":1,"stato":"venduto","cestinato_il":"2026-12-08T10:01:00.000Z","prezzo_finale":9.99,"creato_il":"2026-09-01T00:00:00.000Z","aggiornato_il":"2026-12-08T10:01:00.000Z"}]},"cancellazioni":[]}"#
        await rig.engine.sync(.frogshop)
        let mirrorCall = rig.transport.requests.last { $0.url.path == "/api/specchio" }
        XCTAssertEqual(mirrorCall?.url.query, "da=2026-12-08T09:58:00.000Z")   // cursor minus two minutes
        catalog = await rig.store.catalog()
        XCTAssertTrue(catalog.item(5)!.isSold)
        let events = await rig.store.activityEvents()
        XCTAssertEqual(events.filter { $0.kind == .created }.count, 1)   // backfilled once, not twice
        let sale = events.first { $0.kind == .sold }
        XCTAssertEqual(sale?.value, Decimal(string: "9.99"))
        XCTAssertEqual(sale?.at, ShopDate.parse("2026-12-08T10:01:00.000Z"))
    }

    func testIncrementalTombstoneRemovesTheItem() async throws {
        let base = ShopSnapshot(items: [ShopItem(id: 5, title: "a", updatedAt: "2026-12-01T00:00:00.000Z"),
                                        ShopItem(id: 6, title: "b", updatedAt: "2026-12-09T00:00:00.000Z")],
                                links: [ShopLink(itemId: 5, listingId: 9, updatedAt: "2026-12-01T00:00:00.000Z")],
                                complete: true, cursor: "2026-12-07T00:00:00.000Z")
        let json = #"{"adesso":"2026-12-08T10:00:00.000Z","completo":false,"righe":{},"cancellazioni":[{"tabella":"oggetto","riga_id":"5","cancellato_il":"2026-12-08T00:00:00.000Z"},{"tabella":"oggetto","riga_id":"6","cancellato_il":"2026-12-08T00:00:00.000Z"},{"tabella":"oggetto_annuncio","riga_id":"5-9","cancellato_il":"2026-12-08T00:00:00.000Z"}]}"#
        let answer = try JSONFileStore.makeDecoder().decode(FrogShopAPI.MirrorResponse.self, from: Data(json.utf8))
        let s = ShopMirrorMerge.apply(answer, to: base)
        XCTAssertNil(s.items[5])
        XCTAssertNotNil(s.items[6])          // newer than its tombstone
        XCTAssertTrue(s.links.isEmpty)
        XCTAssertEqual(s.cursor, "2026-12-08T10:00:00.000Z")
    }

    func testOldServerFallsBackToTheContainerRoutes() async throws {
        let rig = try makeRig()
        rig.server.hasMirror = false
        await rig.engine.sync(.frogshop)
        let catalog = await rig.store.catalog()
        XCTAssertEqual(catalog.item(5)?.containerId, 1)
        XCTAssertEqual(catalog.cover(of: 5)?.id, 77)
        XCTAssertTrue(catalog.item(6)!.isSold)
        XCTAssertEqual(catalog.item(6)?.containerId, 1)
        XCTAssertFalse(catalog.snapshot.complete)
        let status = await rig.monitor.status(.frogshop)
        XCTAssertEqual(status.state, .synced)
    }

    func testCopySurvivesARestart() async throws {
        let rig = try makeRig()
        await rig.engine.sync(.frogshop)
        let state = JSONFileStore(directory: rig.dir.appendingPathComponent("state"))
        let again = ShopStore(mirrors: MirrorStore(store: state), stateStore: state, queue: rig.queue,
                              activityDirectory: rig.dir.appendingPathComponent("Shop"),
                              uploadsDirectory: rig.dir.appendingPathComponent("uploads"),
                              photoCacheDirectory: rig.dir.appendingPathComponent("cache"))
        let catalog = await again.catalog()
        XCTAssertEqual(catalog.item(5)?.title, "Vecchio")
        XCTAssertTrue(catalog.snapshot.complete)
        let value = try await again.inventoryValue()
        XCTAssertEqual(value.total, 0)
        XCTAssertEqual(value.unpriced, 1)
    }

    func testValuationNeedsADownload() async throws {
        let rig = try makeRig()
        do {
            _ = try await rig.store.inventoryValue()
            XCTFail("expected notSynced")
        } catch {
            XCTAssertEqual(error as? FrogShopError, .notSynced)
        }
    }

    func testNotLoggedInReportsLogin() async throws {
        let rig = try makeRig(loggedIn: false)
        await rig.engine.sync(.frogshop)
        let status = await rig.monitor.status(.frogshop)
        XCTAssertEqual(status.state, .loginExpired)
    }

    // MARK: Progress (Sync Now's bar)

    actor Stages {
        var seen: [TaskProgress] = []
        func add(_ p: TaskProgress) { seen.append(p) }
    }

    func testSyncReportsCountedSendingThenDownloadStagesAndTheResult() async throws {
        let rig = try makeRig()
        let id = try await rig.store.create(title: "Bici", containerId: nil, link: nil)
        try await rig.store.addPhoto(itemId: id, jpeg: Data([0xFF, 0xD8, 0xFF, 0x01]))
        let stages = Stages()
        let outcome = await rig.engine.sync(.frogshop) { await stages.add($0) }
        XCTAssertEqual(outcome, .synced(sent: 2, setAside: 0))
        let lines = await stages.seen.map(\.line)
        XCTAssertEqual(lines, ["Sending changes… 0/2", "Sending changes… 1/2", "Sending changes… 2/2",
                               "Downloading the inventory…", "Saving the offline copy…"])
        let fractions = await stages.seen.map(\.fraction)
        XCTAssertEqual(fractions, [0, 0.5, 1, nil, nil])
        // The new item was already in the copy when it was sent: no sale, nothing ended, only what was sent is told.
        let changes = await rig.store.lastPullChanges()
        XCTAssertEqual(changes, ShopPullChanges())
        XCTAssertEqual(ShopSyncReport.result(outcome, changes: changes), .finished("Synced · 2 changes sent"))
    }

    func testResultLineTellsTheSalesTheDownloadBrought() async throws {
        let rig = try makeRig()
        await rig.engine.sync(.frogshop)
        // Sold elsewhere (the Surface, its eBay import, the connector): in the trash, its listing still `attivo`.
        rig.server.mirrorAnswer = #"{"adesso":"2026-12-08T11:00:00.000Z","completo":true,"righe":{"recipiente":[{"id":1,"numero":"1"}],"oggetto":[{"id":5,"titolo":"Vecchio","recipiente_id":1,"stato":"venduto","cestinato_il":"2026-12-08T10:30:00.000Z","creato_il":"2026-09-01T00:00:00.000Z"}],"annuncio":[{"id":50,"piattaforma":"ebay","stato":"attivo","prezzo":12}],"oggetto_annuncio":[{"oggetto_id":5,"annuncio_id":50}]},"cancellazioni":[]}"#
        let outcome = await rig.engine.sync(.frogshop) { _ in }
        let changes = await rig.store.lastPullChanges()
        XCTAssertEqual(changes, ShopPullChanges(newlySold: 1, listingsEnded: 0))
        XCTAssertEqual(ShopSyncReport.result(outcome, changes: changes), .finished("Synced · 1 sold moved to the Trash"))
        let catalog = await rig.store.catalog()
        XCTAssertTrue(catalog.trash.contains { $0.id == 5 })
        XCTAssertEqual(catalog.stateLabel(of: catalog.listing(50)!), "Sold")
        // Nothing new the next time.
        let again = await rig.engine.sync(.frogshop) { _ in }
        let none = await rig.store.lastPullChanges()
        XCTAssertEqual(ShopSyncReport.result(again, changes: none), .finished("Synced · up to date"))
    }

    func testFirstDownloadTellsNoSales() async throws {
        let rig = try makeRig()
        let outcome = await rig.engine.sync(.frogshop) { _ in }
        let changes = await rig.store.lastPullChanges()
        XCTAssertNil(changes)                      // everything is new: no "N sold" from an empty copy
        XCTAssertEqual(ShopSyncReport.result(outcome, changes: changes), .finished("Synced · up to date"))
    }

    func testOldServerCountsTheContainersItReads() async throws {
        let rig = try makeRig()
        rig.server.hasMirror = false
        let stages = Stages()
        _ = await rig.engine.sync(.frogshop) { await stages.add($0) }
        let lines = await stages.seen.map(\.line)
        XCTAssertEqual(lines, ["Downloading the inventory…", "Reading the room…", "Reading containers… 0/1",
                               "Reading containers… 1/1", "Reading the trash…", "Saving the offline copy…"])
    }

    func testFailureEndsWithAReadableError() async throws {
        let rig = try makeRig(loggedIn: false)
        let outcome = await rig.engine.sync(.frogshop) { _ in }
        XCTAssertEqual(outcome, .failed("The login expired: log in again to sync."))
        XCTAssertEqual(ShopSyncReport.result(outcome, changes: nil)?.phase, .failed)
        let offline = try makeRig()
        offline.server.failNext = HTTPResponse(status: 503)
        let busy = await offline.engine.sync(.frogshop) { _ in }
        XCTAssertEqual(busy, .failed("The server had a problem (error 503). Try again in a while."))
    }

    func testTaskProgressLines() {
        XCTAssertEqual(TaskProgress.running("Sending changes", done: 3, total: 7).line, "Sending changes… 3/7")
        XCTAssertEqual(TaskProgress.running("Downloading").line, "Downloading…")
        XCTAssertNil(TaskProgress.running("Downloading").fraction)
        XCTAssertNil(TaskProgress.running("Reading", done: 0, total: 0).fraction)
        XCTAssertEqual(TaskProgress.running("Reading", done: 9, total: 4).fraction, 1)
        XCTAssertEqual(TaskProgress.finished("Synced · up to date").line, "Synced · up to date")
        XCTAssertNil(TaskProgress.finished("Synced").fraction)
        XCTAssertNil(ShopSyncReport.result(.skipped, changes: nil))
        XCTAssertEqual(ShopSyncReport.result(.synced(sent: 1, setAside: 1), changes: ShopPullChanges(newlySold: 0, listingsEnded: 2)),
                       .finished("Synced · 2 listings ended · 1 change sent · 1 set aside (see Settings › Connections)"))
    }

    func testValidationRejectsBadInputBeforeQueueing() async throws {
        let rig = try makeRig()
        await rig.engine.sync(.frogshop)
        do {
            _ = try await rig.store.create(title: "  ", containerId: nil, link: nil)
            XCTFail("expected a refusal")
        } catch {}
        do {
            _ = try await rig.store.create(title: "x", containerId: nil, link: "https://subito.it/1")
            XCTFail("expected a refusal")
        } catch {}
        let pending = await rig.queue.pendingCount(for: .frogshop)
        XCTAssertEqual(pending, 0)
    }
}
