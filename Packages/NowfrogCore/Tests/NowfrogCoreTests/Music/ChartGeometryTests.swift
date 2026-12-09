import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/visual/chartGeometry.test.ts`.
final class ChartGeometryTests: XCTestCase {
    // MARK: barScales

    func test_barScales_tutto_0_se_il_massimo_e_0() {
        XCTAssertEqual(ChartGeometry.barScales([0, 0]), [0, 0])
    }

    func test_barScales_0_1_sul_massimo() {
        XCTAssertEqual(ChartGeometry.barScales([5, 10]), [0.5, 1])
    }

    func test_barScales_lista_vuota_valori_negativi_o_non_finiti_contano_0() {
        XCTAssertEqual(ChartGeometry.barScales([]), [])
        XCTAssertEqual(ChartGeometry.barScales([-3, .nan, 4]), [0, 0, 1])
    }

    // MARK: sectorAt

    private func at(_ x: Double, _ y: Double) -> Int? { ChartGeometry.sectorAt(x: x, y: y, size: 200, sectors: 24, innerRatio: 0.3) }

    func test_sectorAt_settore_0_alle_12() {
        XCTAssertEqual(at(100, 5), 0)
    }

    func test_sectorAt_alle_3_il_settore_6_senso_orario() {
        XCTAssertEqual(at(195, 100), 6)
    }

    func test_sectorAt_alle_6_il_12_alle_9_il_18_appena_prima_delle_12_il_23() {
        XCTAssertEqual(at(100, 195), 12)
        XCTAssertEqual(at(5, 100), 18)
        XCTAssertEqual(at(99, 5), 23)
    }

    func test_sectorAt_null_nel_foro_centrale_e_fuori_dal_cerchio() {
        XCTAssertNil(at(100, 100))
        XCTAssertNil(at(100, 75))
        XCTAssertNil(at(0, 0))
    }

    func test_sectorAt_null_con_misure_non_valide() {
        XCTAssertNil(ChartGeometry.sectorAt(x: 10, y: 10, size: 0, sectors: 24, innerRatio: 0.3))
        XCTAssertNil(ChartGeometry.sectorAt(x: 100, y: 5, size: 200, sectors: 0, innerRatio: 0.3))
    }

    // MARK: smoothCurve

    func test_smoothCurve_i_null_si_riempiono_dai_vicini() {
        XCTAssertEqual(ChartGeometry.smoothCurve([0, nil, 1], samples: 3), [0, 0.5, 1])
    }

    func test_smoothCurve_tutto_null_array_vuoto() {
        XCTAssertEqual(ChartGeometry.smoothCurve([nil], samples: 4), [])
        XCTAssertEqual(ChartGeometry.smoothCurve([], samples: 4), [])
    }

    func test_smoothCurve_null_ai_bordi_si_copia_il_vicino() {
        XCTAssertEqual(ChartGeometry.smoothCurve([nil, 0.4, nil], samples: 3), [0.4, 0.4, 0.4])
    }

    func test_smoothCurve_coseno_passa_dai_punti_piatta_agli_estremi_simmetrica_a_meta() {
        let c = ChartGeometry.smoothCurve([0, 1], samples: 5)
        XCTAssertEqual(c.count, 5)
        guard c.count == 5 else { return }
        XCTAssertEqual(c[0], 0)
        XCTAssertEqual(c[4], 1)
        XCTAssertEqual(c[2], 0.5, accuracy: 1e-10)
        XCTAssertEqual(c[1], (1 - cos(Double.pi / 4)) / 2, accuracy: 1e-10)
        XCTAssertEqual(c[1] + c[3], 1, accuracy: 1e-10)
    }

    func test_smoothCurve_un_solo_valore_o_un_solo_campione() {
        XCTAssertEqual(ChartGeometry.smoothCurve([0.7], samples: 3), [0.7, 0.7, 0.7])
        XCTAssertEqual(ChartGeometry.smoothCurve([0.2, 0.9], samples: 1), [0.2])
        XCTAssertEqual(ChartGeometry.smoothCurve([0.2, 0.9], samples: 0), [])
    }

    // MARK: ringHalves

    private func halves(_ p: Double) -> [Double] { let h = ChartGeometry.ringHalves(p); return [h.first, h.second] }

    func test_ringHalves_un_quarto_solo_la_prima_meta() {
        XCTAssertEqual(halves(0.25), [90, 0])
    }

    func test_ringHalves_tre_quarti_prima_meta_piena() {
        XCTAssertEqual(halves(0.75), [180, 90])
    }

    func test_ringHalves_limitato_a_0_1() {
        XCTAssertEqual(halves(2), [180, 180])
        XCTAssertEqual(halves(-1), [0, 0])
        XCTAssertEqual(halves(.nan), [0, 0])
    }

    // MARK: groupDigits

    func test_groupDigits_migliaia_col_separatore_della_lingua() {
        XCTAssertEqual(ChartGeometry.groupDigits(1284, group: "."), "1.284")
        XCTAssertEqual(ChartGeometry.groupDigits(1234567, group: ","), "1,234,567")
        XCTAssertEqual(ChartGeometry.groupDigits(999, group: "."), "999")
    }

    func test_groupDigits_arrotonda_e_tiene_il_segno() {
        XCTAssertEqual(ChartGeometry.groupDigits(1499.6, group: "."), "1.500")
        XCTAssertEqual(ChartGeometry.groupDigits(-12345, group: "."), "-12.345")
        XCTAssertEqual(ChartGeometry.groupDigits(Double.nan, group: "."), "0")
    }

    func test_groupDigits_minGrouping_2_italiano_4_cifre_senza_separatore_da_5_in_su_raggruppate() {
        XCTAssertEqual(ChartGeometry.groupDigits(1000, group: ".", minGrouping: 2), "1000")
        XCTAssertEqual(ChartGeometry.groupDigits(9999, group: ".", minGrouping: 2), "9999")
        XCTAssertEqual(ChartGeometry.groupDigits(-1284, group: ".", minGrouping: 2), "-1284")
        XCTAssertEqual(ChartGeometry.groupDigits(10000, group: ".", minGrouping: 2), "10.000")
        XCTAssertEqual(ChartGeometry.groupDigits(1234567, group: ".", minGrouping: 2), "1.234.567")
        XCTAssertEqual(ChartGeometry.groupDigits(1000, group: ",", minGrouping: 1), "1,000")
    }

    // MARK: digitGrouping: the animated number ends equal to fmt().number

    private let values = [0, 7, 999, 1000, 1284, 9999, 10000, 123456, 1234567, -1284, -12345]

    func test_digitGrouping_italiano_punto_minGrouping_2() {
        let f = SFFormats(locale: "it-IT")
        let g = ChartGeometry.digitGrouping { f.number($0) }
        XCTAssertEqual(g.group, ".")
        XCTAssertEqual(g.minGrouping, 2)
        for v in values { XCTAssertEqual(ChartGeometry.groupDigits(v, group: g.group, minGrouping: g.minGrouping), f.number(Double(v))) }
    }

    func test_digitGrouping_inglese_virgola_minGrouping_1() {
        let f = SFFormats(locale: "en-US")
        let g = ChartGeometry.digitGrouping { f.number($0) }
        XCTAssertEqual(g.group, ",")
        XCTAssertEqual(g.minGrouping, 1)
        for v in values { XCTAssertEqual(ChartGeometry.groupDigits(v, group: g.group, minGrouping: g.minGrouping), f.number(Double(v))) }
    }

    func test_digitGrouping_formati_fissi_senza_Intl_raggruppa_sempre() {
        let g = ChartGeometry.digitGrouping { $0 == 1000 ? "1.000" : "1.000.000" }
        XCTAssertEqual(g.group, ".")
        XCTAssertEqual(g.minGrouping, 1)
    }
}
