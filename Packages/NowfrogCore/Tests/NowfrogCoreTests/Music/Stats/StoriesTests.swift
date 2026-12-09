import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/stories.test.ts`.
final class StoriesTests: XCTestCase {
    private let CARDS: [WrappedCardKind] = [.intro, .minutes, .quiz, .track, .final]

    private func at(_ index: Int, elapsedMs: Double = 0, paused: Bool = false, answered: Bool = false) -> StoryState {
        StoryState(index: index, elapsedMs: elapsedMs, paused: paused, answered: answered)
    }

    /// Applies the actions in a row.
    private func run(_ s: StoryState, _ actions: StoryAction...) -> StoryState {
        actions.reduce(s) { Stories.storyReducer($0, $1, cards: CARDS) }
    }

    func test_valori_del_piano() {
        XCTAssertEqual(Stories.cardMs, 6000)
        XCTAssertEqual(Stories.holdMs, 250)
        XCTAssertEqual(Stories.quizRevealMs, 3000)
        XCTAssertEqual(Stories.initialStory(), StoryState(index: 0, elapsedMs: 0, paused: false, answered: false))
    }

    func test_tick_il_tempo_scorre_e_a_CARD_MS_si_passa_alla_scheda_dopo() {
        XCTAssertEqual(run(at(0), .tick(dt: 2500)), at(0, elapsedMs: 2500))
        XCTAssertEqual(run(at(0), .tick(dt: 6000)), at(1))
        XCTAssertEqual(run(at(0), .tick(dt: 3000), .tick(dt: 3000)), at(1))
    }

    func test_tick_non_valido_ignorato() {
        let s = at(1, elapsedMs: 100)
        XCTAssertEqual(run(s, .tick(dt: -50)), s)
        XCTAssertEqual(run(s, .tick(dt: .nan)), s)
    }

    func test_tocco_a_sinistra_sulla_prima_scheda_resta_li_e_riparte_da_capo() {
        XCTAssertEqual(run(at(0, elapsedMs: 2000), .press, .release(heldMs: 100, side: .left)), at(0, elapsedMs: 0))
    }

    func test_tocco_a_sinistra_scheda_prima() {
        XCTAssertEqual(run(at(3, elapsedMs: 4000), .press, .release(heldMs: 100, side: .left)), at(2))
    }

    func test_tocco_a_destra_scheda_dopo() {
        XCTAssertEqual(run(at(0, elapsedMs: 1000), .press, .release(heldMs: 100, side: .right)), at(1))
    }

    func test_tenere_premuto_ferma_il_tempo_il_rilascio_lungo_non_naviga() {
        let pressed = run(at(1, elapsedMs: 1000), .press)
        XCTAssertTrue(pressed.paused)
        let held = run(pressed, .tick(dt: 3000))
        XCTAssertEqual(held.elapsedMs, 1000)
        XCTAssertEqual(held.index, 1)
        let released = run(held, .release(heldMs: 400, side: .right))
        XCTAssertEqual(released, at(1, elapsedMs: 1000))
        XCTAssertEqual(run(released, .tick(dt: 500)).elapsedMs, 1500)
    }

    func test_rilascio_a_HOLD_MS_esatti_pausa_non_tocco() {
        XCTAssertEqual(run(at(1), .press, .release(heldMs: Stories.holdMs, side: .right)), at(1))
    }

    func test_pause_e_resume() {
        let paused = run(at(1, elapsedMs: 200), .pause, .tick(dt: 5000))
        XCTAssertEqual(paused, at(1, elapsedMs: 200, paused: true))
        XCTAssertEqual(run(paused, .resume, .tick(dt: 300)), at(1, elapsedMs: 500))
    }

    func test_quiz_senza_risposta_non_avanza_dopo_la_risposta_QUIZ_REVEAL_MS() {
        let waiting = run(at(2), .tick(dt: 10_000), .tick(dt: 10_000))
        XCTAssertEqual(waiting.index, 2)
        XCTAssertEqual(Stories.progressOf(waiting, .quiz), 0)
        let answered = run(waiting, .answer)
        XCTAssertEqual(answered, at(2, answered: true))
        let revealing = run(answered, .tick(dt: 1500))
        XCTAssertEqual(revealing.index, 2)
        XCTAssertEqual(Stories.progressOf(revealing, .quiz), 0.5, accuracy: 0.005)
        XCTAssertEqual(run(answered, .tick(dt: Stories.quizRevealMs)).index, 3)
    }

    func test_quiz_la_risposta_resta_data_anche_tornando_indietro() {
        XCTAssertEqual(run(at(1), .answer), at(1))
        let after = run(at(2), .answer, .tick(dt: Stories.quizRevealMs))
        XCTAssertEqual(after, at(3, answered: true))
        let back = run(after, .press, .release(heldMs: 50, side: .left))
        XCTAssertEqual(back, at(2, answered: true))
        XCTAssertEqual(run(back, .tick(dt: Stories.quizRevealMs)).index, 3)
    }

    func test_quiz_si_puo_saltare_con_un_tocco_a_destra() {
        XCTAssertEqual(run(at(2), .press, .release(heldMs: 80, side: .right)), at(3))
    }

    func test_ultima_scheda_tick_e_destra_non_avanzano() {
        let ticked = run(at(4, elapsedMs: 5000), .tick(dt: 4000))
        XCTAssertEqual(ticked, at(4, elapsedMs: Stories.cardMs))
        XCTAssertEqual(Stories.progressOf(ticked, .final), 1)
        XCTAssertEqual(run(ticked, .press, .release(heldMs: 50, side: .right)), ticked)
    }

    func test_nessuna_scheda_stato_invariato() {
        let s = Stories.initialStory()
        XCTAssertEqual(Stories.storyReducer(s, .tick(dt: 9000), cards: []), s)
        XCTAssertEqual(Stories.storyReducer(s, .release(heldMs: 10, side: .right), cards: []), s)
    }

    func test_indice_oltre_la_fine_riportato_sull_ultima() {
        XCTAssertEqual(Stories.storyReducer(at(9), .tick(dt: 10), cards: CARDS), at(4, elapsedMs: 10))
    }

    func test_progressOf_tra_0_e_1() {
        XCTAssertEqual(Stories.progressOf(at(0), .intro), 0)
        XCTAssertEqual(Stories.progressOf(at(0, elapsedMs: 3000), .intro), 0.5, accuracy: 0.005)
        XCTAssertEqual(Stories.progressOf(at(0, elapsedMs: 99_999), .intro), 1)
        XCTAssertEqual(Stories.progressOf(at(0, elapsedMs: -5), .intro), 0)
        XCTAssertEqual(Stories.progressOf(at(2, elapsedMs: 99_999), .quiz), 0)
        XCTAssertEqual(Stories.progressOf(at(2, elapsedMs: 99_999, answered: true), .quiz), 1)
    }

    func test_isFinished_solo_sull_ultima_scheda_con_l_avanzamento_pieno() {
        XCTAssertFalse(Stories.isFinished(at(0), cards: CARDS))
        XCTAssertFalse(Stories.isFinished(at(3, elapsedMs: Stories.cardMs), cards: CARDS))
        XCTAssertFalse(Stories.isFinished(at(4, elapsedMs: Stories.cardMs - 1), cards: CARDS))
        XCTAssertTrue(Stories.isFinished(run(at(4), .tick(dt: Stories.cardMs)), cards: CARDS))
        XCTAssertTrue(Stories.isFinished(at(9, elapsedMs: Stories.cardMs), cards: CARDS))
        // quiz last: over only after the answer and the solution
        let quizLast: [WrappedCardKind] = [.intro, .quiz]
        XCTAssertFalse(Stories.isFinished(at(1, elapsedMs: 99_999), cards: quizLast))
        XCTAssertTrue(Stories.isFinished(at(1, elapsedMs: Stories.quizRevealMs, answered: true), cards: quizLast))
        XCTAssertTrue(Stories.isFinished(Stories.initialStory(), cards: []))
    }
}
