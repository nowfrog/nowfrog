import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/radioTab.test.ts`.
final class RadioTabTests: XCTestCase {
    private func followed(_ id: String) -> ArtistSummary { ArtistSummary(id: id, name: "Seguito \(id)", artworkUrl: "https://img/\(id)") }
    private func top(_ artistId: String?, _ name: String, _ plays: Int = 5) -> ArtistPlays { ArtistPlays(artistId: artistId, name: name, plays: plays) }
    private func cat(_ title: String, _ group: MoodGroup = .mood) -> MoodCategory { MoodCategory(title: title, params: "p-\(title)", group: group) }

    // MARK: radioArtists

    func test_radioArtists_prima_i_seguiti_poi_i_piu_ascoltati_non_gia_seguiti() {
        let photos: [String: String?] = ["C": "https://img/C", "D": "https://img/D"]
        let list = RadioTab.radioArtists(followed: [followed("A"), followed("B")], top: [top("B", "Seguito B"), top("C", "Coez"), top("D", "Dente")],
                                         photos: photos)
        XCTAssertEqual(list.map(\.id), ["A", "B", "C", "D"])
        XCTAssertEqual(list[0].artworkUrl, "https://img/A")
        XCTAssertEqual(list[2], ArtistSummary(id: "C", name: "Coez", artworkUrl: "https://img/C"))
    }

    func test_radioArtists_un_ascoltato_senza_foto_non_nota_o_assente_non_compare_un_seguito_si() {
        let plain = ArtistSummary(id: "S", name: "Seguito senza foto")
        let photos: [String: String?] = ["C": String?.none, "E": "https://img/E"]
        let list = RadioTab.radioArtists(followed: [plain], top: [top("C", "Coez"), top("D", "Dente"), top("E", "Elisa")], photos: photos)
        XCTAssertEqual(list.map(\.id), ["S", "E"])
        XCTAssertEqual(list[0], plain)
    }

    func test_radioArtists_le_foto_da_chiedere_chi_non_ne_ha_una_salvata_nell_ordine() {
        let plain = ArtistSummary(id: "S", name: "Seguito senza foto")
        XCTAssertEqual(RadioTab.radioArtistPhotoKeys(followed: [followed("A"), plain], top: [top("A", "A"), top("C", "Coez"), top(nil, "x")]),
                       ["S", "C"])
    }

    func test_radioArtists_salta_gli_artisti_senza_id_e_i_doppioni() {
        let list = RadioTab.radioArtists(followed: [], top: [top(nil, "Senza id"), top("C", "Coez"), top("C", "Coez")], photos: ["C": "u"])
        XCTAssertEqual(list.map(\.id), ["C"])
    }

    func test_radioArtists_al_massimo_RADIO_ARTISTS_MAX_artisti() {
        let many = (0..<10).map { followed("F\($0)") }
        let tops = (0..<10).map { top("T\($0)", "T\($0)") }
        var photos: [String: String?] = [:]
        for t in tops { photos[t.artistId!] = "u" }
        let list = RadioTab.radioArtists(followed: many, top: tops, photos: photos)
        XCTAssertEqual(RadioTab.artistsMax, 12)
        XCTAssertEqual(list.count, RadioTab.artistsMax)
        XCTAssertEqual(list.prefix(10).map(\.id), many.map(\.id))
    }

    func test_radioArtists_senza_seguiti_ne_ascolti_la_lista_e_vuota() {
        XCTAssertEqual(RadioTab.radioArtists(followed: [], top: []), [])
    }

    // MARK: momentStations

    func test_momentStations_collega_i_quattro_momenti_ai_mood_di_YouTube_Music_nell_ordine_dei_riquadri() {
        let cats = [cat("Party"), cat("Chill"), cat("Workout"), cat("Focus"), cat("Sleep"), cat("Rock", .genre)]
        XCTAssertEqual(RadioTab.momentStations(cats, italian), [
            .init(title: "Concentrazione", params: "p-Focus"),
            .init(title: "Allenamento", params: "p-Workout"),
            .init(title: "Relax", params: "p-Chill"),
            .init(title: "Festa", params: "p-Party"),
        ])
    }

    func test_momentStations_nasconde_un_momento_il_cui_mood_manca_o_e_solo_un_genere() {
        let cats = [cat("focus"), cat("Workout", .genre), cat("Chill")]
        XCTAssertEqual(RadioTab.momentStations(cats, italian).map(\.title), ["Concentrazione", "Relax"])
    }

    // MARK: moodGroups

    func test_moodGroups_divide_mood_e_generi_con_i_titoli_in_italiano() {
        let groups = RadioTab.moodGroups([cat("Chill"), cat("Rock", .genre), cat("Workout"), cat("Classical", .genre)], italian)
        XCTAssertEqual(groups.moods.map(\.title), ["Relax", "Allenamento"])
        XCTAssertEqual(groups.genres.map { [$0.title, $0.params] }, [["Rock", "p-Rock"], ["Classica", "p-Classical"]])
    }

    // MARK: Radio tab in English

    func test_scheda_Radio_in_inglese_Per_ogni_momento_con_i_nomi_inglesi() {
        let cats = [cat("Party"), cat("Chill"), cat("Workout"), cat("Focus")]
        XCTAssertEqual(RadioTab.momentStations(cats, english), [
            .init(title: "Focus", params: "p-Focus"),
            .init(title: "Workout", params: "p-Workout"),
            .init(title: "Chill", params: "p-Chill"),
            .init(title: "Party", params: "p-Party"),
        ])
    }

    func test_scheda_Radio_in_inglese_mood_e_generi_con_i_titoli_di_YouTube_Music_cosi_come_sono() {
        let groups = RadioTab.moodGroups([cat("Chill"), cat("Classical", .genre)], english)
        XCTAssertEqual(groups.moods.map(\.title), ["Chill"])
        XCTAssertEqual(groups.genres.map(\.title), ["Classical"])
    }
}
