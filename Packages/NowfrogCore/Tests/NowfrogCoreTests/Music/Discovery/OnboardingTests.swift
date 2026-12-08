import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/onboarding.test.ts`. SF checks identity (`toBe`) for "same list/set": Swift arrays and
/// sets are values, so equality stands in for it.
final class OnboardingTests: XCTestCase {
    private func a(_ id: String) -> ArtistSummary { ArtistSummary(id: id, name: "Artista \(id)") }
    private func idsOf(_ list: [ArtistSummary]) -> [String] { list.map(\.id) }

    // MARK: shouldShowOnboarding

    func test_shouldShowOnboarding_compare_se_non_e_mai_stato_completato_e_si_seguono_meno_di_5_artisti() {
        XCTAssertTrue(Onboarding.shouldShow(done: nil, followedCount: 0))
        XCTAssertTrue(Onboarding.shouldShow(done: nil, followedCount: 4))
        XCTAssertTrue(Onboarding.shouldShow(done: "0", followedCount: 2))
    }

    func test_shouldShowOnboarding_non_compare_con_5_o_piu_artisti_seguiti() {
        XCTAssertFalse(Onboarding.shouldShow(done: nil, followedCount: 5))
        XCTAssertFalse(Onboarding.shouldShow(done: nil, followedCount: 12))
    }

    func test_shouldShowOnboarding_non_compare_mai_quando_l_impostazione_e_1() {
        XCTAssertFalse(Onboarding.shouldShow(done: "1", followedCount: 0))
        XCTAssertFalse(Onboarding.shouldShow(done: "1", followedCount: 3))
    }

    // MARK: initialGrid

    func test_initialGrid_artisti_gia_seguiti_in_testa_poi_la_classifica_senza_doppioni() {
        XCTAssertEqual(idsOf(Onboarding.initialGrid(followed: [a("f1"), a("c2")], top: [a("c1"), a("c2"), a("c3")])), ["f1", "c2", "c1", "c3"])
    }

    func test_initialGrid_toglie_i_doppioni_anche_dentro_la_stessa_lista() {
        XCTAssertEqual(idsOf(Onboarding.initialGrid(followed: [a("f1"), a("f1")], top: [a("c1"), a("c1")])), ["f1", "c1"])
    }

    func test_initialGrid_il_seguito_tiene_i_propri_dati_nome_e_foto_salvati() {
        let followed = ArtistSummary(id: "x", name: "Seguito", artworkUrl: "https://f")
        XCTAssertEqual(Onboarding.initialGrid(followed: [followed], top: [ArtistSummary(id: "x", name: "Classifica")])[0], followed)
    }

    // MARK: tapOutcome

    private func selected(_ n: Int) -> Set<String> { Set((0..<n).map { "s\($0)" }) }

    func test_tapOutcome_un_artista_non_scelto_si_sceglie_finche_sono_meno_di_10() {
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(0), id: "x"), .select)
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(Onboarding.maxChoices - 1), id: "x"), .select)
    }

    func test_tapOutcome_al_decimo_le_altre_scelte_sono_bloccate() {
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(Onboarding.maxChoices), id: "x"), .limit)
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(Onboarding.maxChoices + 2), id: "x"), .limit)
    }

    func test_tapOutcome_togliere_una_scelta_e_sempre_permesso_anche_al_limite() {
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(3), id: "s1"), .deselect)
        XCTAssertEqual(Onboarding.tapOutcome(selected: selected(Onboarding.maxChoices), id: "s0"), .deselect)
    }

    // MARK: insertSimilar

    func test_insertSimilar_mette_fino_a_3_simili_subito_dopo_l_artista_toccato() {
        let grid = [a("1"), a("2"), a("3")]
        let out = Onboarding.insertSimilar(grid, afterId: "2", similar: [a("s1"), a("s2"), a("s3"), a("s4")])
        XCTAssertEqual(idsOf(out), ["1", "2", "s1", "s2", "s3", "3"])
    }

    func test_insertSimilar_salta_i_simili_gia_presenti_l_artista_stesso_e_i_doppioni() {
        let grid = [a("1"), a("2"), a("3")]
        let out = Onboarding.insertSimilar(grid, afterId: "1", similar: [a("3"), a("1"), a("s1"), a("s1"), a("s2")])
        XCTAssertEqual(idsOf(out), ["1", "s1", "s2", "2", "3"])
    }

    func test_insertSimilar_nessun_simile_nuovo_o_artista_non_in_griglia_stessa_lista() {
        let grid = [a("1"), a("2")]
        XCTAssertEqual(Onboarding.insertSimilar(grid, afterId: "1", similar: [a("2")]), grid)
        XCTAssertEqual(Onboarding.insertSimilar(grid, afterId: "1", similar: []), grid)
        XCTAssertEqual(Onboarding.insertSimilar(grid, afterId: "manca", similar: [a("s1")]), grid)
    }

    func test_insertSimilar_rispetta_un_massimo_diverso() {
        XCTAssertEqual(idsOf(Onboarding.insertSimilar([a("1")], afterId: "1", similar: [a("s1"), a("s2")], max: 1)), ["1", "s1"])
    }

    // MARK: withArtist

    func test_withArtist_un_artista_scelto_dalla_ricerca_entra_in_testa_alla_griglia() {
        XCTAssertEqual(idsOf(Onboarding.withArtist([a("1"), a("2")], a("n"))), ["n", "1", "2"])
    }

    func test_withArtist_gia_presente_stessa_lista() {
        let grid = [a("1"), a("2")]
        XCTAssertEqual(Onboarding.withArtist(grid, a("2")), grid)
    }

    // MARK: counterButton

    func test_counterButton_sotto_i_5_Scegline_ancora_N_disattivato() {
        XCTAssertEqual(Onboarding.counterButton(0, italian), .init(label: "Scegline ancora 5", enabled: false))
        XCTAssertEqual(Onboarding.counterButton(4, italian), .init(label: "Scegline ancora 1", enabled: false))
    }

    func test_counterButton_da_5_in_su_Continua_attivo() {
        XCTAssertEqual(Onboarding.counterButton(Onboarding.minChoices, italian), .init(label: "Continua", enabled: true))
        XCTAssertEqual(Onboarding.counterButton(Onboarding.maxChoices, italian), .init(label: "Continua", enabled: true))
    }

    func test_counterButton_in_inglese_quante_scelte_mancano_poi_Continue() {
        let missing = Onboarding.counterButton(3, english)
        XCTAssertFalse(missing.enabled)
        XCTAssertTrue(missing.label.contains("2"))
        XCTAssertEqual(missing.label, "Choose 2 More")
        XCTAssertEqual(Onboarding.counterButton(Onboarding.minChoices, english), .init(label: "Continue", enabled: true))
    }

    // MARK: searchQuery

    func test_searchQuery_almeno_2_caratteri_senza_spazi_ai_lati() {
        XCTAssertEqual(Onboarding.searchQuery("  calcutta "), "calcutta")
        XCTAssertEqual(Onboarding.searchQuery("ab"), "ab")
    }

    func test_searchQuery_meno_di_2_caratteri_niente_ricerca() {
        XCTAssertNil(Onboarding.searchQuery(""))
        XCTAssertNil(Onboarding.searchQuery(" a  "))
    }

    // MARK: selectionAfterFailedWrite

    private func set(_ xs: String...) -> Set<String> { Set(xs) }
    private func tenWith(_ xs: String...) -> Set<String> { Set(xs + (0..<(10 - xs.count)).map { "s\($0)" }) }

    func test_selectionAfterFailedWrite_segui_fallito_ultima_scrittura_dell_artista_la_scelta_si_toglie() {
        let out = Onboarding.selectionAfterFailedWrite(set("x", "y"), failed: .init(id: "x", follow: true, seq: 1), latestSeq: 1)
        XCTAssertEqual(Array(out), ["y"])
    }

    func test_selectionAfterFailedWrite_smetti_di_seguire_fallito_ultima_scrittura_la_scelta_torna() {
        let out = Onboarding.selectionAfterFailedWrite(set("y"), failed: .init(id: "x", follow: false, seq: 4), latestSeq: 4)
        XCTAssertTrue(out.contains("x"))
    }

    func test_selectionAfterFailedWrite_segui_non_seguire_segui_con_la_prima_scrittura_fallita_resta_la_scelta_piu_recente() {
        // writes 1 (follow), 2 (unfollow), 3 (follow): write 1 fails when the latest is 3
        let shown = set("x")
        XCTAssertEqual(Onboarding.selectionAfterFailedWrite(shown, failed: .init(id: "x", follow: true, seq: 1), latestSeq: 3), shown)
        XCTAssertEqual(Onboarding.selectionAfterFailedWrite(shown, failed: .init(id: "x", follow: false, seq: 2), latestSeq: 3), shown)
    }

    func test_selectionAfterFailedWrite_togliere_al_decimo_fallito_dopo_averne_scelto_un_altro_non_si_supera_il_massimo() {
        // 10 chosen, x removed (9), n chosen (10), the write removing x fails
        let shown = tenWith("n")
        XCTAssertEqual(shown.count, Onboarding.maxChoices)
        let out = Onboarding.selectionAfterFailedWrite(shown, failed: .init(id: "x", follow: false, seq: 7), latestSeq: 7)
        XCTAssertEqual(out, shown)
        XCTAssertFalse(out.contains("x"))
    }

    func test_selectionAfterFailedWrite_stato_gia_coerente_con_il_fallimento_stessa_selezione() {
        let shown = set("y")
        XCTAssertEqual(Onboarding.selectionAfterFailedWrite(shown, failed: .init(id: "x", follow: true, seq: 2), latestSeq: 2), shown)
    }

    // MARK: finishBlocked

    func test_finishBlocked_blocca_Continua_se_una_scelta_non_e_stata_salvata_e_se_ne_seguono_meno_di_5() {
        XCTAssertTrue(Onboarding.finishBlocked(followFailed: true, followedCount: Onboarding.minChoices - 1))
    }

    func test_finishBlocked_non_blocca_con_5_seguiti_o_senza_errori() {
        XCTAssertFalse(Onboarding.finishBlocked(followFailed: true, followedCount: Onboarding.minChoices))
        XCTAssertFalse(Onboarding.finishBlocked(followFailed: false, followedCount: 0))
    }
}
