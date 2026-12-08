import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/home.test.ts` (the active language is the translator passed in).
final class HomeTests: XCTestCase {
    private let it = italian, en = english
    private func date(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date { romeDate(y, m0, d, h, min) }
    private let rome = TimeZone(identifier: "Europe/Rome")!

    // MARK: formatHomeDate

    func test_formatHomeDate_giorno_della_settimana_giorno_e_mese_in_italiano_minuscoli() {
        XCTAssertEqual(Home.formatDate(date(2026, 10, 16, 9), it, timeZone: rome), "lunedì 16 novembre")
        XCTAssertEqual(Home.formatDate(date(2026, 10, 15, 23, 59), it, timeZone: rome), "domenica 15 novembre")
        XCTAssertEqual(Home.formatDate(date(2027, 0, 1), it, timeZone: rome), "venerdì 1 gennaio")
        XCTAssertEqual(Home.formatDate(date(2026, 7, 5), it, timeZone: rome), "mercoledì 5 agosto")
    }

    // MARK: releaseSubtitle

    func test_releaseSubtitle_singoli_ed_EP_tipo_e_artisti_album_solo_gli_artisti_come_Apple_Music() {
        XCTAssertEqual(Home.releaseSubtitle(kind: .single, artists: ["Calcutta", "Coez"], it), "Singolo · Calcutta, Coez")
        XCTAssertEqual(Home.releaseSubtitle(kind: .ep, artists: ["Gazzelle"], it), "EP · Gazzelle")
        XCTAssertEqual(Home.releaseSubtitle(kind: .album, artists: ["Calcutta", "Coez"], it), "Calcutta, Coez")
        XCTAssertEqual(Home.releaseSubtitle(kind: nil, artists: ["Calcutta"], it), "Calcutta")
    }

    func test_releaseSubtitle_senza_artisti_resta_solo_il_tipo_senza_separatori_penzolanti() {
        XCTAssertEqual(Home.releaseSubtitle(kind: .single, artists: [], it), "Singolo")
        XCTAssertEqual(Home.releaseSubtitle(kind: .ep, artists: [], it), "EP")
        XCTAssertEqual(Home.releaseSubtitle(kind: .album, artists: [], it), "Album")
        XCTAssertEqual(Home.releaseSubtitle(kind: nil, artists: [], it), "Album")
        XCTAssertEqual(Home.releaseSubtitle(kind: .single, artists: ["", " "], it), "Singolo")
    }

    // MARK: releaseAccessibilityLabel

    func test_releaseAccessibilityLabel_titolo_sottotitolo_e_motivo_per_VoiceOver() {
        XCTAssertEqual(Home.releaseAccessibilityLabel(title: "Nuovo", kind: .single, artists: ["Calcutta"], reason: .followed, it),
                       "Nuovo, Singolo · Calcutta, Artista che segui")
        XCTAssertEqual(Home.releaseAccessibilityLabel(title: "Disco", kind: .album, artists: [], reason: .listened, it),
                       "Disco, Album, Artista che ascolti")
    }

    // MARK: mixFreshness

    func test_mixFreshness_Scoperte_Aggiornata_lunedi_Mix_giornalieri_Aggiornato_oggi() {
        XCTAssertEqual(Home.mixFreshness("weekly", it), "Aggiornata lunedì")
        XCTAssertEqual(Home.mixFreshness("daily:1", it), "Aggiornato oggi")
        XCTAssertEqual(Home.mixFreshness("daily:4", it), "Aggiornato oggi")
    }

    // MARK: mixPaletteIndex

    func test_mixPaletteIndex_Mix_N_colore_N_come_il_mockup_Scoperte_ultimo_colore() {
        XCTAssertEqual(Home.mixPaletteIndex("daily:1", 6), 0)
        XCTAssertEqual(Home.mixPaletteIndex("daily:2", 6), 1)
        XCTAssertEqual(Home.mixPaletteIndex("daily:3", 6), 2)
        XCTAssertEqual(Home.mixPaletteIndex("daily:8", 6), 1)
        XCTAssertEqual(Home.mixPaletteIndex("weekly", 6), 5)
    }

    func test_mixPaletteIndex_altri_id_sempre_lo_stesso_colore_dentro_la_tavolozza() {
        let a = Home.mixPaletteIndex("qualcosa", 6)
        XCTAssertEqual(Home.mixPaletteIndex("qualcosa", 6), a)
        for id in ["x", "daily:", "daily:0", "mix:abc", ""] {
            let i = Home.mixPaletteIndex(id, 6)
            XCTAssertTrue(i >= 0 && i < 6, id)
        }
    }

    // MARK: distinctArtworks

    private func withArt(_ id: String, _ url: String? = nil) -> Track {
        var t = track(id, "A")
        t.artworkUrl = url
        return t
    }

    func test_distinctArtworks_prime_copertine_distinte_al_massimo_max() {
        let tracks = [withArt("1", "u1"), withArt("2", "u1"), withArt("3"), withArt("4", "u2"), withArt("5", "u3"), withArt("6", "u4"),
                      withArt("7", "u5")]
        XCTAssertEqual(Home.distinctArtworks(tracks), ["u1", "u2", "u3", "u4"])
        XCTAssertEqual(Home.distinctArtworks(tracks, max: 2), ["u1", "u2"])
        XCTAssertEqual(Home.distinctArtworks([withArt("1")]), [])
    }

    // MARK: saved mixes: titles in the active language

    func test_mix_salvati_in_italiano_titoli_e_sottotitoli_delle_playlist_generate() {
        XCTAssertEqual(Home.generatedTitle(id: "weekly", title: "Weekly Discoveries", it), "Scoperte della settimana")
        XCTAssertEqual(Home.generatedTitle(id: "daily:3", title: "Mix 3", it), "Mix 3")
        XCTAssertEqual(Home.generatedTitle(id: "altro", title: "Mia", it), "Mia")
        XCTAssertEqual(Home.generatedSubtitle(id: "weekly", subtitle: "vecchio", trackCount: 2, it), "2 brani mai ascoltati · nuova ogni lunedì")
        XCTAssertEqual(Home.generatedSubtitle(id: "daily:1", subtitle: "A, B, …", trackCount: 2, it), "A, B e altri")
        XCTAssertEqual(Home.generatedSubtitle(id: "altro", subtitle: "Qualcosa", trackCount: 2, it), "Qualcosa")
    }

    func test_mix_salvati_contesto_di_riproduzione_del_mix_col_titolo_nella_lingua_attiva() {
        XCTAssertEqual(Home.mixPlayContext(id: "weekly", title: "Weekly Discoveries", it),
                       PlayContext(type: .mix, id: "weekly", title: "Scoperte della settimana"))
    }

    func test_mix_salvati_in_inglese_contesto_di_riproduzione_del_mix_Riproduzione_da_esce_in_inglese() {
        XCTAssertEqual(Home.mixPlayContext(id: "weekly", title: "Scoperte della settimana", en),
                       PlayContext(type: .mix, id: "weekly", title: "Weekly Discoveries"))
        XCTAssertEqual(Home.mixPlayContext(id: "daily:2", title: "Mix 2", en).title, "Mix 2")
    }

    func test_mix_salvati_in_inglese_i_titoli_salvati_in_italiano_si_mostrano_in_inglese() {
        XCTAssertEqual(Home.generatedTitle(id: "weekly", title: "Scoperte della settimana", en), "Weekly Discoveries")
        XCTAssertEqual(Home.generatedTitle(id: "daily:2", title: "Mix 2", en), "Mix 2")
        XCTAssertEqual(Home.generatedTitle(id: "altro", title: "Mia", en), "Mia")
    }

    func test_mix_salvati_in_inglese_sottotitoli_Scoperte_dal_numero_di_brani_Mix_dai_nomi_salvati() {
        XCTAssertEqual(Home.generatedSubtitle(id: "weekly", subtitle: "1 brano mai ascoltato · nuova ogni lunedì", trackCount: 1, en),
                       "1 song you’ve never heard · new every Monday")
        XCTAssertEqual(Home.generatedSubtitle(id: "daily:1", subtitle: "A, B, …", trackCount: 0, en), "A, B and more")
        XCTAssertEqual(Home.generatedSubtitle(id: "daily:1", subtitle: "A, B", trackCount: 0, en), "A, B")
    }

    // MARK: old "e altri" subtitle

    func test_sottotitolo_vecchio_in_italiano_il_formato_neutro_diventa_e_altri_il_vecchio_resta() {
        XCTAssertEqual(Home.dailyMixSubtitle("A, B, …", it), "A, B e altri")
        XCTAssertEqual(Home.dailyMixSubtitle("A, B e altri", it), "A, B e altri")
        XCTAssertEqual(Home.dailyMixSubtitle("A, B", it), "A, B")
        XCTAssertEqual(Home.dailyMixSubtitle("", it), "")
    }

    func test_sottotitolo_vecchio_in_inglese_anche_i_sottotitoli_salvati_prima_di_questa_fase() {
        XCTAssertEqual(Home.dailyMixSubtitle("A, B e altri", en), "A, B and more")
        XCTAssertEqual(Home.dailyMixSubtitle("A, B, …", en), "A, B and more")
        XCTAssertEqual(Home.dailyMixSubtitle("A, B", en), "A, B")
    }

    // MARK: Home in English

    func test_Home_in_inglese_data_sopra_Per_te() {
        XCTAssertEqual(Home.formatDate(date(2026, 10, 16), en, timeZone: rome), "Monday, November 16")
    }

    func test_Home_in_inglese_Nuove_uscite_tipo_e_motivo() {
        XCTAssertEqual(Home.releaseSubtitle(kind: .single, artists: ["Calcutta", "Coez"], en), "Single · Calcutta, Coez")
        XCTAssertEqual(Home.releaseSubtitle(kind: .ep, artists: [], en), "EP")
        XCTAssertEqual(Home.releaseAccessibilityLabel(title: "Disco", kind: .album, artists: [], reason: .listened, en),
                       "Disco, Album, An artist you listen to")
        XCTAssertEqual(Home.releaseAccessibilityLabel(title: "Nuovo", kind: .single, artists: ["Calcutta"], reason: .followed, en),
                       "Nuovo, Single · Calcutta, An artist you follow")
    }

    func test_Home_in_inglese_riga_della_pagina_mix() {
        XCTAssertEqual(Home.mixFreshness("weekly", en), "Updated Monday")
        XCTAssertEqual(Home.mixFreshness("daily:1", en), "Updated today")
    }

    // MARK: mosaicLayout

    func test_mosaicLayout_due_righe_quando_le_copertine_bastano_scheda_353_x_150_5_colonne_da_75() {
        XCTAssertEqual(Home.mosaicLayout(available: 30, width: 353, height: 150), .init(side: 75, columns: 5, rows: 2))
        XCTAssertEqual(Home.mosaicLayout(available: 10, width: 353, height: 150), .init(side: 75, columns: 5, rows: 2))
    }

    func test_mosaicLayout_una_riga_alta_quanto_la_scheda_con_meno_copertine_niente_mosaico_con_troppo_poche() {
        XCTAssertEqual(Home.mosaicLayout(available: 9, width: 353, height: 150), .init(side: 150, columns: 3, rows: 1))
        XCTAssertEqual(Home.mosaicLayout(available: 3, width: 353, height: 150), .init(side: 150, columns: 3, rows: 1))
        XCTAssertNil(Home.mosaicLayout(available: 2, width: 353, height: 150))
    }

    func test_mosaicLayout_misure_non_ancora_note_niente_mosaico() {
        XCTAssertNil(Home.mosaicLayout(available: 30, width: 0, height: 150))
    }
}
