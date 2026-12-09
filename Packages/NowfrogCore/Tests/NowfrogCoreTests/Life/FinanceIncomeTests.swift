import XCTest
@testable import NowfrogCore

// Expected income (salary, 13th/14th month, any recurring inflow): cadence date math, matching, prompt states,
// notifications and the "never double-count" rules. Calendar facts used below (2026): Dec 27 is a Sunday, Dec 31 a
// Thursday, Feb 28 a Saturday, Aug 1 a Saturday, May 31 a Sunday, Oct 23 a Friday. Rome's clocks change on
// Sunday March 29 and Sunday October 25.
final class IncomeScheduleTests: XCTestCase {
    let cal = calendar()

    func day(_ s: IncomeSchedule, _ period: String) -> String { s.expectedDay(period: period, cal)?.key ?? "nil" }

    func testMonthlyOnADayShiftsOffTheWeekend() {
        XCTAssertEqual(day(.monthly(day: 27), "2026-12"), "2026-12-27")                        // no shift: Sunday stays
        XCTAssertEqual(day(.monthly(day: 27, shift: .before), "2026-12"), "2026-12-25")         // Friday before
        XCTAssertEqual(day(.monthly(day: 27, shift: .after), "2026-12"), "2026-12-28")          // Monday after
        XCTAssertEqual(day(.monthly(day: 10, shift: .before), "2026-12"), "2026-12-10")         // a Thursday: unchanged
    }

    func testMonthEndsClampAndShiftsMayCrossTheMonth() {
        XCTAssertEqual(day(.monthly(day: 31), "2026-02"), "2026-02-28")
        XCTAssertEqual(day(.monthly(day: 30), "2028-02"), "2028-02-29")                         // leap year
        XCTAssertEqual(day(.monthly(day: 31), "2026-04"), "2026-04-30")
        XCTAssertEqual(day(.monthly(day: 31, shift: .before), "2026-02"), "2026-02-27")
        XCTAssertEqual(day(.monthly(day: 31, shift: .after), "2026-02"), "2026-03-02")          // into March, still February's
        XCTAssertEqual(day(.monthly(day: 1, shift: .before), "2026-08"), "2026-07-31")          // into July, still August's
    }

    func testLastBusinessDay() {
        XCTAssertEqual(day(.monthlyLastBusinessDay(), "2026-12"), "2026-12-31")
        XCTAssertEqual(day(.monthlyLastBusinessDay(), "2026-02"), "2026-02-27")
        XCTAssertEqual(day(.monthlyLastBusinessDay(), "2026-05"), "2026-05-29")
        XCTAssertEqual(day(.monthlyLastBusinessDay(), "2026-01"), "2026-01-30")
    }

    func testYearlyExtrasOnTheirMonth() {
        let thirteenth = IncomeSchedule.yearly(month: 12, day: 15, shift: .before)
        XCTAssertEqual(day(thirteenth, "2026"), "2026-12-15")
        XCTAssertEqual(thirteenth.period(of: IncomeDay(2026, 12, 15)), "2026")
        XCTAssertEqual(day(.yearlyLastBusinessDay(month: 6), "2026"), "2026-06-30")
        XCTAssertNil(thirteenth.expectedDay(period: "2026-12", cal))                            // a monthly key means nothing here
    }

    func testPeriodsInARangeIncludeShiftedNeighbours() {
        let s = IncomeSchedule.monthly(day: 1, shift: .before)
        let list = s.occurrences(from: IncomeDay(2026, 7, 30), through: IncomeDay(2026, 8, 31), cal)
        XCTAssertEqual(list.map(\.period), ["2026-08"])                                         // paid Jul 31
        XCTAssertEqual(list.map(\.day.key), ["2026-07-31"])
        let yearly = IncomeSchedule.yearly(month: 7, day: 1)
        XCTAssertEqual(yearly.occurrences(from: IncomeDay(2026, 1, 1), through: IncomeDay(2027, 12, 31), cal).map(\.period),
                       ["2026", "2027"])
    }

    func testDayArithmeticIsByCalendarDayNotSeconds() {
        let d = IncomeDay(2026, 10, 24)
        XCTAssertEqual(d.adding(days: 2, cal).key, "2026-10-26")
        XCTAssertEqual(wall(d.adding(days: 2, cal).date(hour: 9, cal), cal), "2026-10-26 09:00")  // across the clock change
        XCTAssertEqual(IncomeDay.of(at(2026, 3, 29, 0, 30, cal), cal).key, "2026-03-29")
        XCTAssertEqual(IncomeDay(2026, 12, 31).adding(days: 1, cal).key, "2027-01-01")
        XCTAssertEqual(IncomeDay(key: "2026-03-29"), IncomeDay(2026, 3, 29))
        XCTAssertNil(IncomeDay(key: "2026-13-01"))
        XCTAssertTrue(IncomeDay(2026, 2, 28) < IncomeDay(2026, 3, 1))
    }

    func testCodableRoundTripAndForwardCompatibleDecoding() throws {
        let income = ExpectedIncome(name: "Salary", amount: Decimal(string: "2150.40")!, currency: "EUR", accountId: UUID(),
                                    schedule: .monthly(day: 27, shift: .before), startDay: IncomeDay(2026, 12, 9))
        let data = try JSONFileStore.makeEncoder().encode(income)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(ExpectedIncome.self, from: data), income)
        let minimal = """
        {"id":"\(UUID().uuidString)","name":"Rent in","amount":500,"accountId":"\(UUID().uuidString)","schedule":{"frequency":"monthly","day":5}}
        """
        let decoded = try JSONFileStore.makeDecoder().decode(ExpectedIncome.self, from: Data(minimal.utf8))
        XCTAssertEqual(decoded.currency, "EUR")
        XCTAssertEqual(decoded.windowDays, 3)
        XCTAssertEqual(decoded.tolerancePercent, 5)
        XCTAssertEqual(decoded.schedule.rule, .dayOfMonth)
        XCTAssertEqual(decoded.schedule.shift, .none)
        XCTAssertTrue(decoded.active)
    }
}

final class IncomePlannerTests: XCTestCase {
    let cal = calendar()
    let account = UUID()

    func salary(window: Int = 3) -> ExpectedIncome {
        ExpectedIncome(name: "Salary", amount: 2000, currency: "EUR", accountId: account, schedule: .monthly(day: 27, shift: .after),
                       windowDays: window, startDay: IncomeDay(2026, 11, 1))
    }

    func states(_ file: FinanceIncomeFile, _ today: IncomeDay) -> [String] {
        IncomePlanner.occurrences(file, today: today, calendar: cal).map { "\($0.period) \($0.expected.key) \($0.state.rawValue)" }
    }

    func testStatesMoveFromUpcomingToDueToOverdue() {
        let file = FinanceIncomeFile(incomes: [salary()])
        // Expected Mon Dec 28 (Dec 27 is a Sunday), answered until Dec 31.
        XCTAssertEqual(states(file, IncomeDay(2026, 12, 20)).last, "2026-12 2026-12-28 upcoming")
        XCTAssertTrue(states(file, IncomeDay(2026, 12, 28)).contains("2026-12 2026-12-28 due"))          // plus January, next
        XCTAssertTrue(states(file, IncomeDay(2026, 12, 31)).contains("2026-12 2026-12-28 due"))
        XCTAssertTrue(states(file, IncomeDay(2027, 1, 1)).contains("2026-12 2026-12-28 overdue"))
        // November (Nov 27, a Friday) is after the start day: overdue until it is answered.
        XCTAssertTrue(states(file, IncomeDay(2026, 12, 20)).contains("2026-11 2026-11-27 overdue"))
    }

    func testOccurrencesBeforeTheStartAreIgnoredButOneStillInItsWindowCounts() {
        var s = salary()
        s.startDay = IncomeDay(2026, 11, 29)                     // Nov 27 + 3 days = Nov 30 ≥ start: still asked
        XCTAssertTrue(states(FinanceIncomeFile(incomes: [s]), IncomeDay(2026, 11, 29)).contains("2026-11 2026-11-27 due"))
        s.startDay = IncomeDay(2026, 12, 1)
        XCTAssertFalse(states(FinanceIncomeFile(incomes: [s]), IncomeDay(2026, 12, 1)).contains { $0.hasPrefix("2026-11") })
    }

    func testInactiveIncomesAndOldOverduesDropOut() {
        var s = salary()
        s.startDay = IncomeDay(2026, 1, 1)
        let file = FinanceIncomeFile(incomes: [s])
        let periods = IncomePlanner.occurrences(file, today: IncomeDay(2026, 12, 20), calendar: cal).map(\.period)
        XCTAssertFalse(periods.contains("2026-09"))               // more than 45 days overdue: no longer shown
        XCTAssertTrue(periods.contains("2026-11"))
        s.active = false
        XCTAssertTrue(IncomePlanner.occurrences(FinanceIncomeFile(incomes: [s]), today: IncomeDay(2026, 12, 20), calendar: cal).isEmpty)
    }

    func testNotYetAsksAgainTomorrowAndResolvedOnesAreQuiet() {
        let s = salary()
        var file = FinanceIncomeFile(incomes: [s])
        file.records = [IncomeRecord(incomeId: s.id, period: "2026-12", status: .snoozed, askAgainOn: IncomeDay(2026, 12, 29))]
        let today = IncomePlanner.occurrences(file, today: IncomeDay(2026, 12, 28), calendar: cal).first { $0.period == "2026-12" }!
        XCTAssertEqual(today.state, .due)
        XCTAssertFalse(today.askToday)
        let tomorrow = IncomePlanner.occurrences(file, today: IncomeDay(2026, 12, 29), calendar: cal).first { $0.period == "2026-12" }!
        XCTAssertTrue(tomorrow.askToday)

        file.records = [IncomeRecord(incomeId: s.id, period: "2026-12", status: .skipped)]
        let skipped = IncomePlanner.occurrences(file, today: IncomeDay(2027, 1, 5), calendar: cal).first { $0.period == "2026-12" }
        XCTAssertEqual(skipped?.state, .skipped)
    }

    func testNotificationsEachDayOfTheWindowAtNineWithoutAmounts() {
        let s = salary()
        let file = FinanceIncomeFile(incomes: [s])
        let bank = FinanceAccount(id: account, name: "Intesa", kind: .bank, openingDate: at(2026, 1, 1, 0, 0, cal))
        let list = IncomePlanner.notifications(file, accounts: [bank], now: at(2026, 12, 20, 10, 0, cal), calendar: cal, showAmounts: false)
            .filter { $0.period == "2026-12" }
        XCTAssertEqual(list.map { wall($0.at, cal) }, ["2026-12-28 09:00", "2026-12-29 09:00", "2026-12-30 09:00", "2026-12-31 09:00"])
        XCTAssertEqual(list.first?.title, "Did your salary arrive?")
        XCTAssertFalse(list.contains { $0.body.contains("2000") || $0.title.contains("2000") })
        XCTAssertTrue(list.allSatisfy { $0.id.hasPrefix(IncomePlanner.notificationPrefix) })

        let withAmounts = IncomePlanner.notifications(file, accounts: [bank], now: at(2026, 12, 20, 10, 0, cal), calendar: cal,
                                                      showAmounts: true)
        XCTAssertTrue(withAmounts.first { $0.period == "2026-12" }!.body.contains("2000.00 EUR"))
    }

    func testNotificationsSkipThePastSnoozedAndResolved() {
        let s = salary()
        var file = FinanceIncomeFile(incomes: [s])
        let now = at(2026, 12, 28, 10, 0, cal)                                         // today's 9:00 has passed
        var list = IncomePlanner.notifications(file, accounts: [], now: now, calendar: cal, showAmounts: false).filter { $0.period == "2026-12" }
        XCTAssertEqual(list.map { wall($0.at, cal) }, ["2026-12-29 09:00", "2026-12-30 09:00", "2026-12-31 09:00"])
        file.records = [IncomeRecord(incomeId: s.id, period: "2026-12", status: .snoozed, askAgainOn: IncomeDay(2026, 12, 30))]
        list = IncomePlanner.notifications(file, accounts: [], now: now, calendar: cal, showAmounts: false).filter { $0.period == "2026-12" }
        XCTAssertEqual(list.map { wall($0.at, cal) }, ["2026-12-30 09:00", "2026-12-31 09:00"])
        file.records = [IncomeRecord(incomeId: s.id, period: "2026-12", status: .received, transactionId: UUID())]
        XCTAssertTrue(IncomePlanner.notifications(file, accounts: [], now: now, calendar: cal, showAmounts: false)
            .filter { $0.period == "2026-12" }.isEmpty)
    }

    func testNotificationsKeepNineOClockAcrossDaylightSavingChanges() {
        var autumn = salary()
        autumn.schedule = .monthly(day: 23)
        autumn.startDay = IncomeDay(2026, 1, 1)
        let oct = IncomePlanner.notifications(FinanceIncomeFile(incomes: [autumn]), accounts: [], now: at(2026, 10, 1, 8, 0, cal),
                                              calendar: cal, showAmounts: false).filter { $0.period == "2026-10" }
        XCTAssertEqual(oct.map { wall($0.at, cal) }, ["2026-10-23 09:00", "2026-10-24 09:00", "2026-10-25 09:00", "2026-10-26 09:00"])
        if oct.count == 4 { XCTAssertEqual(oct[2].at.timeIntervalSince(oct[1].at), 25 * 3600) }   // clocks go back early on the 25th
        var spring = salary()
        spring.schedule = .monthly(day: 27)
        spring.startDay = IncomeDay(2026, 1, 1)
        let mar = IncomePlanner.notifications(FinanceIncomeFile(incomes: [spring]), accounts: [], now: at(2026, 3, 1, 8, 0, cal),
                                              calendar: cal, showAmounts: false).filter { $0.period == "2026-03" }
        XCTAssertEqual(mar.map { wall($0.at, cal) }, ["2026-03-27 09:00", "2026-03-28 09:00", "2026-03-29 09:00", "2026-03-30 09:00"])
    }

    func testNotificationCountIsCapped() {
        let many = (0..<10).map { i in
            ExpectedIncome(name: "Income \(i)", amount: 10, currency: "EUR", accountId: account, schedule: .monthly(day: 10),
                           windowDays: 10, startDay: IncomeDay(2026, 1, 1))
        }
        let list = IncomePlanner.notifications(FinanceIncomeFile(incomes: many), accounts: [], now: at(2026, 12, 1, 8, 0, cal),
                                               calendar: cal, showAmounts: false)
        XCTAssertEqual(list.count, IncomePlanner.maxNotifications)
        XCTAssertEqual(list.map(\.at), list.map(\.at).sorted())
    }

    func testTitleKeepsNamesThatAreNotCommonWords() {
        XCTAssertEqual(IncomePlanner.title("Salary"), "Did your salary arrive?")
        XCTAssertEqual(IncomePlanner.title("13th month"), "Did your 13th month arrive?")
        XCTAssertEqual(IncomePlanner.title("ACME bonus"), "Did your ACME bonus arrive?")
    }

    func testStillExpectedThisMonth() {
        let s = salary()
        var file = FinanceIncomeFile(incomes: [s])
        let december = FinanceMath.month(containing: at(2026, 12, 15, 12, 0, cal), calendar: cal)
        var left = IncomePlanner.stillExpected(file, in: december, today: IncomeDay(2026, 12, 15), calendar: cal, rates: nil)
        XCTAssertEqual(left.eur, 2000)
        XCTAssertEqual(left.names, ["Salary"])
        file.records = [IncomeRecord(incomeId: s.id, period: "2026-12", status: .received, transactionId: UUID())]
        left = IncomePlanner.stillExpected(file, in: december, today: IncomeDay(2026, 12, 15), calendar: cal, rates: nil)
        XCTAssertEqual(left.eur, 0)
    }
}

final class IncomeMatcherTests: XCTestCase {
    let cal = calendar()
    let account = UUID()
    lazy var salary = ExpectedIncome(name: "Salary", amount: 2000, currency: "EUR", accountId: account,
                                     schedule: .monthly(day: 27, shift: .after), payer: "ACME", startDay: IncomeDay(2026, 11, 1))

    func t(_ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, payee: String = "Bonifico ACME S.p.A.", source: FinanceSource = .csv,
           accountId: UUID? = nil) -> FinanceTransaction {
        FinanceTransaction(accountId: accountId ?? account, date: at(y, m, d, 8, 0, cal), amount: amount, payee: payee, source: source)
    }

    func testMatchesWithinAmountToleranceDateWindowAndPayer() {
        let expected = IncomeDay(2026, 12, 28)
        func ok(_ x: FinanceTransaction) -> Bool { IncomeMatcher.matches(x, salary, expected: expected, amount: 2000, calendar: cal) }
        XCTAssertTrue(ok(t(2000, 2026, 12, 28)))
        XCTAssertTrue(ok(t(Decimal(string: "2087.13")!, 2026, 12, 25)))            // +4.4 %, 3 days early
        XCTAssertFalse(ok(t(Decimal(string: "2087.13")!, 2026, 12, 24)))           // 4 days early
        XCTAssertTrue(ok(t(1901, 2026, 12, 31)))                                    // −4.95 %, last day of the window
        XCTAssertFalse(ok(t(1899, 2026, 12, 28)))                                   // −5.05 %
        XCTAssertFalse(ok(t(2000, 2027, 1, 1)))                                     // after the window
        XCTAssertFalse(ok(t(2000, 2026, 12, 28, payee: "Mum")))                     // someone else paid
        XCTAssertTrue(ok(t(2000, 2026, 12, 28, payee: "STIPENDIO", source: .ofx).with(notes: "acme spa dicembre")))  // memo
        XCTAssertFalse(ok(t(-2000, 2026, 12, 28)))                                  // money out
        XCTAssertFalse(ok(t(2000, 2026, 12, 28, source: .transfer)))                // moving money is not income
        XCTAssertFalse(ok(t(2000, 2026, 12, 28, accountId: UUID())))                // another account
        var anyPayer = salary
        anyPayer.payer = ""
        XCTAssertTrue(IncomeMatcher.matches(t(2000, 2026, 12, 28, payee: "Mum"), anyPayer, expected: expected, amount: 2000, calendar: cal))
    }

    func testPayerMatchIgnoresCaseAndAccents() {
        var s = salary
        s.payer = "Società Rossi"
        XCTAssertTrue(IncomeMatcher.matches(t(2000, 2026, 12, 28, payee: "BONIFICO DA SOCIETA ROSSI SRL"), s,
                                            expected: IncomeDay(2026, 12, 28), amount: 2000, calendar: cal))
    }
}

private extension FinanceTransaction {
    func with(notes: String) -> FinanceTransaction {
        var c = self
        c.notes = notes
        return c
    }
}

final class FinanceIncomeStoreTests: XCTestCase {
    var dir: URL!
    let cal = calendar()
    var clock: TestClock!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("finance-income-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(at(2026, 12, 9, 12, 0, cal))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func makeStore() -> FinanceStore { FinanceStore(directory: dir, now: clock.closure, calendar: cal) }

    func setUp(_ store: FinanceStore) async throws -> (FinanceAccount, ExpectedIncome) {
        let bank = try await store.addAccount(FinanceAccount(name: "Intesa", kind: .bank, openingBalance: 100,
                                                             openingDate: at(2026, 1, 1, 0, 0, cal)))
        let income = try await store.saveIncome(ExpectedIncome(name: " Salary ", amount: 2000, currency: "eur", accountId: bank.id,
                                                               schedule: .monthly(day: 27, shift: .after), payer: "ACME"))
        return (bank, income)
    }

    func row(_ amount: Decimal, _ m: Int, _ d: Int, id: String, payee: String = "ACME SPA STIPENDIO") -> FinanceImportRow {
        FinanceImportRow(date: at(2026, m, d, 0, 0, cal), amount: amount, payee: payee, category: nil, notes: "", currency: nil,
                         externalId: id)
    }

    func december(_ store: FinanceStore) async -> IncomeOccurrence? {
        let snap = await store.snapshot()
        return IncomePlanner.occurrences(snap.income, today: IncomeDay.of(clock.now, cal), calendar: cal).first { $0.period == "2026-12" }
    }

    func testDefinitionsAreValidatedNormalizedAndSavedInTheirOwnFile() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        XCTAssertEqual(income.name, "Salary")
        XCTAssertEqual(income.currency, "EUR")
        XCTAssertEqual(income.category, "Salary")
        XCTAssertEqual(income.startDay, IncomeDay(2026, 12, 9))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("income.json").path))
        let again = await makeStore().snapshot()
        XCTAssertEqual(again.income.incomes, [income])

        for bad in [ExpectedIncome(name: "", amount: 1, currency: "EUR", accountId: bank.id, schedule: .monthly(day: 1)),
                    ExpectedIncome(name: "X", amount: 0, currency: "EUR", accountId: bank.id, schedule: .monthly(day: 1)),
                    ExpectedIncome(name: "X", amount: 1, currency: "EUR", accountId: UUID(), schedule: .monthly(day: 1)),
                    ExpectedIncome(name: "X", amount: 1, currency: "EUR", accountId: bank.id, schedule: .monthly(day: 32)),
                    ExpectedIncome(name: "X", amount: 1, currency: "EUR", accountId: bank.id, schedule: .yearly(month: 13, day: 1))] {
            do {
                _ = try await store.saveIncome(bad)
                XCTFail("accepted \(bad)")
            } catch {}
        }
        var edited = income
        edited.amount = 2100
        _ = try await store.saveIncome(edited)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.income.incomes.map(\.amount), [2100])
        XCTAssertEqual(snap.income.incomes.first?.startDay, IncomeDay(2026, 12, 9))     // kept on edit
    }

    func testYesRecordsTheTransactionOnceOnly() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        clock.now = at(2026, 12, 28, 9, 5, cal)
        try await store.confirmIncome(income.id, period: "2026-12")
        try await store.confirmIncome(income.id, period: "2026-12")                    // a second tap: nothing more
        let snap = await store.snapshot()
        let incoming = snap.transactions.filter { $0.amount > 0 }
        XCTAssertEqual(incoming.count, 1)
        XCTAssertEqual(incoming.first?.amount, 2000)
        XCTAssertEqual(incoming.first?.accountId, bank.id)
        XCTAssertEqual(incoming.first?.category, "Salary")
        XCTAssertEqual(incoming.first?.payee, "ACME")
        XCTAssertEqual(incoming.first?.date, clock.now)
        let occurrence = await december(store)
        XCTAssertEqual(occurrence?.state, .received)
        XCTAssertEqual(occurrence?.record?.transactionId, incoming.first?.id)
        XCTAssertEqual(FinanceMath.balance(bank, snap.transactions, asOf: nil), 2100)
        let log = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(log.map(\.kind), [.received])
    }

    func testEditedAmountAndALateConfirmationKeepsTheExpectedDay() async throws {
        let store = makeStore()
        let (_, income) = try await setUp(store)
        clock.now = at(2027, 1, 4, 10, 0, cal)                                          // window ended Dec 31
        try await store.confirmIncome(income.id, period: "2026-12", amount: Decimal(string: "2012.50")!)
        let t = await store.snapshot().transactions.first { $0.amount > 0 }
        XCTAssertEqual(t?.amount, Decimal(string: "2012.50")!)
        XCTAssertEqual(wall(t?.date, cal), "2026-12-28 12:00")
    }

    func testNotYetAndDidntComeAndReopen() async throws {
        let store = makeStore()
        let (_, income) = try await setUp(store)
        clock.now = at(2026, 12, 28, 9, 5, cal)
        try await store.snoozeIncome(income.id, period: "2026-12")
        var o = await december(store)
        XCTAssertEqual(o?.state, .due)
        XCTAssertEqual(o?.askToday, false)
        XCTAssertEqual(o?.record?.askAgainOn, IncomeDay(2026, 12, 29))

        clock.now = at(2026, 12, 31, 9, 5, cal)
        try await store.snoozeIncome(income.id, period: "2026-12")                      // tomorrow is past the window
        clock.now = at(2027, 1, 1, 9, 0, cal)
        o = await december(store)
        XCTAssertEqual(o?.state, .overdue)

        try await store.skipIncome(income.id, period: "2026-12")
        o = await december(store)
        XCTAssertEqual(o?.state, .skipped)

        try await store.confirmIncome(income.id, period: "2026-12")
        try await store.reopenIncome(income.id, period: "2026-12")                      // undo: the recorded payment goes
        o = await december(store)
        XCTAssertEqual(o?.state, .overdue)
        let incoming = await store.snapshot().transactions.filter { $0.amount > 0 }
        XCTAssertTrue(incoming.isEmpty)
    }

    func testAnImportedSalaryMarksTheOccurrenceReceivedWithoutAPrompt() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        clock.now = at(2026, 12, 29, 8, 0, cal)
        let summary = try await store.importRows([row(Decimal(string: "1987.30")!, 12, 28, id: "a1"),
                                                  row(-40, 12, 28, id: "a2", payee: "ACME SPA")], into: bank.id, source: .csv)
        XCTAssertEqual(summary.added, 2)
        let o = await december(store)
        XCTAssertEqual(o?.state, .received)
        let snap = await store.snapshot()
        XCTAssertEqual(o?.record?.transactionId, snap.transactions.first { $0.amount > 0 }?.id)
        XCTAssertTrue(IncomePlanner.notifications(snap.income, accounts: snap.file.accounts, now: clock.now, calendar: cal,
                                                  showAmounts: false).filter { $0.period == "2026-12" }.isEmpty)
        // Confirming afterwards adds nothing.
        try await store.confirmIncome(income.id, period: "2026-12")
        let count = await store.snapshot().transactions.filter { $0.amount > 0 }.count
        XCTAssertEqual(count, 1)
    }

    func testAManualEntryMatchesToo() async throws {
        let store = makeStore()
        let (bank, _) = try await setUp(store)
        clock.now = at(2026, 12, 28, 18, 0, cal)
        _ = try await store.addTransaction(FinanceTransaction(accountId: bank.id, date: clock.now, amount: 2000, payee: "ACME",
                                                              category: "Salary"))
        let o = await december(store)
        XCTAssertEqual(o?.state, .received)
    }

    func testAnImportAfterYesReplacesThePromptPaymentSoNothingIsCountedTwice() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        clock.now = at(2026, 12, 28, 9, 5, cal)
        try await store.confirmIncome(income.id, period: "2026-12")
        clock.now = at(2027, 1, 2, 9, 0, cal)
        _ = try await store.importRows([row(Decimal(string: "1995.10")!, 12, 28, id: "b1")], into: bank.id, source: .ofx)
        let snap = await store.snapshot()
        let incoming = snap.transactions.filter { $0.amount > 0 }
        XCTAssertEqual(incoming.map(\.amount), [Decimal(string: "1995.10")!])           // the bank's line, not ours
        XCTAssertEqual(incoming.first?.source, .ofx)
        let o = IncomePlanner.occurrences(snap.income, today: IncomeDay(2027, 1, 2), calendar: cal).first { $0.period == "2026-12" }
        XCTAssertEqual(o?.state, .received)
        XCTAssertEqual(o?.record?.transactionId, incoming.first?.id)
        XCTAssertEqual(FinanceMath.balance(bank, snap.transactions, asOf: nil), Decimal(string: "2095.10")!)
        // Importing the same file again changes nothing.
        let again = try await store.importRows([row(Decimal(string: "1995.10")!, 12, 28, id: "b1")], into: bank.id, source: .ofx)
        XCTAssertEqual(again.duplicates, 1)
        let after = await store.snapshot().transactions.filter { $0.amount > 0 }.count
        XCTAssertEqual(after, 1)
    }

    func testAManualEntryAfterYesIsKeptAsSeparateIncome() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        clock.now = at(2026, 12, 28, 9, 5, cal)
        try await store.confirmIncome(income.id, period: "2026-12")
        _ = try await store.addTransaction(FinanceTransaction(accountId: bank.id, date: clock.now, amount: 2000, payee: "ACME"))
        let snap = await store.snapshot()
        XCTAssertEqual(snap.transactions.filter { $0.amount > 0 }.count, 2)             // typed on purpose: kept
        let linked = snap.income.records.compactMap(\.transactionId)
        XCTAssertEqual(linked.count, 1)
    }

    func testOneBankLineNeverSettlesTwoOccurrences() async throws {
        let store = makeStore()
        let (bank, salary) = try await setUp(store)
        // The 13th month is paid in December like the salary, same amount, same day.
        let thirteenth = try await store.saveIncome(ExpectedIncome(name: "13th month", amount: 2000, currency: "EUR", accountId: bank.id,
                                                                   schedule: .yearly(month: 12, day: 27, shift: .after), payer: "ACME"))
        clock.now = at(2026, 12, 29, 8, 0, cal)
        _ = try await store.importRows([row(2000, 12, 28, id: "c1")], into: bank.id, source: .csv)
        var snap = await store.snapshot()
        var received = IncomePlanner.occurrences(snap.income, today: IncomeDay(2026, 12, 29), calendar: cal).filter { $0.state == .received }
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.income.id, salary.id)                           // the earlier-defined one first
        _ = try await store.importRows([row(2000, 12, 28, id: "c2")], into: bank.id, source: .csv)
        snap = await store.snapshot()
        received = IncomePlanner.occurrences(snap.income, today: IncomeDay(2026, 12, 29), calendar: cal).filter { $0.state == .received }
        XCTAssertEqual(Set(received.map(\.income.id)), [salary.id, thirteenth.id])
        XCTAssertEqual(Set(received.compactMap(\.record?.transactionId)).count, 2)
    }

    func testDeletingTheLinkedTransactionReopensTheOccurrence() async throws {
        let store = makeStore()
        let (bank, _) = try await setUp(store)
        clock.now = at(2026, 12, 29, 8, 0, cal)
        _ = try await store.importRows([row(2000, 12, 28, id: "d1")], into: bank.id, source: .csv)
        let id = await store.snapshot().transactions.first { $0.amount > 0 }!.id
        try await store.deleteTransaction(id)
        let o = await december(store)
        XCTAssertEqual(o?.state, .due)
        XCTAssertNil(o?.record)
    }

    func testAnOldTransactionFoundWhenTheIncomeIsDefined() async throws {
        let store = makeStore()
        let bank = try await store.addAccount(FinanceAccount(name: "Intesa", kind: .bank, openingDate: at(2026, 1, 1, 0, 0, cal)))
        clock.now = at(2026, 12, 29, 8, 0, cal)
        _ = try await store.importRows([row(2000, 12, 28, id: "e1")], into: bank.id, source: .csv)
        _ = try await store.saveIncome(ExpectedIncome(name: "Salary", amount: 2000, currency: "EUR", accountId: bank.id,
                                                      schedule: .monthly(day: 27, shift: .after), payer: "acme"))
        let o = await december(store)
        XCTAssertEqual(o?.state, .received)
    }

    func testDeletingTheIncomeOrItsAccount() async throws {
        let store = makeStore()
        let (bank, income) = try await setUp(store)
        clock.now = at(2026, 12, 28, 9, 5, cal)
        try await store.confirmIncome(income.id, period: "2026-12")
        try await store.deleteIncome(income.id)
        var snap = await store.snapshot()
        XCTAssertTrue(snap.income.incomes.isEmpty)
        XCTAssertTrue(snap.income.records.isEmpty)
        XCTAssertEqual(snap.transactions.filter { $0.amount > 0 }.count, 1)             // money received stays
        _ = try await store.saveIncome(ExpectedIncome(name: "Salary", amount: 2000, currency: "EUR", accountId: bank.id,
                                                      schedule: .monthly(day: 27)))
        try await store.deleteAccount(bank.id)
        snap = await store.snapshot()
        XCTAssertTrue(snap.income.incomes.isEmpty)
    }

    func testAnotherCurrencyIsConvertedIntoTheAccount() async throws {
        let store = makeStore()
        let bank = try await store.addAccount(FinanceAccount(name: "Revolut", kind: .bank, currency: "GBP",
                                                             openingDate: at(2026, 1, 1, 0, 0, cal)))
        let income = try await store.saveIncome(ExpectedIncome(name: "Royalties", amount: 100, currency: "EUR", accountId: bank.id,
                                                               schedule: .monthly(day: 10)))
        clock.now = at(2026, 12, 10, 9, 0, cal)
        do {
            try await store.confirmIncome(income.id, period: "2026-12")
            XCTFail("no rate yet")
        } catch {}
        try await store.setRates(FinanceRates(day: "2026-12-10", perEUR: ["GBP": Decimal(string: "0.85")!], fetchedAt: clock.now))
        try await store.confirmIncome(income.id, period: "2026-12")
        let t = await store.snapshot().transactions.first { $0.amount > 0 }
        XCTAssertEqual(t?.amount, 85)
        XCTAssertTrue(t?.notes.contains("100.00 EUR") ?? false)
    }

    func testSettingsDefaultToNoAmountsInNotifications() async throws {
        let store = makeStore()
        var snap = await store.snapshot()
        XCTAssertFalse(snap.file.settings.incomeAmountsInNotifications)
        try await store.updateSettings { $0.incomeAmountsInNotifications = true }
        snap = await makeStore().snapshot()
        XCTAssertTrue(snap.file.settings.incomeAmountsInNotifications)
        let old = try JSONFileStore.makeDecoder().decode(FinanceSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(old.incomeAmountsInNotifications)
    }
}
