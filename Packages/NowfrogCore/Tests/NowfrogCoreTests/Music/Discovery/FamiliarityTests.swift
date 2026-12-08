import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/familiarity.test.ts`.
final class FamiliarityTests: XCTestCase {
    private func expectWeights(_ f: Double, _ radio: Double, _ similar: Double, _ far: Double, line: UInt = #line) {
        let w = Familiarity.poolWeights(f)
        XCTAssertEqual(w.radio, radio, accuracy: 1e-10, line: line)
        XCTAssertEqual(w.similar, similar, accuracy: 1e-10, line: line)
        XCTAssertEqual(w.far, far, accuracy: 1e-10, line: line)
    }

    func test_poolWeights_ai_tre_punti_fissi() {
        expectWeights(0, 1, 0, 0)
        expectWeights(0.5, 0.5, 0.5, 0)
        expectWeights(1, 0.2, 0.3, 0.5)
    }

    func test_poolWeights_interpola_linearmente_tra_i_punti_fissi() {
        expectWeights(0.25, 0.75, 0.25, 0)
        expectWeights(0.75, 0.35, 0.4, 0.25)
    }

    func test_poolWeights_limita_i_valori_fuori_da_0_1() {
        expectWeights(-1, 1, 0, 0)
        expectWeights(2, 0.2, 0.3, 0.5)
    }

    func test_poolWeights_la_somma_e_sempre_1() {
        for f in [-1, 0, 0.1, 0.25, 0.3, 0.5, 0.6, 0.75, 0.9, 1, 2] {
            let w = Familiarity.poolWeights(f)
            XCTAssertEqual(w.radio + w.similar + w.far, 1, accuracy: 1e-10)
        }
    }

    func test_parseFamiliarity_legge_il_valore_salvato_altrimenti_il_predefinito() {
        XCTAssertEqual(Familiarity.defaultValue, 0.3)
        XCTAssertEqual(Familiarity.parse("0.8"), 0.8)
        XCTAssertEqual(Familiarity.parse(nil), Familiarity.defaultValue)
        XCTAssertEqual(Familiarity.parse("abc"), Familiarity.defaultValue)
        XCTAssertEqual(Familiarity.parse(""), Familiarity.defaultValue)
        XCTAssertEqual(Familiarity.parse("3"), 1)
    }
}
