import XCTest
@testable import NowfrogCore

private func node(_ id: String, _ plays: Int, _ similarIds: [String] = []) -> DailyMixes.ArtistNode {
    DailyMixes.ArtistNode(id: id, name: id, plays: plays, similarIds: similarIds)
}
private func names(_ groups: [[DailyMixes.ArtistNode]]) -> [[String]] { groups.map { $0.map(\.id) } }

private func artNamed(_ id: String) -> ArtistSummary { ArtistSummary(id: id, name: id) }
private func songs(_ artistId: String, _ n: Int) -> [Track] {
    (0..<n).map { track("\(artistId)-\($0 + 1)", artistId, title: "Canzone \(artistId) \($0 + 1)", artistId: artistId) }
}

/// Italian soul (Calcutta, Coez, Gazzelle, Franco126) and electronic soul (DaftPunk, Justice): similar among them, plus
/// an own similar outside the group (Fulminacci, Tommaso, Carl, Pinguini; Air, Kavinsky).
private let ownSimilar: [String: String] = [
    "Calcutta": "Fulminacci", "Coez": "Tommaso", "Gazzelle": "Carl", "Franco126": "Pinguini", "DaftPunk": "Air", "Justice": "Kavinsky",
]

private func graph() -> FakeSourceData {
    let souls = [["Calcutta", "Coez", "Gazzelle", "Franco126"], ["DaftPunk", "Justice"]]
    var artists: [String: FakeArtist] = [:]
    var radio: [String: [Track]] = [:]
    for soul in souls {
        for a in soul {
            let sim = ownSimilar[a]!
            artists[a] = FakeArtist(topTracks: songs(a, 15), similar: soul.filter { $0 != a }.map(artNamed) + [artNamed(sim)])
            artists[sim] = FakeArtist(topTracks: songs(sim, 15))
            radio["\(a)-1"] = songs("radio-\(a)", 1) + songs(sim, 2)
        }
    }
    return FakeSourceData(radio: radio, artists: artists)
}

private func plays(_ ids: [String]) -> [ArtistPlays] {
    ids.enumerated().map { ArtistPlays(artistId: $0.element, name: $0.element, plays: 100 - $0.offset * 10) }
}

@DiscoveryActor
private func runMixes(_ lib: FakeLibraryData, _ data: FakeSourceData = graph()) async -> (FakeDiscoverySource, Result<[DailyMixes.DailyMix], Error>) {
    let source = FakeDiscoverySource(data)
    let deps = GenerationDeps(source: source, library: FakeLibrary(lib), random: seededRandom(5), now: { utcMs(2026, 10, 15) }, translator: italian)
    do { return (source, .success(try await DailyMixes.build(deps))) } catch { return (source, .failure(error)) }
}

/// Port of SF `src/core/discovery/dailyMix.test.ts`.
final class DailyMixTests: XCTestCase {
    // MARK: clusterArtists

    func test_clusterArtists_separa_due_anime() {
        let groups = DailyMixes.clusterArtists([
            node("Daft Punk", 30, ["Justice", "Air"]),
            node("Calcutta", 50, ["Coez", "Gazzelle"]),
            node("Coez", 40, ["Calcutta", "Gazzelle"]),
            node("Justice", 20, ["Daft Punk"]),
            node("Gazzelle", 10, ["Calcutta", "Coez"]),
        ])
        XCTAssertEqual(names(groups), [["Calcutta", "Coez", "Gazzelle"], ["Daft Punk", "Justice"]])
    }

    func test_clusterArtists_due_artisti_con_almeno_2_simili_in_comune_stanno_insieme() {
        let groups = DailyMixes.clusterArtists([node("A", 10, ["x", "y", "z"]), node("B", 5, ["y", "z"]), node("C", 3, ["z"])])
        XCTAssertEqual(names(groups), [["A", "B"], ["C"]])
    }

    func test_clusterArtists_il_primo_del_gruppo_tra_i_simili_dell_altro_basta() {
        XCTAssertEqual(names(DailyMixes.clusterArtists([node("A", 10), node("B", 5, ["A"])])), [["A", "B"]])
    }

    func test_clusterArtists_non_supera_4_gruppi() {
        // Six isolated artists: the first four open a group, the others share no similar and are dropped.
        let groups = DailyMixes.clusterArtists(["a", "b", "c", "d", "e", "f"].enumerated().map { node($0.element, 60 - $0.offset, ["sim-\($0.element)"]) })
        XCTAssertEqual(names(groups), [["a"], ["b"], ["c"], ["d"]])
        XCTAssertEqual(DailyMixes.clusterArtists([node("a", 1), node("b", 2)], maxClusters: 1).count, 1)
    }

    func test_clusterArtists_gli_avanzati_vanno_nel_gruppo_con_cui_condividono_piu_simili() {
        let groups = DailyMixes.clusterArtists(
            [node("a", 9, ["p"]), node("b", 8, ["q", "r"]), node("c", 7), node("d", 6), node("e", 5, ["q", "z"])], maxClusters: 4)
        // e (with "q" in common with b) does not open a group: there are already 4.
        XCTAssertEqual(names(groups), [["a"], ["b", "e"], ["c"], ["d"]])
    }

    func test_clusterArtists_un_artista_isolato_apre_un_gruppo() {
        let groups = DailyMixes.clusterArtists([node("Calcutta", 50, ["Coez"]), node("Coez", 40, ["Calcutta"]), node("Mozart", 30, ["Bach"])])
        XCTAssertEqual(names(groups), [["Calcutta", "Coez"], ["Mozart"]])
    }

    func test_clusterArtists_ordina_per_ascolti_e_non_perde_l_ordine_a_parita() {
        XCTAssertEqual(names(DailyMixes.clusterArtists([node("b", 1), node("a", 1), node("c", 5)])), [["c"], ["b"], ["a"]])
    }

    // MARK: buildDailyMixes

    func test_buildDailyMixes_sottotitolo_con_tre_nomi_e_il_segno_neutro_degli_altri_MORE_SUFFIX() async throws {
        try await onDiscovery {
            let lib = FakeLibraryData(topArtists: plays(["Calcutta", "Coez", "DaftPunk", "Gazzelle", "Franco126", "Justice"]),
                                      topTracks: [track("Calcutta-1", "Calcutta", artistId: "Calcutta"), track("Coez-3", "Coez", artistId: "Coez")])
            let mixes = try await runMixes(lib).1.get()
            XCTAssertEqual(mixes.map { [$0.id, $0.title, $0.subtitle] }, [
                ["daily:1", "Mix 1", "Calcutta, Coez, Gazzelle, …"],
                ["daily:2", "Mix 2", "DaftPunk, Justice"],
            ])
            for m in mixes {
                XCTAssertEqual(m.tracks.count, 40)
                XCTAssertEqual(Set(m.tracks.map(\.id)).count, 40)
            }
            // ~60% from the group's artists, the rest from the similar.
            let own: Set<String> = ["Calcutta", "Coez", "Gazzelle", "Franco126"]
            XCTAssertEqual(mixes[0].tracks.filter { own.contains($0.artistId ?? "") }.count, 24)
            XCTAssertTrue(trackIds(mixes[0].tracks).contains("Calcutta-1"))
            // No track of the other soul.
            XCTAssertEqual(mixes[0].tracks.filter { ["DaftPunk", "Justice", "Air", "Kavinsky"].contains($0.artistId ?? "") }, [])
        }
    }

    func test_buildDailyMixes_esattamente_tre_nomi_senza_MORE_SUFFIX_due_e_uno() async throws {
        try await onDiscovery {
            XCTAssertEqual(DailyMixes.moreSuffix, ", …")
            let three = try await runMixes(FakeLibraryData(topArtists: plays(["Calcutta", "Coez", "Gazzelle"]))).1.get()
            XCTAssertEqual(three.map(\.subtitle), ["Calcutta, Coez, Gazzelle"])
            let one = try await runMixes(FakeLibraryData(topArtists: plays(["DaftPunk"]))).1.get()
            XCTAssertEqual(one.map(\.subtitle), ["DaftPunk"])
        }
    }

    func test_buildDailyMixes_senza_ascolti_usa_gli_artisti_seguiti() async throws {
        try await onDiscovery {
            let mixes = try await runMixes(FakeLibraryData(topArtists: [], followed: [artNamed("Justice"), artNamed("DaftPunk")])).1.get()
            XCTAssertEqual(mixes.count, 1)
            XCTAssertEqual(mixes[0].subtitle, "Justice, DaftPunk")
            XCTAssertGreaterThan(mixes[0].tracks.count, 0)
        }
    }

    func test_buildDailyMixes_pochi_ascolti_completa_con_gli_artisti_seguiti() async throws {
        try await onDiscovery {
            let followed = ["Coez", "Gazzelle", "Franco126", "DaftPunk", "Justice", "Fulminacci", "Air"].map(artNamed)
            let mixes = try await runMixes(FakeLibraryData(topArtists: plays(["Calcutta"]), followed: followed)).1.get()
            XCTAssertGreaterThan(mixes.count, 1)
            XCTAssertEqual(mixes.map(\.subtitle), ["Calcutta, Coez, Gazzelle, …", "DaftPunk, Justice, Air"])
        }
    }

    func test_buildDailyMixes_i_brani_piu_ascoltati_dall_utente_entrano_per_primi_in_ordine() async throws {
        try await onDiscovery {
            let played = (0..<30).map { track("Mozart-p\($0 + 1)", "Mozart", artistId: "Mozart") }
            let data = FakeSourceData(artists: [
                "Mozart": FakeArtist(topTracks: songs("Mozart", 5), similar: [artNamed("Bach")]),
                "Bach": FakeArtist(topTracks: songs("Bach", 20)),
            ])
            let mixes = try await runMixes(FakeLibraryData(topArtists: plays(["Mozart"]), topTracks: played), data).1.get()
            let picked = trackIds(mixes[0].tracks).filter { $0.hasPrefix("Mozart-p") }
            XCTAssertGreaterThanOrEqual(picked.count, 5)
            // They are the chart's first, in chart order.
            XCTAssertEqual(picked, trackIds(Array(played.prefix(picked.count))))
        }
    }

    func test_buildDailyMixes_senza_ascolti_non_genera_mix() async throws {
        try await onDiscovery {
            let (source, mixes) = await runMixes(FakeLibraryData(topArtists: [], followed: []))
            XCTAssertEqual(try mixes.get(), [])
            XCTAssertEqual(source.calls, [])
        }
    }

    func test_buildDailyMixes_esclude_i_brani_Consiglia_meno_e_fa_al_massimo_3_richieste_alla_volta() async throws {
        try await onDiscovery {
            var data = graph()
            data.defaultDelay = 1
            let (source, mixes) = await runMixes(FakeLibraryData(dislikes: [Dislike(trackId: "Coez-2", artistKey: "Coez")],
                                                            topArtists: plays(["Calcutta", "Coez", "DaftPunk", "Gazzelle"])), data)
            let out = try mixes.get()
            XCTAssertFalse(out.flatMap { trackIds($0.tracks) }.contains("Coez-2"))
            XCTAssertLessThanOrEqual(source.maxInFlight, 3)
        }
    }

    func test_buildDailyMixes_pagine_artista_senza_durate_riempie_le_durate_dei_primi_brani_di_ogni_mix_al_massimo_30_una_volta_sola() async throws {
        try await onDiscovery {
            var data = withZeroTopDurations(graph())
            data.durations = topTrackDurations(data, 99)
            let (source, mixes) = await runMixes(FakeLibraryData(topArtists: plays(["Calcutta", "Coez", "DaftPunk", "Gazzelle"])), data)
            let out = try mixes.get()
            XCTAssertEqual(out.count, 2)
            for o in source.artistOpts { XCTAssertEqual(o, ArtistOptions(topTrackDurations: false)) }
            let all = out.flatMap(\.tracks)
            let asked = source.durationIds.flatMap { $0 }
            XCTAssertEqual(Set(asked).count, asked.count)
            XCTAssertEqual(asked.count, min(30, all.count))
            XCTAssertEqual(all.filter { $0.durationSec == 99 }.count, asked.count)
            // the tracks shown first (the start of each mix) have their duration
            for m in out { for t in m.tracks.prefix(10) { XCTAssertGreaterThan(t.durationSec, 0) } }
        }
    }

    func test_buildDailyMixes_se_le_durate_falliscono_i_mix_restano_con_le_durate_a_0() async throws {
        try await onDiscovery {
            var data = withZeroTopDurations(graph())
            data.failures = ["getTrackDurations"]
            let out = try await runMixes(FakeLibraryData(topArtists: plays(["Calcutta"])), data).1.get()
            XCTAssertGreaterThan(out.count, 0)
            XCTAssertTrue(out[0].tracks.contains { $0.durationSec == 0 })
        }
    }

    func test_buildDailyMixes_senza_rete_rifiuta() async throws {
        try await onDiscovery {
            var data = graph()
            data.failures = ["*"]
            let (_, mixes) = await runMixes(FakeLibraryData(topArtists: plays(["Calcutta"])), data)
            XCTAssertThrowsError(try mixes.get())
        }
    }
}
