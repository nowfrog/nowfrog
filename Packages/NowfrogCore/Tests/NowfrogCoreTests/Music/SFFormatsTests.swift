import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/i18n/format.test.ts` (`createFormats` only), dates in Europe/Rome.
final class SFFormatsTests: XCTestCase {
    private let rome = TimeZone(identifier: "Europe/Rome")!
    private var itF: SFFormats { SFFormats(locale: "it-IT", timeZone: rome) }
    private var enF: SFFormats { SFFormats(locale: "en-US", timeZone: rome) }
    private let d = romeDate(2026, 10, 16, 14, 32)

    /// JS `toMatch(/^...\s...$/u)`: `\s` also matches U+202F (narrow no-break space of recent ICU).
    private func assertMatches(_ s: String, _ pattern: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(s.range(of: pattern, options: .regularExpression), "\"\(s)\" !~ \(pattern)", file: file, line: line)
    }

    func test_data_lunga() {
        XCTAssertEqual(itF.longDate(d), "lunedì 16 novembre")
        XCTAssertEqual(enF.longDate(d), "Monday, November 16")
    }

    func test_data_breve_senza_anno() {
        XCTAssertEqual(itF.shortDate(d, withYear: false), "16 nov")
        XCTAssertEqual(enF.shortDate(d, withYear: false), "Nov 16")
    }

    func test_data_breve_con_anno() {
        XCTAssertEqual(itF.shortDate(romeDate(2025, 7, 3), withYear: true), "3 ago 2025")
        XCTAssertEqual(enF.shortDate(romeDate(2025, 7, 3), withYear: true), "Aug 3, 2025")
    }

    func test_ora() {
        XCTAssertEqual(itF.time(d), "14:32")
        assertMatches(enF.time(d), #"^2:32\sPM$"#)
        XCTAssertEqual(itF.time(romeDate(2026, 10, 16, 0, 5)), "00:05")
        XCTAssertEqual(itF.time(romeDate(2026, 10, 16, 9, 5)), "09:05")
        assertMatches(enF.time(romeDate(2026, 10, 16, 0, 5)), #"^12:05\sAM$"#)
    }

    func test_giorno_e_mese_per_esteso() {
        let day = romeDate(2026, 10, 15)
        XCTAssertEqual(itF.dayMonth(day, withYear: false), "15 novembre")
        XCTAssertEqual(enF.dayMonth(day, withYear: false), "November 15")
        XCTAssertEqual(itF.dayMonth(day, withYear: true), "15 novembre 2026")
        XCTAssertEqual(enF.dayMonth(day, withYear: true), "November 15, 2026")
    }

    func test_mese() {
        XCTAssertEqual(itF.month(romeDate(2026, 10, 1), withYear: false), "novembre")
        XCTAssertEqual(itF.month(romeDate(2025, 10, 1), withYear: true), "novembre 2025")
        XCTAssertEqual(enF.month(romeDate(2026, 10, 1), withYear: false), "November")
        XCTAssertEqual(enF.month(romeDate(2025, 10, 1), withYear: true), "November 2025")
    }

    func test_iniziale_del_giorno_della_settimana() {
        XCTAssertEqual(itF.weekdayNarrow(romeDate(2026, 10, 16)), "L")
        XCTAssertEqual(enF.weekdayNarrow(romeDate(2026, 10, 16)), "M")
    }

    func test_nome_del_giorno_della_settimana() {
        XCTAssertEqual(itF.weekday(romeDate(2026, 10, 16)), "lunedì")
        XCTAssertEqual(enF.weekday(romeDate(2026, 10, 22)), "Sunday")
    }

    func test_ora_intera() {
        XCTAssertEqual(itF.hour(romeDate(2026, 0, 1, 18)), "18")
        assertMatches(enF.hour(romeDate(2026, 0, 1, 18)), #"^6\sPM$"#)
    }

    func test_numeri() {
        XCTAssertEqual(itF.number(3.5, maxFractionDigits: 1), "3,5")
        XCTAssertEqual(enF.number(3.5, maxFractionDigits: 1), "3.5")
    }

    func test_anno_senza_separatore_delle_migliaia() {
        XCTAssertEqual(enF.number(2026), "2,026")
        XCTAssertEqual(enF.year(2026), "2026")
        XCTAssertEqual(itF.year(2026), "2026")
        XCTAssertEqual(itF.year(12026), "12026")
        // SF `year(2026.7)`: the Swift API takes an Int, so the truncation happens at the call site.
        XCTAssertEqual(enF.year(Int(2026.7)), "2026")
    }

    func test_formatter_del_traduttore() {
        XCTAssertEqual(SFTranslator(language: .it, locale: "it-IT").formats(timeZone: rome).longDate(d), "lunedì 16 novembre")
    }
}
