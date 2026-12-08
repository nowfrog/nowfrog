import XCTest
@testable import NowfrogCore

/// `n` tracks `<prefix>1..n` by different artists, with artistId.
private func many(_ prefix: String, _ n: Int) -> [Track] {
    (0..<n).map { track("\(prefix)\($0 + 1)", "\(prefix)-artista-\($0 + 1)", artistId: "\(prefix)-id-\($0 + 1)") }
}

private let seed = track("t1", "Seme", title: "Il brano seme", artistId: "A")

private func graph() -> FakeSourceData {
    FakeSourceData(radio: ["t1": [seed] + many("r", 30), "a1": many("ra", 30)], artists: [
        "A": FakeArtist(name: "Artista A", topTracks: [track("a1", "Artista A", artistId: "A")], similar: [art("B"), art("C")]),
        "B": FakeArtist(topTracks: many("b", 10), similar: [art("D")]),
        "C": FakeArtist(topTracks: many("c", 10), similar: [art("E")]),
        "D": FakeArtist(topTracks: many("d", 10)),
        "E": FakeArtist(topTracks: many("e", 10)),
    ])
}

private func graph(_ edit: (inout FakeSourceData) -> Void) -> FakeSourceData {
    var d = graph()
    edit(&d)
    return d
}

private let familiarity = DiscoverySettings.familiarity
private let autoplaySetting = DiscoverySettings.autoplay

@DiscoveryActor
private func setupStations(_ lib: FakeLibraryData = FakeLibraryData(), _ data: FakeSourceData = graph(),
                           translator: SFTranslator = italian) -> (FakeDiscoverySource, FakeLibrary, Stations) {
    let source = FakeDiscoverySource(data)
    let library = FakeLibrary(lib)
    let stations = Stations(source: source, library: library, translator: { translator }, random: seededRandom(3), now: { 1_000_000_000_000 })
    return (source, library, stations)
}

private func allIds(_ q: PlayQueue) -> Set<String> { Set((q.original + q.upNext).map(\.id)) }

private func ctx(_ type: ContextType, _ id: String, _ title: String) -> PlayContext { PlayContext(type: type, id: id, title: title) }

/// Port of SF `src/core/discovery/stations.test.ts`.
final class StationsTests: XCTestCase {
    // MARK: stations.start

    func test_start_la_radio_da_un_brano_parte_da_quel_brano() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations()
            let res = try await stations.start(.track(seed))
            XCTAssertEqual(res.context, ctx(.radio, "track:t1", "Radio · Il brano seme"))
            XCTAssertEqual(res.tracks[0], seed)
            XCTAssertEqual(res.tracks.count, 25)
            XCTAssertEqual(res.tracks.filter { $0.id == "t1" }.count, 1)
            XCTAssertEqual(Set(trackIds(res.tracks)).count, 25)
        }
    }

    func test_start_mai_tre_brani_di_fila_dello_stesso_artista_contando_il_seme() async throws {
        try await onDiscovery {
            let same = [1, 2, 3].map { track("s\($0)", "Seme", title: "Altro brano \($0)", artistId: "A") }
            let data = graph { $0.radio = ["t1": [seed] + same + many("r", 30)] }
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]), data)
            let tracks = try await stations.start(.track(seed)).tracks
            for i in stride(from: 2, to: tracks.count, by: 1) {
                let run = [tracks[i - 2], tracks[i - 1], tracks[i]].map { $0.artists.first }
                XCTAssertFalse(run[0] == run[1] && run[1] == run[2])
            }
        }
    }

    func test_start_la_radio_da_un_brano_non_fallisce_mai_senza_rete_resta_il_seme() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(), graph { $0.failures = ["*"] })
            let res = try await stations.start(.track(seed))
            XCTAssertEqual(res, StationStart(tracks: [seed], context: ctx(.radio, "track:t1", "Radio · Il brano seme")))
        }
    }

    func test_start_la_radio_da_un_brano_allo_scadere_del_limite_resta_il_seme() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let (_, library, stations) = setupStations()
            let never = Gate()
            library.dislikesImpl = { await never.wait(); return [] }
            let p = spawn { try await stations.start(.track(seed)) }
            await clock.advance(Stations.extendTimeoutMs)
            XCTAssertEqual(try settled(p).tracks, [seed])
        }
    }

    func test_start_con_f_0_5_esclude_gli_ascoltati_ma_non_cerca_i_lontani() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations(FakeLibraryData(heard: ["r1"], settings: [familiarity: "0.5"]))
            let tracks = try await stations.start(.track(seed)).tracks
            XCTAssertFalse(trackIds(tracks).contains("r1"))
            XCTAssertFalse(source.calls.contains("getArtist:D"))
            XCTAssertFalse(source.calls.contains("getArtist:E"))
        }
    }

    func test_start_con_familiarita_alta_esclude_i_brani_gia_ascoltati() async throws {
        try await onDiscovery {
            let heard = ["r1", "r2", "b1", "c1"]
            let high = setupStations(FakeLibraryData(heard: heard, settings: [familiarity: "0.8"]))
            let a = try await high.2.start(.track(seed))
            for id in heard { XCTAssertFalse(trackIds(a.tracks).contains(id)) }
            // Far active towards Unknown.
            XCTAssertTrue(a.tracks.contains { t in
                guard let f = t.id.first, f == "d" || f == "e", let s = t.id.dropFirst().first else { return false }
                return s.isASCII && s.isNumber
            })

            let low = setupStations(FakeLibraryData(heard: heard, settings: [familiarity: "0"]))
            let b = try await low.2.start(.track(seed))
            XCTAssertTrue(trackIds(b.tracks).contains("r1"))
            XCTAssertFalse(low.0.calls.contains("getArtist:D"))
        }
    }

    func test_start_esclude_i_brani_Consiglia_meno_e_gli_artisti_con_due_Consiglia_meno() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(dislikes: [
                Dislike(trackId: "r3", artistKey: "r-id-3"),
                Dislike(trackId: "x1", artistKey: "b-id-1"),
                Dislike(trackId: "x2", artistKey: "b-id-1"),
                Dislike(trackId: "x3", artistKey: "r-artista-4"),
                Dislike(trackId: "x4", artistKey: "r-artista-4"),
                Dislike(trackId: "x5", artistKey: ""),
                Dislike(trackId: "x6", artistKey: ""),
            ], settings: [familiarity: "0.5"]))
            let tracks = try await stations.start(.track(seed)).tracks
            let got = trackIds(tracks)
            XCTAssertFalse(got.contains("r3"))
            XCTAssertFalse(got.contains("b1"))
            XCTAssertFalse(got.contains("r4"))
            XCTAssertTrue(got.contains("r1"))
            XCTAssertEqual(tracks.count, 25)
        }
    }

    func test_start_la_chiave_artista_vuota_non_esclude_i_brani_senza_artisti() async throws {
        try await onDiscovery {
            let anon = (0..<5).map { track("n\($0)", "", title: "Anonimo \($0)") }
            let data = graph { $0.radio = ["t1": [seed] + anon] }
            let (_, _, stations) = setupStations(FakeLibraryData(dislikes: [Dislike(trackId: "x1", artistKey: ""), Dislike(trackId: "x2", artistKey: "")]), data)
            let tracks = try await stations.start(.track(seed)).tracks
            for t in anon { XCTAssertTrue(trackIds(tracks).contains(t.id)) }
        }
    }

    func test_start_radio_di_un_artista() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations()
            let res = try await stations.start(.artist(id: "A", name: "Artista A"))
            XCTAssertEqual(res.context, ctx(.radio, "artist:A", "Radio · Artista A"))
            XCTAssertTrue(source.calls.contains("getRadio:a1"))
            XCTAssertEqual(source.calls.filter { $0 == "getArtist:A" }.count, 1)
            XCTAssertEqual(res.tracks.count, 25)
        }
    }

    func test_start_radio_di_una_playlist_o_di_un_album() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations()
            let res = try await stations.start(.tracks(id: "PL1", title: "Estate", tracks: [seed]))
            XCTAssertEqual(res.context, ctx(.radio, "tracks:PL1", "Radio · Estate"))
            XCTAssertTrue(source.calls.contains("getRadio:t1"))
            XCTAssertGreaterThan(res.tracks.count, 0)
        }
    }

    func test_start_la_tua_radio_usa_ascolti_artisti_piu_ascoltati_e_seguiti() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations(FakeLibraryData(topArtists: [ArtistPlays(artistId: "A", name: "Artista A", plays: 9)],
                                                                       topTracks: [seed], followed: [art("C")]))
            let res = try await stations.start(.mine)
            XCTAssertEqual(res.context, ctx(.radio, "mine", "La tua radio"))
            XCTAssertTrue(source.calls.contains("getRadio:t1"))
            XCTAssertTrue(source.calls.contains("getArtist:C"))
            XCTAssertFalse(source.calls.contains("getCharts:IT"))
            XCTAssertEqual(res.tracks.count, 25)
        }
    }

    func test_start_la_tua_radio_senza_cronologia_usa_la_classifica() async throws {
        try await onDiscovery {
            let data = graph { $0.charts = [.IT: Charts(playlists: [], topArtists: [art("A"), art("B")])] }
            let (source, _, stations) = setupStations(FakeLibraryData(), data)
            let res = try await stations.start(.mine)
            XCTAssertEqual(res.context, ctx(.radio, "mine", "La tua radio"))
            XCTAssertTrue(source.calls.contains("getCharts:IT"))
            XCTAssertTrue(source.calls.contains("getArtist:A"))
            XCTAssertGreaterThan(res.tracks.count, 0)
        }
    }

    func test_start_radio_di_un_mood_salva_il_titolo_originale_e_un_errore_non_ferma_la_radio() async throws {
        try await onDiscovery {
            let data = graph {
                $0.moods = ["p1": [MoodShelf(title: "Primo", playlists: [RemotePlaylistSummary(id: "VL1", title: "a")])]]
                $0.playlists = ["VL1": many("m", 5)]
            }
            let (_, library, stations) = setupStations(FakeLibraryData(), data)
            let saved = Box<[[String]]>([])
            library.saveMoodTitleImpl = { p, ti in saved.value!.append([p, ti]) }
            _ = try await stations.start(.mood(params: "p1", title: "Chill"))
            XCTAssertEqual(saved.value!, [["p1", "Chill"]])
            library.saveMoodTitleImpl = { _, _ in throw FakeError("db") }
            let res = try await stations.start(.mood(params: "p1", title: "Chill"))
            XCTAssertFalse(res.tracks.isEmpty)
        }
    }

    func test_start_radio_di_un_mood_un_titolo_vuoto_o_di_soli_spazi_non_si_salva() async throws {
        try await onDiscovery {
            let shelf = [MoodShelf(title: "Primo", playlists: [RemotePlaylistSummary(id: "VL1", title: "a")])]
            let data = graph {
                $0.moods = ["p1": shelf, "p2": shelf]
                $0.playlists = ["VL1": many("m", 5)]
            }
            let (_, library, stations) = setupStations(FakeLibraryData(), data)
            let saved = Box<[[String]]>([])
            library.saveMoodTitleImpl = { p, ti in saved.value!.append([p, ti]) }
            _ = try await stations.start(.mood(params: "p1", title: ""))
            _ = try await stations.start(.mood(params: "p2", title: " \t "))
            for _ in 0..<10 { await Task.yield() }
            XCTAssertEqual(saved.value!, [])
        }
    }

    func test_start_radio_di_un_mood_brani_di_2_playlist_del_primo_scaffale() async throws {
        try await onDiscovery {
            let data = graph {
                $0.moods = ["P1": [
                    MoodShelf(title: "Primo", playlists: [RemotePlaylistSummary(id: "VL1", title: "a"), RemotePlaylistSummary(id: "VL2", title: "b"),
                                                         RemotePlaylistSummary(id: "VL3", title: "c")]),
                    MoodShelf(title: "Secondo", playlists: [RemotePlaylistSummary(id: "VL9", title: "z")]),
                ]]
                $0.playlists = ["VL1": many("m", 15), "VL2": many("n", 15), "VL3": many("o", 5), "VL9": many("z", 5)]
            }
            let (source, _, stations) = setupStations(FakeLibraryData(), data)
            let res = try await stations.start(.mood(params: "P1", title: "Focus"))
            XCTAssertEqual(res.context, ctx(.radio, "mood:P1", "Radio · Concentrazione"))
            XCTAssertTrue(source.calls.contains("getPlaylist:VL1"))
            XCTAssertTrue(source.calls.contains("getPlaylist:VL2"))
            XCTAssertFalse(source.calls.contains("getPlaylist:VL3"))
            XCTAssertFalse(source.calls.contains("getPlaylist:VL9"))
            XCTAssertFalse(source.calls.contains { $0.hasPrefix("getRadio:") })
            XCTAssertEqual(res.tracks.count, 25)
            let mn = res.tracks.filter { t in
                guard let f = t.id.first, f == "m" || f == "n", let s = t.id.dropFirst().first else { return false }
                return s.isASCII && s.isNumber
            }
            XCTAssertGreaterThanOrEqual(mn.count, 15)
        }
    }

    func test_start_senza_brani_rifiuta() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(), FakeSourceData())
            do { _ = try await stations.start(.mine); XCTFail("doveva rifiutare") } catch {}
        }
    }

    func test_start_tiene_in_cache_le_pagine_artista_con_sourceIsCached_usa_quella_del_chiamante() async throws {
        try await onDiscovery {
            let artistSeed = RadioSeed.artist(id: "A", name: "Artista A")
            let (source, _, stations) = setupStations()
            _ = try await stations.start(artistSeed)
            _ = try await stations.start(artistSeed)
            XCTAssertEqual(source.calls.filter { $0 == "getArtist:A" }.count, 1)

            let raw = FakeDiscoverySource(graph())
            let uncached = Stations(source: raw, library: FakeLibrary(), translator: { italian }, random: seededRandom(3), sourceIsCached: true)
            _ = try await uncached.start(artistSeed)
            _ = try await uncached.start(artistSeed)
            // Without its own cache every start opens the page twice (seed tracks and similar): 2 starts → 4.
            XCTAssertEqual(raw.calls.filter { $0 == "getArtist:A" }.count, 4)
        }
    }

    // MARK: stations.extender

    func test_extender_il_lotto_successivo_esclude_i_brani_gia_in_coda() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0.5"]))
            let first = try await stations.start(.track(seed))
            var q = PlayQueue.start(first.tracks, at: 0, context: first.context)
            // A version of a radio track in "add to queue".
            let version = track("v1", "r-artista-5", title: "Brano r5 (Live)")
            let upNext = track("u1", "Qualcuno", title: "In coda")
            q = q.addToQueue([version, upNext])
            q.index = 22
            q.current = q.original[q.order[22]]
            let res = try await stations.extender.extend(q)
            XCTAssertFalse(res.autoplay)
            XCTAssertGreaterThan(res.tracks.count, 0)
            XCTAssertLessThanOrEqual(res.tracks.count, 20)
            let inQueue = allIds(q)
            let keys = Set((q.original + q.upNext).map(Blend.trackKey))
            for t in res.tracks {
                XCTAssertFalse(inQueue.contains(t.id))
                XCTAssertFalse(keys.contains(Blend.trackKey(t)))
            }
        }
    }

    func test_extender_una_versione_in_coda_esclude_il_brano_anche_se_l_id_e_diverso() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]))
            let first = try await stations.start(.track(seed))
            // Queue with the seed only; in "add to queue" the live version of r1 (first of YouTube's radio).
            var q = PlayQueue.start([seed], at: 0, context: first.context)
            q = q.addToQueue([track("v1", "r-artista-1", title: "Brano r1 - Live at San Siro")])
            let got = trackIds(try await stations.extender.extend(q).tracks)
            XCTAssertTrue(got.contains("r2"))
            XCTAssertFalse(got.contains("r1"))
        }
    }

    func test_extender_in_radio_usa_il_seme_originale_e_gli_ultimi_brani_riprodotti() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations()
            let first = try await stations.start(.track(seed))
            let q0 = PlayQueue.start(first.tracks, at: 0, context: first.context)
            var q = q0
            q.index = 5
            q.current = q0.original[5]
            source.calls.removeAll()
            _ = try await stations.extender.extend(q)
            let radios = source.calls.filter { $0.hasPrefix("getRadio:") }
            XCTAssertTrue(radios.contains("getRadio:t1"))
            XCTAssertTrue(radios.contains("getRadio:\(q0.original[5].id)"))
        }
    }

    func test_extender_in_radio_gli_artisti_seme_sono_prima_quelli_dei_brani_appena_ascoltati() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations()
            let q0 = PlayQueue.start(many("x", 3), at: 2, context: ctx(.radio, "artist:A", "Radio · Artista A"))
            _ = try await stations.extender.extend(q0)
            let artistCalls = source.calls.filter { $0.hasPrefix("getArtist:") }
            XCTAssertEqual(Array(artistCalls.prefix(3)).sorted(), ["getArtist:x-id-1", "getArtist:x-id-2", "getArtist:x-id-3"])
            XCTAssertFalse(artistCalls.contains("getArtist:A"))
            for o in source.artistOpts { XCTAssertEqual(o, ArtistOptions(topTrackDurations: false)) }
        }
    }

    func test_extender_il_limite_di_artista_vale_anche_tra_la_coda_e_il_nuovo_lotto() async throws {
        try await onDiscovery {
            let context = [track("p1", "Calcutta", title: "Uno"), track("p2", "Calcutta", title: "Due")]
            let data = graph { $0.radio = ["p2": [3, 4, 5].map { track("c\($0)", "Calcutta", title: "Brano \($0)") } + many("k", 10)] }
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]), data)
            let q = PlayQueue.start(context, at: 1, context: ctx(.playlist, "1", "Mia"))
            let res = try await stations.extender.extend(q)
            XCTAssertGreaterThan(res.tracks.count, 0)
            XCTAssertNotEqual(res.tracks[0].artists.first, "Calcutta")
        }
    }

    func test_extender_esclude_anche_il_brano_attuale_arrivato_da_aggiungi_in_coda() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]))
            let first = try await stations.start(.track(seed))
            var q = PlayQueue.start([seed], at: 0, context: first.context)
            // The current track comes from upNext (already removed from upNext) and is a version of r1.
            q.current = track("v1", "r-artista-1", title: "Brano r1 (Remastered 2023)")
            q.inUpNext = true
            let got = trackIds(try await stations.extender.extend(q).tracks)
            XCTAssertTrue(got.contains("r2"))
            XCTAssertFalse(got.contains("r1"))
        }
    }

    func test_extender_la_raccolta_si_chiude_a_18_s_con_i_pool_pronti() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let k = many("k", 10)
            let data = graph {
                $0.radio = ["p1": Array(k.prefix(5)), "p2": Array(k.dropFirst(5))]
                $0.delays = ["getArtist:p-id-1": .infinity, "getArtist:p-id-2": .infinity]
            }
            let (_, library, stations) = setupStations(FakeLibraryData(), data)
            library.dislikesImpl = { await discoverySleep(15_000); return [] }
            let q = PlayQueue.start(many("p", 2), at: 1, context: ctx(.album, "X", "Album"))
            let p = spawn { try await stations.extender.extend(q) }
            await clock.advance(Stations.extendTimeoutMs - 2_001)
            XCTAssertNil(p.value)
            await clock.advance(1)
            XCTAssertEqual(trackIds(try settled(p).tracks).sorted(), trackIds(k).sorted())
        }
    }

    func test_extender_autoplay_spento_l_extender_non_aggiunge_nulla() async throws {
        try await onDiscovery {
            let (source, _, stations) = setupStations(FakeLibraryData(settings: [autoplaySetting: "0"]))
            let q = PlayQueue.start(many("p", 4), at: 3, context: ctx(.playlist, "1", "Mia"))
            let res = try await stations.extender.extend(q)
            XCTAssertEqual(res, QueueExtension(tracks: [], autoplay: true))
            XCTAssertEqual(source.calls, [])
        }
    }

    func test_extender_autoplay_acceso_20_brani_dagli_ultimi_5_del_contesto_segnati_come_autoplay() async throws {
        try await onDiscovery {
            let context = many("p", 8)
            var radio: [String: [Track]] = [:]
            for (i, t) in context.enumerated() { radio[t.id] = many("q\(i)x", 10) }
            let data = graph { $0.radio = radio }
            let (source, _, stations) = setupStations(FakeLibraryData(), data)
            let q = PlayQueue.start(context, at: 7, context: ctx(.playlist, "1", "Mia"))
            let res = try await stations.extender.extend(q)
            XCTAssertTrue(res.autoplay)
            XCTAssertEqual(res.tracks.count, 20)
            let radios = source.calls.filter { $0.hasPrefix("getRadio:") }
            XCTAssertGreaterThan(radios.count, 0)
            for c in radios { XCTAssertTrue(["p4", "p5", "p6", "p7", "p8"].contains(String(c.dropFirst("getRadio:".count))), c) }
        }
    }

    func test_extender_una_sorgente_lenta_si_usano_i_pool_pronti_allo_scadere_del_gruppo() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let k = many("k", 10)
            // The similar never answer: their group stays empty, the (ready) radio is used.
            let data = graph {
                $0.radio = ["p1": Array(k.prefix(5)), "p2": Array(k.dropFirst(5))]
                $0.delays = ["getArtist:p-id-1": .infinity, "getArtist:p-id-2": .infinity]
            }
            let (_, _, stations) = setupStations(FakeLibraryData(), data)
            let q = PlayQueue.start(many("p", 2), at: 1, context: ctx(.album, "X", "Album"))
            let p = spawn { try await stations.extender.extend(q) }
            await clock.advance(5_999)
            XCTAssertNil(p.value)
            await clock.advance(1)
            let res = try settled(p)
            XCTAssertTrue(res.autoplay)
            XCTAssertEqual(trackIds(res.tracks).sorted(), trackIds(many("k", 10)).sorted())
        }
    }

    func test_extender_si_conclude_sempre_entro_EXTEND_TIMEOUT_MS_allo_scadere_rifiuta_il_player_riprova_mai_vuota() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let (_, library, stations) = setupStations()
            let never = Gate()
            library.dislikesImpl = { await never.wait(); return [] }
            let q = PlayQueue.start(many("p", 2), at: 1, context: ctx(.album, "X", "Album"))
            let p = spawn { try await stations.extender.extend(q) }
            await clock.advance(Stations.extendTimeoutMs - 1)
            XCTAssertNil(p.value)
            await clock.advance(1)
            XCTAssertNotNil(settledError(p))
        }
    }

    func test_extender_una_sorgente_piu_lenta_del_tempo_dei_gruppi_rifiuta_invece_di_rispondere_vuoto() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let (_, _, stations) = setupStations(FakeLibraryData(), graph { $0.defaultDelay = 7_000 })
            let first = PlayQueue.start([seed], at: 0, context: ctx(.radio, "track:t1", "Radio · Il brano seme"))
            let p = spawn { try await stations.extender.extend(first) }
            await clock.advance(Stations.extendTimeoutMs)
            XCTAssertNotNil(settledError(p))
        }
    }

    func test_extender_pool_incompleti_e_candidati_arrivati_tutti_esclusi_rifiuta_i_gruppi_scaduti_potrebbero_dare_brani_nuovi() async throws {
        let clock = VirtualClock()
        try await onDiscovery(clock: clock) {
            let inQueue = many("p", 3)
            // The radio answers only with queued tracks; the similar do not answer in time.
            var delays: [String: Double] = [:]
            for t in inQueue { delays["getArtist:\(t.artistId!)"] = .infinity }
            let data = graph {
                $0.radio = ["p1": inQueue, "p2": inQueue, "p3": inQueue]
                $0.delays = delays
            }
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]), data)
            let q = PlayQueue.start(inQueue, at: 2, context: ctx(.album, "X", "Album"))
            let p = spawn { try await stations.extender.extend(q) }
            await clock.advance(Stations.extendTimeoutMs)
            XCTAssertNotNil(settledError(p))
        }
    }

    func test_extender_richieste_concluse_e_nessun_candidato_nuovo_risposta_vuota_vera() async throws {
        try await onDiscovery {
            let inQueue = many("p", 3)
            let data = graph { $0.radio = ["p1": inQueue, "p2": inQueue, "p3": inQueue] }
            let (_, _, stations) = setupStations(FakeLibraryData(settings: [familiarity: "0"]), data)
            let q = PlayQueue.start(inQueue, at: 2, context: ctx(.album, "X", "Album"))
            // The p-id-* artists do not exist: requests ended (error = empty), the radio answered.
            let res = try await stations.extender.extend(q)
            XCTAssertEqual(res, QueueExtension(tracks: [], autoplay: true))
        }
    }

    func test_extender_se_la_rete_e_assente_rifiuta_il_player_riprova() async throws {
        try await onDiscovery {
            let (_, _, stations) = setupStations(FakeLibraryData(), graph { $0.failures = ["*"] })
            let q = PlayQueue.start(many("p", 2), at: 1, context: ctx(.album, "X", "Album"))
            do { _ = try await stations.extender.extend(q); XCTFail("doveva rifiutare") } catch {}
        }
    }

    // MARK: station titles in English

    func test_titoli_delle_radio_in_inglese_brano_artista_la_tua_radio_e_mood_titolo_di_YouTube_senza_la_tabella_italiana() async throws {
        try await onDiscovery {
            let data = graph {
                $0.moods = ["P1": [MoodShelf(title: "Primo", playlists: [RemotePlaylistSummary(id: "VL1", title: "a")])]]
                $0.playlists = ["VL1": many("m", 30)]
            }
            let (_, _, stations) = setupStations(FakeLibraryData(topTracks: [seed], followed: [art("C")]), data, translator: english)
            let t1 = try await stations.start(.track(seed)).context.title
            XCTAssertEqual(t1, "Il brano seme Radio")
            let t2 = try await stations.start(.artist(id: "A", name: "Artista A")).context.title
            XCTAssertEqual(t2, "Artista A Radio")
            let t3 = try await stations.start(.mine).context.title
            XCTAssertEqual(t3, "Your Radio")
            let t4 = try await stations.start(.mood(params: "P1", title: "Focus")).context.title
            XCTAssertEqual(t4, "Focus Radio")
        }
    }
}
