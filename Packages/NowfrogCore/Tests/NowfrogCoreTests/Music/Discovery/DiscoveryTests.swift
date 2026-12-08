import XCTest
@testable import NowfrogCore

private func songs(_ artistId: String, _ n: Int) -> [Track] {
    (0..<n).map { track("\(artistId)-\($0 + 1)", "Artista \(artistId)", title: "Canzone \(artistId) \($0 + 1)", artistId: artistId) }
}

/// Followed A and B (similar to each other), similar S1/S2, far F1/F2.
private func graph() -> FakeSourceData {
    FakeSourceData(artists: [
        "A": FakeArtist(topTracks: songs("A", 15), similar: [art("B"), art("S1")],
                        albums: [AlbumSummary(id: "A-al", title: "Album A", artists: ["Artista A"], year: "2026")]),
        "B": FakeArtist(topTracks: songs("B", 15), similar: [art("A"), art("S2")]),
        "S1": FakeArtist(topTracks: songs("S1", 15), similar: [art("F1")]),
        "S2": FakeArtist(topTracks: songs("S2", 15), similar: [art("F2")]),
        "F1": FakeArtist(topTracks: songs("F1", 15)),
        "F2": FakeArtist(topTracks: songs("F2", 15)),
    ], newReleases: [AlbumSummary(id: "grid-B", title: "Singolo B", artists: ["Artista B"], artistId: "B", kind: .single)])
}

private func offlineGraph(_ failures: [String] = ["*"]) -> FakeSourceData {
    var d = graph()
    d.failures = failures
    return d
}

/// SF beforeEach: fresh library following A and B, clock on Tuesday 17/11/2026 10:00 (Rome).
private func freshLibrary() async throws -> MusicLibrary {
    let lib = try await openMemoryLibrary()
    try await lib.followArtist(art("A"))
    try await lib.followArtist(art("B"))
    return lib
}

@DiscoveryActor
private func setupDiscovery(_ lib: MusicLibrary, _ clock: TestNow, _ data: FakeSourceData = graph()) -> (FakeDiscoverySource, Discovery) {
    let source = FakeDiscoverySource(data)
    let discovery = createDiscovery(source: source, library: lib, translator: { italian }, random: seededRandom(4), now: clock.ms, calendar: romeCalendar)
    return (source, discovery)
}

private func releaseSummary(_ rs: [NewRelease]) -> [[String]] { rs.map { [$0.id, $0.reason.rawValue] } }

/// Port of SF `src/core/discovery/index.test.ts` (TZ Europe/Rome as the SF test sets).
final class DiscoveryTests: XCTestCase {
    // MARK: createDiscovery

    func test_createDiscovery_espone_le_stazioni() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let (_, discovery) = setupDiscovery(lib, TestNow(romeMs(2026, 10, 17, 10)))
            let extender: any QueueExtender = discovery.stations.extender
            XCTAssertTrue(extender is Stations)
        }
    }

    func test_createDiscovery_Scoperte_della_settimana_stabili_per_la_settimana_nuove_da_lunedi_a_mezzanotte_locale() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let (source, discovery) = setupDiscovery(lib, clock)
            let first = try await discovery.weekly()
            XCTAssertEqual(first?.id, "weekly")
            XCTAssertEqual(first?.title, "Scoperte della settimana")
            XCTAssertEqual(first?.periodKey, "2026-11-16")
            XCTAssertGreaterThan(first?.tracks.count ?? 0, 0)
            let subtitle = first?.subtitle ?? ""
            XCTAssertNotNil(subtitle.range(of: #"^\d+ brani? mai ascoltat[io] · nuova ogni lunedì$"#, options: .regularExpression), subtitle)
            let calls = source.calls.count

            clock.value = romeMs(2026, 10, 22, 23, 59) // Sunday evening
            let sunday = try await discovery.weekly()
            XCTAssertEqual(sunday, first)
            // Also after a "restart" (new facade on the same library).
            let restarted = try await setupDiscovery(lib, clock).1.weekly()
            XCTAssertEqual(restarted, first)
            XCTAssertEqual(source.calls.count, calls)

            clock.value = romeMs(2026, 10, 23, 0, 1) // Monday 00:01
            let next = try await discovery.weekly()
            XCTAssertEqual(next?.periodKey, "2026-11-23")
        }
    }

    func test_createDiscovery_Scoperte_una_rigenerazione_senza_rete_tiene_quella_precedente() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let first = try await setupDiscovery(lib, clock).1.weekly()
            clock.value = romeMs(2026, 10, 24, 9)
            let offline = try await setupDiscovery(lib, clock, offlineGraph()).1.weekly()
            XCTAssertEqual(offline, first)
        }
    }

    func test_createDiscovery_Mix_giornalieri_stessi_tutto_il_giorno_nuovi_il_giorno_dopo_senza_mix_vecchi_in_piu() async throws {
        let lib = try await freshLibrary()
        // Yesterday there were 4 mixes.
        for n in 1...4 {
            try await lib.saveGeneratedPlaylist(GeneratedPlaylist(id: "daily:\(n)", title: "Mix \(n)", subtitle: "vecchio", periodKey: "2026-11-16",
                                                                  tracks: [track("old-\(n)", "Vecchio")], generatedAt: 1))
        }
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let (source, discovery) = setupDiscovery(lib, clock)
            let mixes = try await discovery.dailyMixes()
            XCTAssertEqual(mixes.map { [$0.id, $0.title, $0.subtitle, $0.periodKey] }, [["daily:1", "Mix 1", "Artista B, Artista A", "2026-11-17"]])
            let d2 = try await lib.generatedPlaylist("daily:2")
            XCTAssertNil(d2)
            let d4 = try await lib.generatedPlaylist("daily:4")
            XCTAssertNil(d4)
            let calls = source.calls.count

            clock.value = romeMs(2026, 10, 17, 23, 59)
            let same = try await discovery.dailyMixes()
            XCTAssertEqual(same, mixes)
            XCTAssertEqual(source.calls.count, calls)

            clock.value = romeMs(2026, 10, 18, 0, 1)
            let next = try await discovery.dailyMixes()
            XCTAssertEqual(next.map(\.periodKey), ["2026-11-18"])
        }
    }

    func test_createDiscovery_Mix_giornalieri_senza_ascolti_ne_seguiti_nessun_mix() async throws {
        let lib = try await freshLibrary()
        try await lib.unfollowArtist("A")
        try await lib.unfollowArtist("B")
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let mixes = try await setupDiscovery(lib, clock).1.dailyMixes()
            XCTAssertEqual(mixes, [])
            let weekly = try await setupDiscovery(lib, clock).1.weekly()
            XCTAssertNil(weekly)
        }
    }

    func test_createDiscovery_Nuove_uscite_in_cache_per_il_giorno_ricalcolate_il_giorno_dopo_tenute_se_la_rete_manca() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let (source, discovery) = setupDiscovery(lib, clock)
            let first = try await discovery.newReleases()
            XCTAssertEqual(releaseSummary(first), [["grid-B", "followed"], ["A-al", "followed"]])
            let raw = try await lib.setting("cache.newReleases") ?? "{}"
            let cached = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            XCTAssertEqual(cached?["periodKey"] as? String, "2026-11-17")
            let calls = source.calls.count
            let again = try await discovery.newReleases()
            XCTAssertEqual(again, first)
            XCTAssertEqual(source.calls.count, calls)

            clock.value = romeMs(2026, 10, 18, 9)
            let offline = try await setupDiscovery(lib, clock, offlineGraph()).1.newReleases()
            XCTAssertEqual(offline, first)

            var changed = graph()
            changed.newReleases = []
            let recomputed = try await setupDiscovery(lib, clock, changed).1.newReleases()
            XCTAssertEqual(recomputed.map(\.id), ["A-al"])
        }
    }

    func test_createDiscovery_Nuove_uscite_senza_la_griglia_restituisce_il_parziale_ma_non_lo_mette_in_cache() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let partial = try await setupDiscovery(lib, clock, offlineGraph(["getNewReleases"])).1.newReleases()
            XCTAssertEqual(partial.map(\.id), ["A-al"])
            let none = try await lib.setting("cache.newReleases")
            XCTAssertNil(none)

            let (source, discovery) = setupDiscovery(lib, clock)
            let full = try await discovery.newReleases()
            XCTAssertEqual(full.map(\.id), ["grid-B", "A-al"])
            XCTAssertTrue(source.calls.contains("getNewReleases"))
            let some = try await lib.setting("cache.newReleases")
            XCTAssertNotNil(some)
        }
    }

    func test_createDiscovery_Nuove_uscite_senza_artisti_seguiti_ne_ascoltati_non_vanno_in_cache_dopo_il_primo_avvio_si_ricalcolano() async throws {
        let lib = try await freshLibrary()
        try await lib.unfollowArtist("A")
        try await lib.unfollowArtist("B")
        try await onDiscovery {
            let (_, discovery) = setupDiscovery(lib, TestNow(romeMs(2026, 10, 17, 10)))
            let empty = try await discovery.newReleases()
            XCTAssertEqual(empty, [])
            let none = try await lib.setting("cache.newReleases")
            XCTAssertNil(none)
            try await lib.followArtist(art("A"))
            let after = try await discovery.newReleases()
            XCTAssertEqual(after.map(\.id), ["A-al"])
        }
    }

    func test_createDiscovery_Nuove_uscite_invalidateNewReleases_le_ricalcola_anche_se_gia_in_cache_oggi() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let (source, discovery) = setupDiscovery(lib, TestNow(romeMs(2026, 10, 17, 10)))
            let first = try await discovery.newReleases()
            XCTAssertEqual(first.map(\.id), ["grid-B", "A-al"])
            source.data.newReleases = []
            try await discovery.invalidateNewReleases()
            let stored = try await storedDiscovery(lib)
            XCTAssertEqual(stored.releases, [])
            let again = try await discovery.newReleases()
            XCTAssertEqual(again.map(\.id), ["A-al"])
            XCTAssertEqual(source.calls.filter { $0 == "getNewReleases" }.count, 2)
        }
    }

    func test_createDiscovery_Nuove_uscite_invalidateNewReleases_cancella_anche_la_pausa_dopo_un_fallimento() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let (source, discovery) = setupDiscovery(lib, TestNow(romeMs(2026, 10, 17, 10)), offlineGraph())
            let failed = try await discovery.newReleases()
            XCTAssertEqual(failed, [])
            source.data.failures = []
            try await discovery.invalidateNewReleases()
            let ok = try await discovery.newReleases()
            XCTAssertEqual(ok.map(\.id), ["grid-B", "A-al"])
        }
    }

    func test_createDiscovery_Nuove_uscite_dopo_un_fallimento_o_un_parziale_non_si_riprova_per_30_minuti() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let (source, discovery) = setupDiscovery(lib, clock, offlineGraph())
            let failed = try await discovery.newReleases()
            XCTAssertEqual(failed, [])
            let calls = source.calls.count
            source.data.failures = ["getNewReleases"]
            clock.value += 29 * 60_000
            let paused = try await discovery.newReleases()
            XCTAssertEqual(paused, [])
            XCTAssertEqual(source.calls.count, calls)

            clock.value += 60_000
            let partial = try await discovery.newReleases()
            XCTAssertEqual(partial.map(\.id), ["A-al"])
            let after = source.calls.count
            XCTAssertGreaterThan(after, calls)
            // partial: shown anyway, without new requests, for 30 minutes
            clock.value += 10 * 60_000
            let shown = try await discovery.newReleases()
            XCTAssertEqual(shown.map(\.id), ["A-al"])
            XCTAssertEqual(source.calls.count, after)
        }
    }

    func test_createDiscovery_una_pagina_artista_arriva_alla_sorgente_una_volta_sola_tra_stazioni_e_Scoperte() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let (source, discovery) = setupDiscovery(lib, TestNow(romeMs(2026, 10, 17, 10)))
            _ = try await discovery.stations.start(.artist(id: "A", name: "Artista A"))
            _ = try await discovery.weekly()
            _ = try await discovery.stations.start(.artist(id: "A", name: "Artista A"))
            XCTAssertEqual(source.calls.filter { $0 == "getArtist:A" }.count, 1)
        }
    }

    // MARK: storedDiscovery

    func test_storedDiscovery_senza_nulla_di_salvato_niente_Scoperte_niente_Mix_niente_uscite() async throws {
        let lib = try await freshLibrary()
        let stored = try await storedDiscovery(lib)
        XCTAssertEqual(stored, StoredDiscovery(weekly: nil, mixes: [], releases: []))
    }

    func test_storedDiscovery_legge_cio_che_e_salvato_senza_generare_anche_di_un_periodo_passato() async throws {
        let lib = try await freshLibrary()
        try await onDiscovery {
            let clock = TestNow(romeMs(2026, 10, 17, 10))
            let (source, discovery) = setupDiscovery(lib, clock)
            let weekly = try await discovery.weekly()
            let mixes = try await discovery.dailyMixes()
            let releases = try await discovery.newReleases()
            let calls = source.calls.count

            clock.value = romeMs(2026, 11, 1, 10) // two weeks later: everything to regenerate
            let stored = try await storedDiscovery(lib)
            XCTAssertEqual(stored.weekly, weekly)
            XCTAssertEqual(stored.mixes, mixes)
            XCTAssertEqual(stored.releases, releases)
            XCTAssertEqual(source.calls.count, calls)
        }
    }

    func test_storedDiscovery_una_cache_delle_uscite_illeggibile_vale_nessuna_uscita() async throws {
        let lib = try await freshLibrary()
        try await lib.setSetting("cache.newReleases", "{rotta")
        let stored = try await storedDiscovery(lib)
        XCTAssertEqual(stored.releases, [])
    }
}
