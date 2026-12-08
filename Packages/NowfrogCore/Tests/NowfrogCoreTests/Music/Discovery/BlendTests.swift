import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/blend.test.ts`.
final class BlendTests: XCTestCase {
    private func opts(count: Int = 10, familiarity: Double = 0, exclude: Set<String> = [], excludeKeys: Set<String> = [],
                      excludeArtists: Set<String> = [], random: @escaping DiscoveryRandom = seededRandom(7), history: [Track] = []) -> Blend.Options {
        Blend.Options(count: count, familiarity: familiarity, exclude: exclude, excludeKeys: excludeKeys, excludeArtists: excludeArtists,
                      random: random, history: history)
    }
    private func key(_ t: Track) -> String { Blend.trackKey(t) }

    // MARK: trackKey

    func test_trackKey_uguale_per_le_versioni_dello_stesso_brano_dello_stesso_artista() {
        let base = key(track("1", "Vasco Rossi", title: "Albachiara"))
        for title in [
            "Albachiara (Remastered 2023)",
            "Albachiara - Live",
            "Albachiara - Live at San Siro 2007",
            "Albachiara (Official Video)",
            "ALBACHIARA (feat. Qualcuno)",
            "Albachiara [Live]",
            "Albachiara feat. Qualcuno",
        ] {
            XCTAssertEqual(key(track("2", "Vasco Rossi", title: title)), base, title)
        }
        XCTAssertEqual(key(track("3", "vasco rossi", title: "Albachiara")), base)
    }

    func test_trackKey_toglie_il_prefisso_primo_artista_dal_titolo() {
        let base = key(track("1", "Vasco Rossi", title: "Albachiara"))
        XCTAssertEqual(key(track("2", "Vasco Rossi", title: "Vasco Rossi - Albachiara (Official Video)")), base)
        XCTAssertEqual(key(track("3", "Vasco Rossi", title: "VASCO ROSSI - Albachiara - Live")), base)
        // A prefix that is not the first artist stays.
        XCTAssertNotEqual(key(track("4", "Vasco Rossi", title: "Ligabue - Albachiara")), base)
    }

    func test_trackKey_ignora_accenti_e_maiuscole() {
        XCTAssertEqual(key(track("1", "Måneskin", title: "Perché")), key(track("2", "MANESKIN", title: "perche")))
    }

    func test_trackKey_diverso_per_artisti_diversi_o_titoli_diversi() {
        let a = key(track("1", "Vasco Rossi", title: "Albachiara"))
        XCTAssertNotEqual(key(track("2", "Ligabue", title: "Albachiara")), a)
        XCTAssertNotEqual(key(track("3", "Vasco Rossi", title: "Vita spericolata")), a)
        XCTAssertNotEqual(key(track("4", "Vasco Rossi", title: "Albachiara - Parte 2")), a)
    }

    // MARK: blendCandidates

    func test_blendCandidates_scarta_le_versioni_dello_stesso_brano() {
        let p = Pools(radio: [
            track("a", "Vasco Rossi", title: "Albachiara"),
            track("b", "Vasco Rossi", title: "Albachiara (Remastered 2023)"),
            track("c", "Ligabue", title: "Certe notti"),
            track("a", "Vasco Rossi", title: "Albachiara"),
        ], similar: [track("d", "Vasco Rossi", title: "Albachiara - Live"), track("e", "Ligabue", title: "Certe notti (Live)")])
        let out = Blend.blendCandidates(p, opts(familiarity: 0.5))
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(Set(out.map(key)).count, 2)
    }

    func test_blendCandidates_rispetta_le_quote_con_f_0_5() {
        let p = Pools(radio: tracksOf("r", 20), similar: tracksOf("s", 20), far: tracksOf("f", 20))
        let out = Blend.blendCandidates(p, opts(familiarity: 0.5))
        XCTAssertEqual(out.count, 10)
        XCTAssertEqual(out.filter { $0.id.hasPrefix("r") }.count, 5)
        XCTAssertEqual(out.filter { $0.id.hasPrefix("s") }.count, 5)
        XCTAssertEqual(out.filter { $0.id.hasPrefix("f") }.count, 0)
    }

    func test_blendCandidates_con_f_1_usa_anche_i_lontani() {
        let p = Pools(radio: tracksOf("r", 20), similar: tracksOf("s", 20), far: tracksOf("f", 20))
        let out = Blend.blendCandidates(p, opts(familiarity: 1))
        XCTAssertEqual(out.filter { $0.id.hasPrefix("r") }.count, 2)
        XCTAssertEqual(out.filter { $0.id.hasPrefix("s") }.count, 3)
        XCTAssertEqual(out.filter { $0.id.hasPrefix("f") }.count, 5)
    }

    func test_blendCandidates_prende_da_un_altro_pool_se_uno_finisce() {
        // radio over -> similar; similar over -> far; far over -> radio
        let a = Blend.blendCandidates(Pools(radio: tracksOf("r", 2), similar: tracksOf("s", 20)), opts(familiarity: 0))
        XCTAssertEqual(a.count, 10)
        XCTAssertEqual(a.filter { $0.id.hasPrefix("r") }.count, 2)
        XCTAssertEqual(a.filter { $0.id.hasPrefix("s") }.count, 8)

        let b = Blend.blendCandidates(Pools(radio: tracksOf("r", 20), similar: [], far: tracksOf("f", 20)), opts(familiarity: 0.5))
        XCTAssertEqual(b.filter { $0.id.hasPrefix("r") }.count, 5)
        XCTAssertEqual(b.filter { $0.id.hasPrefix("f") }.count, 5)

        let c = Blend.blendCandidates(Pools(radio: tracksOf("r", 20), similar: tracksOf("s", 3), far: []), opts(familiarity: 1))
        XCTAssertEqual(c.count, 10)
        XCTAssertEqual(c.filter { $0.id.hasPrefix("s") }.count, 3)
        XCTAssertEqual(c.filter { $0.id.hasPrefix("r") }.count, 7)
    }

    func test_blendCandidates_se_i_candidati_non_bastano_restituisce_quelli_che_ci_sono() {
        XCTAssertEqual(Blend.blendCandidates(Pools(radio: tracksOf("r", 3)), opts()).count, 3)
        XCTAssertEqual(Blend.blendCandidates(Pools(), opts()), [])
    }

    func test_blendCandidates_mai_tre_brani_di_fila_dello_stesso_artista() {
        let mono = (0..<12).map { track("m\($0)", "Calcutta", title: "Canzone \($0)") }
        let others = tracksOf("o", 4)
        for seed in UInt32(1)...20 {
            let out = Blend.blendCandidates(Pools(radio: mono + others), opts(count: 10, random: seededRandom(seed)))
            for i in stride(from: 2, to: out.count, by: 1) {
                let run = [out[i - 2], out[i - 1], out[i]].map { $0.artists.first }
                XCTAssertFalse(run[0] == run[1] && run[1] == run[2])
            }
        }
        // Only tracks by the same artist: two at most.
        XCTAssertEqual(Blend.blendCandidates(Pools(radio: mono), opts()).count, 2)
    }

    func test_blendCandidates_il_limite_vale_anche_con_i_brani_gia_in_coda_history() {
        let mono = (0..<4).map { track("m\($0)", "Calcutta", title: "Canzone \($0)") }
        let history = [track("h1", "Calcutta", title: "Prima"), track("h2", "Calcutta", title: "Seconda")]
        let out = Blend.blendCandidates(Pools(radio: mono + tracksOf("o", 4)), opts(history: history))
        XCTAssertNotEqual(out[0].artists.first, "Calcutta")
        let all = history + out
        for i in stride(from: 2, to: all.count, by: 1) {
            XCTAssertFalse(all[i - 2].artists.first == all[i - 1].artists.first && all[i - 1].artists.first == all[i].artists.first)
        }
    }

    func test_blendCandidates_i_brani_senza_artisti_non_contano_come_stesso_artista() {
        let anon = (0..<5).map { track("x\($0)", "", title: "Senza nome \($0)") }
        XCTAssertEqual(Blend.blendCandidates(Pools(radio: anon), opts()).count, 5)
    }

    func test_blendCandidates_esclude_id_chiavi_e_artisti_esclusi() {
        let p = Pools(radio: [
            track("a", "Uno"),
            track("b", "Due", title: "Gia in coda"),
            track("c", "Odiato", artistId: "UC-odiato"),
            track("d", "Odiato per nome"),
            track("e", "Cinque"),
        ])
        let out = Blend.blendCandidates(p, opts(
            exclude: ["a"],
            excludeKeys: [key(track("z", "Due", title: "Gia in coda (Live)"))],
            excludeArtists: ["UC-odiato", "odiato per nome", ""]))
        XCTAssertEqual(trackIds(out), ["e"])
    }

    // MARK: dislikedArtistKeys

    func test_dislikedArtistKeys_due_Consiglia_meno_dello_stesso_artista_uno_con_id_e_uno_senza_escludono_l_artista() {
        let keys = Blend.dislikedArtistKeys([
            Dislike(trackId: "a", artistKey: "UC1", artistName: "calcutta"),
            Dislike(trackId: "b", artistKey: "calcutta", artistName: "calcutta"),
        ])
        XCTAssertTrue(keys.contains("calcutta"))
        // Calcutta's track with id stays excluded by the name
        let res = Blend.blendCandidates(Pools(radio: [track("c", "Calcutta", artistId: "UC1"), track("d", "Coez")]),
                                        opts(count: 5, excludeArtists: keys))
        XCTAssertEqual(trackIds(res), ["d"])
    }

    func test_dislikedArtistKeys_un_solo_Consiglia_meno_non_esclude_anche_contato_con_id_e_nome() {
        XCTAssertEqual(Blend.dislikedArtistKeys([Dislike(trackId: "a", artistKey: "UC1", artistName: "calcutta")]).count, 0)
    }

    func test_dislikedArtistKeys_senza_nome_brano_non_salvato_conta_la_sola_chiave() {
        let keys = Blend.dislikedArtistKeys([Dislike(trackId: "a", artistKey: "UC1"), Dislike(trackId: "b", artistKey: "UC1")])
        XCTAssertEqual(Array(keys), ["UC1"])
    }
}
