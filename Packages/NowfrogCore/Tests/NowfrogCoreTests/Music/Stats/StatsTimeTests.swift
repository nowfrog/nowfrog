import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/time.test.ts` (TZ=Europe/Rome: `romeCalendar`, `romeMs`, `romeDate`).
final class StatsTimeTests: XCTestCase {
    private let H: Int64 = 3_600_000
    private let DAY: Int64 = 86_400_000
    private let rome = romeCalendar
    private var romeZone: TimeZone { romeCalendar.timeZone }

    private func ms(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Int64 { romeMs(y, m, d, h) }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date { romeDate(y, m, d, h, min) }
    private func periodAt(_ k: StatsPeriodKind, _ d: Date) -> StatsPeriod { StatsTime.periodAt(k, d, calendar: rome) }
    private func allTime(_ first: Int64?, _ now: Date) -> StatsPeriod { StatsTime.allTime(first, now: now, calendar: rome) }
    private func shift(_ p: StatsPeriod, _ delta: Int) throws -> StatsPeriod { try StatsTime.shiftPeriod(p, delta, calendar: rome) }
    private func arrow(_ p: StatsPeriod, _ delta: Int, _ first: Int64?, _ now: Date) -> StatsPeriod? {
        StatsTime.arrowTarget(p, delta: delta, firstPlayMs: first, now: now, calendar: rome)
    }
    private func period(_ kind: StatsPeriodKind, _ key: String, _ start: Int64, _ end: Int64) -> StatsPeriod {
        StatsPeriod(kind: kind, key: key, start: start, end: end)
    }
    /// SF `Date.UTC(y, m0, d, h, min)`.
    private func utc(_ y: Int, _ m0: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Int64 { utcMs(y, m0, d, h) + Int64(min) * 60_000 }

    // MARK: weekdayDate

    func test_weekdayDate_un_giorno_con_quel_giorno_della_settimana_da_lunedi_0_a_domenica_6() {
        XCTAssertEqual(rome.component(.weekday, from: StatsTime.weekdayDate(0, calendar: rome)), 2) // Monday
        XCTAssertEqual(rome.component(.weekday, from: StatsTime.weekdayDate(2, calendar: rome)), 4) // Wednesday
        XCTAssertEqual(rome.component(.weekday, from: StatsTime.weekdayDate(6, calendar: rome)), 1) // Sunday
        XCTAssertEqual(rome.component(.hour, from: StatsTime.weekdayDate(6, calendar: rome)), 0)
    }

    // MARK: periodAt

    func test_settimana_dal_lunedi_alle_00_00_locali() {
        XCTAssertEqual(periodAt(.week, date(2026, 10, 17, 10)), period(.week, "week:2026-11-16", ms(2026, 10, 16), ms(2026, 10, 23)))
    }

    func test_settimana_di_167_h_marzo_e_di_169_h_ottobre() {
        let march = periodAt(.week, date(2026, 2, 29, 12))
        XCTAssertEqual(march.end - march.start, 167 * H)
        let october = periodAt(.week, date(2026, 9, 25, 12))
        XCTAssertEqual(october.end - october.start, 169 * H)
    }

    func test_domenica_sera_e_ancora_nella_settimana_del_lunedi_prima() {
        XCTAssertEqual(periodAt(.week, date(2026, 10, 22, 23, 30)).key, "week:2026-11-16")
    }

    func test_mese_e_anno() {
        XCTAssertEqual(periodAt(.month, date(2026, 10, 17)), period(.month, "month:2026-11", ms(2026, 10, 1), ms(2026, 11, 1)))
        XCTAssertEqual(periodAt(.year, date(2026, 10, 17)), period(.year, "year:2026", ms(2026, 0, 1), ms(2027, 0, 1)))
    }

    // MARK: dayRange and allTime

    func test_giorno_locale_anche_quello_di_23_ore() {
        XCTAssertEqual(StatsTime.dayRange(date(2026, 10, 17, 10), calendar: rome), StatsTimeRange(start: ms(2026, 10, 17), end: ms(2026, 10, 18)))
        let r = StatsTime.dayRange(date(2026, 2, 29, 12), calendar: rome)
        XCTAssertEqual(r.end - r.start, 23 * H)
    }

    func test_sempre_dalla_mezzanotte_del_primo_ascolto_o_di_oggi_a_quella_di_domani() {
        let now = date(2026, 10, 17, 10)
        XCTAssertEqual(allTime(ms(2026, 10, 15, 18), now), period(.all, "all", ms(2026, 10, 15), ms(2026, 10, 18)))
        XCTAssertEqual(allTime(nil, now), period(.all, "all", ms(2026, 10, 17), ms(2026, 10, 18)))
    }

    func test_sempre_un_primo_ascolto_nel_futuro_parte_da_oggi_start_minore_uguale_end() {
        let now = date(2026, 10, 17, 10)
        let p = allTime(ms(2027, 0, 5, 12), now)
        XCTAssertEqual(p, period(.all, "all", ms(2026, 10, 17), ms(2026, 10, 18)))
        XCTAssertLessThanOrEqual(p.start, p.end)
    }

    // MARK: shiftPeriod and isCurrent

    func test_mese_prima_attraverso_il_cambio_di_anno() throws {
        XCTAssertEqual(try shift(periodAt(.month, date(2026, 0, 5)), -1).key, "month:2025-12")
        XCTAssertEqual(try shift(periodAt(.month, date(2025, 11, 5)), 1).key, "month:2026-01")
    }

    func test_settimana_e_anno() throws {
        XCTAssertEqual(try shift(periodAt(.week, date(2026, 10, 17)), -1), periodAt(.week, date(2026, 10, 9)))
        XCTAssertEqual(try shift(periodAt(.week, date(2026, 2, 25)), 1).key, "week:2026-03-30")
        XCTAssertEqual(try shift(periodAt(.year, date(2026, 5, 1)), -1).key, "year:2025")
    }

    func test_sempre_non_si_sposta() {
        XCTAssertThrowsError(try shift(allTime(nil, date(2026, 10, 17)), -1)) { e in
            XCTAssertEqual(e as? StatsTimeError, .allTimeDoesNotShift)
        }
    }

    func test_isCurrent() {
        let now = date(2026, 10, 17, 10)
        XCTAssertTrue(StatsTime.isCurrent(periodAt(.month, now), now: now))
        XCTAssertFalse(StatsTime.isCurrent(periodAt(.month, date(2026, 9, 3)), now: now))
        XCTAssertTrue(StatsTime.isCurrent(allTime(nil, now), now: now))
    }

    // MARK: arrowTarget

    private let arrowNow = romeDate(2026, 10, 17, 10)
    private let first = romeMs(2025, 5, 3)

    func test_arrowTarget_parte_dal_periodo_richiesto_non_da_quello_ancora_mostrato() {
        let requested = periodAt(.month, arrowNow)
        XCTAssertEqual(arrow(requested, -1, first, arrowNow)?.key, "month:2026-10")
    }

    func test_arrowTarget_due_tocchi_rapidi_fanno_due_passi() {
        let one = arrow(periodAt(.week, arrowNow), -1, first, arrowNow)
        XCTAssertEqual(one?.key, "week:2026-11-09")
        XCTAssertEqual(one.flatMap { arrow($0, -1, first, arrowNow) }?.key, "week:2026-11-02")
    }

    func test_arrowTarget_niente_freccia_sempre_prima_del_primo_ascolto_oltre_il_periodo_in_corso() {
        XCTAssertNil(arrow(allTime(first, arrowNow), -1, first, arrowNow))
        XCTAssertNil(arrow(allTime(first, arrowNow), 1, first, arrowNow))
        XCTAssertNil(arrow(periodAt(.month, arrowNow), -1, nil, arrowNow))
        XCTAssertNil(arrow(periodAt(.month, date(2025, 5, 20)), -1, first, arrowNow))
        XCTAssertNil(arrow(periodAt(.month, arrowNow), 1, first, arrowNow))
    }

    func test_arrowTarget_avanti_da_un_periodo_passato_arriva_fino_a_quello_in_corso() {
        XCTAssertEqual(arrow(periodAt(.year, date(2025, 0, 1)), 1, first, arrowNow), periodAt(.year, arrowNow))
    }

    // MARK: comparisonRange

    func test_mese_in_corso_lo_stesso_tratto_del_mese_prima() {
        let now = date(2026, 10, 17, 10)
        XCTAssertEqual(StatsTime.comparisonRange(periodAt(.month, now), now: now, calendar: rome),
                       StatsTimeRange(start: ms(2026, 9, 1), end: ms(2026, 9, 17, 10)))
    }

    func test_mese_in_corso_dopo_un_febbraio_corto_si_ferma_alla_fine_di_febbraio() {
        let now = date(2026, 2, 31, 12)
        XCTAssertEqual(StatsTime.comparisonRange(periodAt(.month, now), now: now, calendar: rome)?.end, ms(2026, 2, 1))
    }

    func test_periodo_passato_il_periodo_prima_intero() {
        let now = date(2026, 10, 17, 10)
        XCTAssertEqual(StatsTime.comparisonRange(periodAt(.month, date(2026, 9, 10)), now: now, calendar: rome),
                       StatsTimeRange(start: ms(2026, 8, 1), end: ms(2026, 9, 1)))
    }

    func test_sempre_nessun_confronto() {
        let now = date(2026, 10, 17, 10)
        XCTAssertNil(StatsTime.comparisonRange(allTime(ms(2026, 0, 1), now), now: now, calendar: rome))
    }

    // MARK: deltaPercent

    func test_percentuale_arrotondata_null_senza_periodo_prima() {
        XCTAssertEqual(StatsTime.deltaPercent(1284, 1146), 12)
        XCTAssertNil(StatsTime.deltaPercent(0, 0))
        XCTAssertNil(StatsTime.deltaPercent(5, 0))
        XCTAssertEqual(StatsTime.deltaPercent(0, 10), -100)
    }

    func test_mai_meno_0() {
        let d = StatsTime.deltaPercent(1000, 1002)
        XCTAssertEqual(d, 0)
        XCTAssertEqual(d.map { String($0) }, "0")
    }

    // MARK: offsetSegments

    func test_il_2026_a_roma_ha_3_tratti() throws {
        let year = periodAt(.year, date(2026, 5, 1))
        XCTAssertEqual(try StatsTime.offsetSegments(year.range, timeZone: romeZone), [
            OffsetSegment(start: year.start, end: utc(2026, 2, 29, 1), offsetMs: 3_600_000),
            OffsetSegment(start: utc(2026, 2, 29, 1), end: utc(2026, 9, 25, 1), offsetMs: 7_200_000),
            OffsetSegment(start: utc(2026, 9, 25, 1), end: year.end, offsetMs: 3_600_000),
        ])
    }

    func test_fuso_fisso_a_mezz_ora_un_tratto_solo() throws {
        let year = periodAt(.year, date(2026, 5, 1))
        XCTAssertEqual(try StatsTime.offsetSegments(year.range) { _ in 19_800_000 },
                       [OffsetSegment(start: year.start, end: year.end, offsetMs: 19_800_000)])
    }

    func test_cambio_nell_ultimo_millisecondo_e_intervallo_vuoto() throws {
        let r = StatsTimeRange(start: 0, end: 10 * 86_400_000)
        let change = r.end - 1
        XCTAssertEqual(try StatsTime.offsetSegments(r) { $0 < change ? 0 : 1_800_000 }, [
            OffsetSegment(start: 0, end: change, offsetMs: 0),
            OffsetSegment(start: change, end: r.end, offsetMs: 1_800_000),
        ])
        XCTAssertEqual(try StatsTime.offsetSegments(StatsTimeRange(start: 5, end: 5)), [])
    }

    func test_oltre_300_tratti_lancia_RangeError() {
        XCTAssertEqual(StatsTime.maxSegments, 300)
        let alternating: (Int64) -> Int64 = { ($0 / 86_400_000) % 2 * 3_600_000 }
        XCTAssertThrowsError(try StatsTime.offsetSegments(StatsTimeRange(start: 0, end: 400 * 86_400_000), offsetAt: alternating)) { e in
            XCTAssertEqual(e as? StatsTimeError, .tooManySegments)
        }
    }

    // MARK: localOffsetMs, localDay and dayToDate

    func test_offset_di_roma_in_inverno_e_in_estate() {
        XCTAssertEqual(StatsTime.localOffsetMs(ms(2026, 0, 15), timeZone: romeZone), 3_600_000)
        XCTAssertEqual(StatsTime.localOffsetMs(ms(2026, 6, 15), timeZone: romeZone), 7_200_000)
    }

    func test_00_30_del_29_3_2026_a_roma_e_il_giorno_29() {
        let day = StatsTime.localDay(utc(2026, 2, 28, 23, 30), offsetMs: 3_600_000)
        XCTAssertEqual(day, StatsTime.localDay(ms(2026, 2, 29), offsetMs: 3_600_000))
        XCTAssertEqual(StatsTime.dayToDate(day, calendar: rome), date(2026, 2, 29))
    }

    func test_fuso_a_mezz_ora_le_23_45_utc_del_16_11_sono_le_5_15_del_17_11_a_kolkata() {
        let day = StatsTime.localDay(utc(2026, 10, 16, 23, 45), offsetMs: 19_800_000)
        XCTAssertEqual(StatsTime.dayToDate(day, calendar: rome), date(2026, 10, 17))
    }

    // MARK: canGoBack and sinceDate

    func test_canGoBack() {
        let nov = periodAt(.month, date(2026, 10, 17))
        XCTAssertFalse(StatsTime.canGoBack(nov, firstPlayMs: ms(2026, 10, 15)))
        XCTAssertTrue(StatsTime.canGoBack(nov, firstPlayMs: ms(2026, 9, 3)))
        XCTAssertFalse(StatsTime.canGoBack(nov, firstPlayMs: nil))
    }

    func test_sinceDate() {
        let year = periodAt(.year, date(2026, 10, 17))
        XCTAssertEqual(StatsTime.sinceDate(year, firstPlayMs: ms(2026, 10, 15, 18), calendar: rome), date(2026, 10, 15))
        XCTAssertNil(StatsTime.sinceDate(periodAt(.month, date(2026, 10, 17)), firstPlayMs: ms(2026, 9, 3), calendar: rome))
        XCTAssertNil(StatsTime.sinceDate(year, firstPlayMs: nil, calendar: rome))
        let now = date(2026, 10, 17)
        XCTAssertEqual(StatsTime.sinceDate(allTime(ms(2026, 10, 15, 18), now), firstPlayMs: ms(2026, 10, 15, 18), calendar: rome),
                       date(2026, 10, 15))
    }

    // MARK: periodLabel

    private let labelNow = romeDate(2026, 10, 17, 10)
    private func label(_ p: StatsPeriod, _ tr: SFTranslator = italian) -> String {
        StatsTime.periodLabel(p, now: labelNow, translator: tr, calendar: rome)
    }

    func test_periodLabel_in_italiano() {
        XCTAssertEqual(label(periodAt(.week, labelNow)), "Questa settimana")
        XCTAssertEqual(label(periodAt(.week, date(2026, 10, 10))), "9 nov – 15 nov")
        XCTAssertEqual(label(periodAt(.month, labelNow)), "novembre")
        XCTAssertEqual(label(periodAt(.month, date(2025, 9, 10))), "ottobre 2025")
        XCTAssertEqual(label(periodAt(.year, labelNow)), "2026")
        XCTAssertEqual(label(allTime(nil, labelNow)), "Sempre")
    }

    func test_periodLabel_settimana_a_cavallo_di_due_anni_con_gli_anni() {
        XCTAssertEqual(label(periodAt(.week, date(2025, 11, 30))), "29 dic 2025 – 4 gen 2026")
    }

    func test_periodLabel_in_inglese() {
        XCTAssertEqual(label(periodAt(.week, labelNow), english), "This Week")
        XCTAssertEqual(label(periodAt(.week, date(2026, 10, 10)), english), "Nov 9 – Nov 15")
        XCTAssertEqual(label(periodAt(.month, date(2025, 9, 10)), english), "October 2025")
        XCTAssertEqual(label(allTime(nil, labelNow), english), "All Time")
    }

    // MARK: streak (no SF test case; covered by the insights tests in SF, ported here for the API)

    func test_streak_oggi_o_da_ieri_e_la_piu_lunga() {
        XCTAssertEqual(StatsTime.streak([10, 11, 12, 20, 21], today: 21).current, 2)
        XCTAssertEqual(StatsTime.streak([10, 11, 12, 20, 21], today: 22).current, 2)
        XCTAssertEqual(StatsTime.streak([10, 11, 12, 20, 21], today: 23).current, 0)
        XCTAssertEqual(StatsTime.streak([12, 10, 11, 11], today: 30).best, 3)
        XCTAssertEqual(StatsTime.streak([], today: 5).best, 0)
    }
}
