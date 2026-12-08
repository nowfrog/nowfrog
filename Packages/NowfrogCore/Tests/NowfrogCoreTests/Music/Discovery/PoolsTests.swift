import XCTest
@testable import NowfrogCore

/// Seed A (track t1). Similar of A: B, C. Similar of B: A (seed), C (already similar), D; similar of C: E. Far = D, E.
private func graph() -> FakeSourceData {
    FakeSourceData(radio: ["t1": tracksOf("r", 5)], artists: [
        "A": FakeArtist(topTracks: tracksOf("a", 3), similar: [art("B"), art("C")]),
        "B": FakeArtist(topTracks: tracksOf("b", 3), similar: [art("A"), art("C"), art("D")]),
        "C": FakeArtist(topTracks: tracksOf("c", 3), similar: [art("E")]),
        "D": FakeArtist(topTracks: tracksOf("d", 3), similar: []),
        "E": FakeArtist(topTracks: tracksOf("e", 3), similar: []),
    ])
}

private func graph(_ edit: (inout FakeSourceData) -> Void) -> FakeSourceData {
    var d = graph()
    edit(&d)
    return d
}

private let seeds = PoolSeeds(tracks: [track("t1", "Seme", artistId: "A")], artistIds: ["A"])

/// Port of SF `src/core/discovery/pools.test.ts`.
final class PoolsTests: XCTestCase {
    // MARK: gatherPools

    func test_gatherPools_raccoglie_radio_simili_e_lontani() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            let p = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000))
            XCTAssertEqual(trackIds(p.radio), ["r1", "r2", "r3", "r4", "r5"])
            XCTAssertEqual(trackIds(p.similar).sorted(), ["b1", "b2", "b3", "c1", "c2", "c3"])
            XCTAssertEqual(trackIds(p.far).sorted(), ["d1", "d2", "d3", "e1", "e2", "e3"])
            // Tracks of different artists alternate.
            XCTAssertNotEqual(p.similar[0].id.first, p.similar[1].id.first)
        }
    }

    func test_gatherPools_con_far_false_non_chiede_i_simili_dei_simili() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            let p = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: false, timeoutMs: 6000))
            XCTAssertEqual(p.far, [])
            XCTAssertFalse(src.calls.contains("getArtist:D"))
            XCTAssertFalse(src.calls.contains("getArtist:E"))
        }
    }

    func test_gatherPools_radio_da_al_massimo_3_brani_seme_e_al_massimo_6_simili() async throws {
        try await onDiscovery {
            let many = (0..<10).map { art("S\($0)") }
            let src = FakeDiscoverySource(FakeSourceData(artists: ["A": FakeArtist(similar: many)]))
            _ = try await gatherPools(src, seeds: PoolSeeds(tracks: tracksOf("t", 5), artistIds: ["A"]), options: GatherOptions(far: false, timeoutMs: 6000))
            XCTAssertEqual(src.calls.filter { $0.hasPrefix("getRadio:") }, ["getRadio:t1", "getRadio:t2", "getRadio:t3"])
            XCTAssertEqual(src.calls.filter { $0.hasPrefix("getArtist:S") }.count, 6)
        }
    }

    func test_gatherPools_al_massimo_3_richieste_in_parallelo() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            _ = try await gatherPools(src, seeds: PoolSeeds(tracks: tracksOf("t", 3), artistIds: ["A"]), options: GatherOptions(far: true, timeoutMs: 6000))
            XCTAssertLessThanOrEqual(src.maxInFlight, 3)
            XCTAssertGreaterThan(src.maxInFlight, 1)
        }
    }

    func test_gatherPools_un_artista_che_fallisce_non_blocca_gli_altri() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph { $0.failures = ["getArtist:B"] })
            let p = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000))
            XCTAssertEqual(trackIds(p.similar).sorted(), ["c1", "c2", "c3"])
            XCTAssertEqual(trackIds(p.far).sorted(), ["e1", "e2", "e3"])
        }
    }

    func test_gatherPools_se_tutte_le_richieste_falliscono_rifiuta_rete_assente() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph { $0.failures = ["*"] })
            do {
                _ = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000))
                XCTFail("doveva rifiutare")
            } catch {}
        }
    }

    func test_gatherPools_richieste_concluse_senza_candidati_pool_vuoti_e_completi_nessun_errore() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(FakeSourceData(radio: ["t1": []], artists: ["A": FakeArtist(similar: [])]))
            let p = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000))
            XCTAssertEqual(p, GatheredPools(radio: [], similar: [], far: [], complete: true))
        }
    }

    // MARK: with fake timers

    func test_con_timer_finti_un_gruppo_lento_resta_vuoto_dopo_il_timeout() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let src = FakeDiscoverySource(graph { $0.delays = ["getRadio:t1": .infinity] })
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000)) }
            await clock.advance(5999)
            XCTAssertNil(promise.value)
            await clock.advance(1)
            let p = try settled(promise)
            XCTAssertEqual(p.radio, [])
            XCTAssertEqual(p.similar.count, 6)
            XCTAssertEqual(p.far.count, 6)
        }
    }

    func test_con_timer_finti_i_lontani_hanno_il_loro_tempo_dopo_i_simili() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let src = FakeDiscoverySource(graph { $0.delays = ["getArtist:D": 5000, "getArtist:E": 5000, "getArtist:B": 4000] })
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000)) }
            await clock.advance(12_000)
            let p = try settled(promise)
            XCTAssertEqual(p.similar.count, 6)
            XCTAssertEqual(p.far.count, 6)
        }
    }

    func test_con_timer_finti_un_gruppo_che_scade_tiene_i_risultati_gia_arrivati() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            // B never answers: similar keeps C, far starts from the arrived details (E, similar of C).
            let src = FakeDiscoverySource(graph { $0.delays = ["getArtist:B": .infinity] })
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000)) }
            await clock.advance(6000)
            let p = try settled(promise)
            XCTAssertEqual(trackIds(p.similar).sorted(), ["c1", "c2", "c3"])
            XCTAssertEqual(trackIds(p.far).sorted(), ["e1", "e2", "e3"])
        }
    }

    func test_con_timer_finti_con_1_3_s_per_richiesta_e_f_1_simili_e_lontani_non_restano_vuoti() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            var artists: [String: FakeArtist] = [:]
            let seedIds = ["A1", "A2", "A3", "A4", "A5"]
            for (i, id) in seedIds.enumerated() {
                artists[id] = FakeArtist(topTracks: tracksOf("\(id.lowercased())-", 2), similar: [art("S\(i)a"), art("S\(i)b")])
                for s in ["a", "b"] {
                    artists["S\(i)\(s)"] = FakeArtist(topTracks: tracksOf("s\(i)\(s)-", 3), similar: [art("F\(i)\(s)")])
                    artists["F\(i)\(s)"] = FakeArtist(topTracks: tracksOf("f\(i)\(s)-", 3))
                }
            }
            let src = FakeDiscoverySource(FakeSourceData(radio: ["t1": tracksOf("r", 5)], artists: artists, defaultDelay: 1300))
            let promise = spawn {
                try await gatherPools(src, seeds: PoolSeeds(tracks: tracksOf("t", 3), artistIds: seedIds), options: GatherOptions(far: true, timeoutMs: 6000))
            }
            await clock.advance(20_000)
            let p = try settled(promise)
            XCTAssertGreaterThan(p.radio.count, 0)
            XCTAssertGreaterThan(p.similar.count, 0)
            XCTAssertGreaterThan(p.far.count, 0)
            // At most 3 seed artists.
            let seedCalls = src.calls.filter { $0.hasPrefix("getArtist:A") && $0.count == "getArtist:A1".count }
            XCTAssertEqual(seedCalls, ["getArtist:A1", "getArtist:A2", "getArtist:A3"])
        }
    }

    func test_con_timer_finti_se_ogni_gruppo_scade_senza_risultati_rifiuta_rete_lenta_non_una_risposta_vuota() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let src = FakeDiscoverySource(graph { $0.defaultDelay = 7000 })
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000)) }
            await clock.advance(6000)
            XCTAssertTrue(settledError(promise) is GatherTimeoutError)
        }
    }

    func test_con_timer_finti_un_gruppo_scaduto_con_altri_gruppi_pronti_pool_usabili_ma_incompleti() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let src = FakeDiscoverySource(graph { $0.delays = ["getRadio:t1": .infinity] })
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: false, timeoutMs: 6000)) }
            await clock.advance(6000)
            let p = try settled(promise)
            XCTAssertEqual(p.similar.count, 6)
            XCTAssertFalse(p.complete)
        }
    }

    func test_con_timer_finti_la_scadenza_chiude_subito_i_gruppi_non_pronti() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let src = FakeDiscoverySource(graph { $0.delays = ["getArtist:B": .infinity, "getArtist:C": .infinity] })
            let deadline = DiscoveryDeadline()
            let promise = spawn { try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000, deadline: deadline)) }
            await clock.advance(10)
            deadline.fire()
            await clock.advance(0)
            let p = try settled(promise)
            XCTAssertEqual(p.radio.count, 5)
            XCTAssertEqual(p.similar, [])
            XCTAssertEqual(p.far, [])
        }
    }

    // MARK: withArtistCache

    func test_withArtistCache_non_richiede_due_volte_lo_stesso_artista_entro_il_TTL() async throws {
        try await onDiscovery {
            let t = TestNow(0)
            let src = FakeDiscoverySource(graph())
            let cached = ArtistCachedSource(src, ttlMs: 1000, now: t.msDouble)
            _ = try await cached.getArtist("A")
            await runEach([0, 1]) { _, _ in _ = try? await cached.getArtist("A") }
            XCTAssertEqual(src.calls.filter { $0 == "getArtist:A" }.count, 1)
            t.value = 1001
            _ = try await cached.getArtist("A")
            XCTAssertEqual(src.calls.filter { $0 == "getArtist:A" }.count, 2)
        }
    }

    func test_withArtistCache_non_tiene_in_cache_gli_errori_e_rispetta_il_massimo_di_voci() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph { $0.failures = ["getArtist:Z"] })
            let cached = ArtistCachedSource(src, max: 2)
            for _ in 0..<2 {
                do { _ = try await cached.getArtist("Z"); XCTFail("doveva rifiutare") } catch {}
            }
            XCTAssertEqual(src.calls.filter { $0 == "getArtist:Z" }.count, 2)
            _ = try await cached.getArtist("A")
            _ = try await cached.getArtist("B")
            _ = try await cached.getArtist("C") // A goes out
            _ = try await cached.getArtist("B")
            _ = try await cached.getArtist("A")
            XCTAssertEqual(src.calls.filter { $0 == "getArtist:B" }.count, 1)
            XCTAssertEqual(src.calls.filter { $0 == "getArtist:A" }.count, 2)
        }
    }

    func test_withArtistCache_le_altre_chiamate_passano_alla_sorgente() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            let cached = ArtistCachedSource(src)
            let radio = try await cached.getRadio("t1")
            XCTAssertEqual(radio.count, 5)
            XCTAssertEqual(src.calls, ["getRadio:t1"])
        }
    }

    // MARK: durations of the top tracks

    private static let noDurations = ArtistOptions(topTrackDurations: false)

    func test_durate_gatherPools_non_chiede_mai_le_durate_dei_brani_popolari_nessuna_richiesta_in_piu() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            _ = try await gatherPools(src, seeds: seeds, options: GatherOptions(far: true, timeoutMs: 6000))
            XCTAssertGreaterThanOrEqual(src.artistOpts.count, 5)
            for o in src.artistOpts { XCTAssertEqual(o, PoolsTests.noDurations) }
        }
    }

    func test_durate_withArtistCache_chiede_sempre_le_pagine_senza_durate_throttled_inoltra_le_opzioni() async throws {
        try await onDiscovery {
            let src = FakeDiscoverySource(graph())
            _ = try await ArtistCachedSource(src).getArtist("A")
            _ = try await ThrottledSource(src, max: 3).getArtist("B", options: PoolsTests.noDurations)
            XCTAssertEqual(src.artistOpts, [PoolsTests.noDurations, PoolsTests.noDurations])
        }
    }
}
