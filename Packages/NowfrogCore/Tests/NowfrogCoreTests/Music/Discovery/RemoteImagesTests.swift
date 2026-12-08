import XCTest
@testable import NowfrogCore

private actor MemoryImages: RemoteImageStore {
    private var rows: [String: CachedRemoteImage]
    private(set) var saved: [(String, String?)] = []
    init(_ initial: [String: CachedRemoteImage] = [:]) { rows = initial }
    func remoteImages(_ kind: RemoteImageKind, _ keys: [String]) async throws -> [String: CachedRemoteImage] {
        var out: [String: CachedRemoteImage] = [:]
        for k in keys { if let r = rows[k] { out[k] = r } }
        return out
    }
    func saveRemoteImage(_ kind: RemoteImageKind, _ key: String, _ url: String?) async throws {
        saved.append((key, url))
        rows[key] = CachedRemoteImage(url: url, fetchedAt: 0)
    }
}

private let day = DiscoveryPeriods.dayMs
private let nowMs = 100 * DiscoveryPeriods.dayMs

/// Port of SF `src/core/discovery/remoteImages.test.ts`. SF maps (`null` = YouTube has none) become `[String: String?]`.
final class RemoteImagesTests: XCTestCase {
    func test_remoteImageStale_trovate_valide_14_giorni_non_trovate_3_mai_chieste_subito() {
        XCTAssertTrue(RemoteImages.stale(nil, now: nowMs))
        XCTAssertFalse(RemoteImages.stale(CachedRemoteImage(url: "u", fetchedAt: nowMs - 13 * day), now: nowMs))
        XCTAssertTrue(RemoteImages.stale(CachedRemoteImage(url: "u", fetchedAt: nowMs - 14 * day), now: nowMs))
        XCTAssertFalse(RemoteImages.stale(CachedRemoteImage(fetchedAt: nowMs - 2 * day), now: nowMs))
        XCTAssertTrue(RemoteImages.stale(CachedRemoteImage(fetchedAt: nowMs - 3 * day), now: nowMs))
    }

    func test_loadRemoteImages_mostra_subito_la_cache_chiede_solo_le_mancanti_o_scadute_e_salva_anche_le_non_trovate() async throws {
        let library = MemoryImages([
            "a": CachedRemoteImage(url: "ua", fetchedAt: nowMs),
            "b": CachedRemoteImage(url: "old-b", fetchedAt: nowMs - 20 * day),
            "c": CachedRemoteImage(fetchedAt: nowMs),
        ])
        try await onDiscovery {
            let asked = Box<[String]>([])
            let seen = Box<[RemoteImages.Known]>([])
            let deps = RemoteImages.Deps(library: library, fetch: { k in
                await AskedKeys.append(asked, k)
                return k == "b" ? "new-b" : nil
            }, now: { nowMs })
            try await RemoteImages.load(.artist, keys: ["a", "b", "c", "d", "d"], deps: deps, onChange: { seen.value!.append($0) })
            XCTAssertEqual(asked.value!.sorted(), ["b", "d"])
            XCTAssertEqual(seen.value!.first, ["a": "ua", "b": "old-b", "c": String?.none])
            XCTAssertEqual(seen.value!.last, ["a": "ua", "b": "new-b", "c": String?.none, "d": String?.none])
        }
        let saved = await library.saved.map { [$0.0, $0.1 ?? "undefined"] }.sorted { $0[0] < $1[0] }
        XCTAssertEqual(saved, [["b", "new-b"], ["d", "undefined"]])
    }

    func test_loadRemoteImages_un_errore_di_rete_non_si_salva_e_la_chiave_resta_non_nota() async throws {
        let library = MemoryImages()
        try await onDiscovery {
            let last = Box<RemoteImages.Known>([:])
            let deps = RemoteImages.Deps(library: library, fetch: { k in
                if k == "x" { throw FakeError("rete") }
                return "uy"
            }, now: { nowMs })
            try await RemoteImages.load(.mood, keys: ["x", "y"], deps: deps, onChange: { last.value = $0 })
            XCTAssertNil(last.value!["x"])
            XCTAssertEqual(last.value!["y"], .some("uy"))
        }
        let saved = await library.saved.map { [$0.0, $0.1 ?? "undefined"] }
        XCTAssertEqual(saved, [["y", "uy"]])
    }

    func test_loadRemoteImages_annullata_nessuna_richiesta_e_nessun_aggiornamento() async throws {
        let library = MemoryImages()
        try await onDiscovery {
            let calls = Calls()
            let updates = Calls()
            let deps = RemoteImages.Deps(library: library, fetch: { _ in await calls.hit(); return "u" }, now: { nowMs })
            try await RemoteImages.load(.artist, keys: ["x"], deps: deps, onChange: { _ in updates.hit() }, isCancelled: { true })
            XCTAssertEqual(calls.count, 0)
            XCTAssertEqual(updates.count, 0)
        }
    }
}

/// Records the asked keys from the nonisolated fetch closure.
private enum AskedKeys {
    @DiscoveryActor static func append(_ box: Box<[String]>, _ k: String) { box.value!.append(k) }
}
