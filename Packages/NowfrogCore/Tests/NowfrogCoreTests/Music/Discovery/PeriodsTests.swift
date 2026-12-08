import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/discovery/periods.test.ts` (fixed zone Europe/Rome, as the SF test sets TZ).
final class PeriodsTests: XCTestCase {
    private func weekly(_ d: Date) -> String { DiscoveryPeriods.weekly(d, calendar: romeCalendar) }
    private func daily(_ d: Date) -> String { DiscoveryPeriods.daily(d, calendar: romeCalendar) }
    private func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func test_periodKeyWeekly_usa_il_lunedi_locale() {
        // Sunday 22/11/2026 23:30 and Monday 23/11/2026 00:10, Rome time.
        XCTAssertEqual(weekly(romeDate(2026, 10, 22, 23, 30)), "2026-11-16")
        XCTAssertEqual(weekly(romeDate(2026, 10, 23, 0, 10)), "2026-11-23")
        // The same instants in UTC: Monday 00:10 in Rome is still Sunday in UTC.
        XCTAssertEqual(weekly(iso("2026-11-22T22:30:00Z")), "2026-11-16")
        XCTAssertEqual(weekly(iso("2026-11-22T23:10:00Z")), "2026-11-23")
    }

    func test_tutta_la_settimana_ha_la_stessa_chiave_anche_a_cavallo_di_un_mese() {
        XCTAssertEqual(weekly(romeDate(2026, 10, 16, 0, 0)), "2026-11-16")
        XCTAssertEqual(weekly(romeDate(2026, 10, 19, 12, 0)), "2026-11-16")
        XCTAssertEqual(weekly(romeDate(2026, 11, 3, 9, 0)), "2026-11-30")
        XCTAssertEqual(weekly(romeDate(2027, 0, 2, 9, 0)), "2026-12-28")
    }

    func test_il_cambio_dell_ora_legale_non_sposta_il_lunedi() {
        // Sunday 25/10/2026: end of daylight saving time in Italy.
        XCTAssertEqual(weekly(romeDate(2026, 9, 25, 23, 59)), "2026-10-19")
        XCTAssertEqual(weekly(romeDate(2026, 9, 26, 0, 1)), "2026-10-26")
    }

    func test_periodKeyDaily_usa_il_giorno_locale() {
        XCTAssertEqual(daily(romeDate(2026, 10, 15, 23, 59)), "2026-11-15")
        XCTAssertEqual(daily(iso("2026-11-15T23:30:00Z")), "2026-11-16")
        XCTAssertEqual(daily(romeDate(2026, 0, 5, 0, 0)), "2026-01-05")
    }
}
