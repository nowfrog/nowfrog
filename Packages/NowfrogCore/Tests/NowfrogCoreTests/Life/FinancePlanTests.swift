import XCTest
@testable import NowfrogCore

// Investment plans (monthly ETF purchases). Calendar facts (2026): Jan 15 Thursday, Feb 15 and Mar 15 Sundays,
// Apr 15 Wednesday, May 15 Friday, Jun 15 Monday, Aug 1 Saturday, Nov 1 Sunday, Dec 1 Tuesday.
final class InvestmentPlanEngineTests: XCTestCase {
    let cal = calendar()
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    let buddy = FinanceAccount(name: "Buddy", kind: .bank, openingBalance: 5000, openingDate: Date(timeIntervalSince1970: 0))
    let broker = FinanceAccount(name: "Scalable", kind: .investment, openingDate: Date(timeIntervalSince1970: 0))

    func holding(units: Decimal = 0, price: Decimal? = nil, cost: Decimal? = nil, currency: String = "EUR") -> FinanceHolding {
        FinanceHolding(accountId: broker.id, name: "Vanguard FTSE All-World", ticker: "VWCE.DE", isin: "IE00BK5BQT80",
                       units: units, price: price, currency: currency, priceAt: nil, costBasis: cost)
    }

    func plan(_ h: FinanceHolding, day: Int = 15, start: IncomeDay = IncomeDay(2026, 1, 1), fee: Decimal = 0) -> InvestmentPlan {
        InvestmentPlan(holdingId: h.id, amount: 100, day: day, fromAccountId: buddy.id, fee: fee, startDay: start)
    }

    func history(_ closes: [String: String], currency: String = "EUR") -> FinancePriceHistory {
        FinancePriceHistory(symbol: "VWCE.DE", currency: currency,
                            closes: Dictionary(uniqueKeysWithValues: closes.map { (IncomeDay(key: $0.key)!, Decimal(string: $0.value)!) }))
    }

    func testScheduleMovesWeekendsToTheNextBusinessDay() {
        let h = holding()
        let p = plan(h, day: 1, start: IncomeDay(2026, 7, 20))
        XCTAssertEqual(InvestmentPlanEngine.due(p, today: IncomeDay(2026, 8, 2), calendar: cal), [])        // Aug 1 is a Saturday
        let due = InvestmentPlanEngine.due(p, today: IncomeDay(2026, 8, 3), calendar: cal)
        XCTAssertEqual(due.map(\.day.key), ["2026-08-03"])
        XCTAssertEqual(due.map(\.period), ["2026-08"])
        XCTAssertEqual(InvestmentPlanEngine.next(p, today: IncomeDay(2026, 10, 20), calendar: cal)?.key, "2026-11-02")
        XCTAssertEqual(InvestmentPlanEngine.next(p, today: IncomeDay(2026, 12, 1), calendar: cal)?.key, "2026-12-01")
        var paused = p
        paused.active = false
        XCTAssertNil(InvestmentPlanEngine.next(paused, today: IncomeDay(2026, 12, 1), calendar: cal))
        XCTAssertEqual(InvestmentPlanEngine.due(paused, today: IncomeDay(2026, 12, 1), calendar: cal), [])
    }

    func testNothingBeforeTheStartDay() {
        let p = plan(holding(), day: 15, start: IncomeDay(2026, 3, 20))
        XCTAssertEqual(InvestmentPlanEngine.due(p, today: IncomeDay(2026, 4, 14), calendar: cal), [])
        XCTAssertEqual(InvestmentPlanEngine.due(p, today: IncomeDay(2026, 4, 15), calendar: cal).map(\.day.key), ["2026-04-15"])
    }

    func testCatchUpAfterMonthsUsesEachDaysClose() {
        let h = holding(units: 0, price: d("130"), cost: nil)
        let p = plan(h)
        let closes = history(["2026-01-15": "100", "2026-02-16": "125", "2026-03-16": "80", "2026-04-15": "100",
                              "2026-05-15": "100", "2026-06-15": "50"])
        let r = InvestmentPlanEngine.run(FinancePlansFile(plans: [p]), holdings: [h], accounts: [buddy, broker], rates: nil,
                                         histories: [h.id: closes], today: IncomeDay(2026, 6, 20), now: at(2026, 6, 20), calendar: cal)
        let ex = r.plans.plans[0].executions
        XCTAssertEqual(ex.map(\.day.key), ["2026-01-15", "2026-02-16", "2026-03-16", "2026-04-15", "2026-05-15", "2026-06-15"])
        XCTAssertEqual(ex.map(\.units), [1, d("0.8"), d("1.25"), 1, 1, 2])
        XCTAssertTrue(ex.allSatisfy { $0.estimated && $0.priceSource == .close })
        XCTAssertEqual(r.holdings[0].units, d("7.05"))
        XCTAssertEqual(r.holdings[0].costBasis, 600)                         // no basis and no units before: starts at 0
        XCTAssertEqual(r.transactions.count, 18)                              // out, in, buy for each month
        XCTAssertEqual(r.pending, 0)
    }

    func testRunningAgainChangesNothing() {
        let h = holding(units: 2, price: d("100"), cost: 200)
        let p = plan(h, start: IncomeDay(2026, 5, 1))
        let first = InvestmentPlanEngine.run(FinancePlansFile(plans: [p]), holdings: [h], accounts: [buddy, broker], rates: nil,
                                             histories: [:], today: IncomeDay(2026, 6, 20), now: at(2026, 6, 20), calendar: cal)
        XCTAssertEqual(first.recorded.count, 2)
        let again = InvestmentPlanEngine.run(first.plans, holdings: first.holdings, accounts: [buddy, broker], rates: nil,
                                             histories: [:], today: IncomeDay(2026, 6, 21), now: at(2026, 6, 21), calendar: cal)
        XCTAssertFalse(again.changed)
        XCTAssertTrue(again.transactions.isEmpty)
        XCTAssertEqual(again.plans, first.plans)
        XCTAssertEqual(again.holdings, first.holdings)
        // Moving the day after this month's execution doesn't buy the month twice.
        var moved = first.plans
        moved.plans[0].day = 25
        let afterMove = InvestmentPlanEngine.run(moved, holdings: first.holdings, accounts: [buddy, broker], rates: nil,
                                                 histories: [:], today: IncomeDay(2026, 6, 26), now: at(2026, 6, 26), calendar: cal)
        XCTAssertTrue(afterMove.recorded.isEmpty)
    }

    func testWithoutAnyPriceTheMoneyMovesAndTheUnitsWait() {
        let h = holding(units: 0, price: nil, cost: 0)
        let p = plan(h, start: IncomeDay(2026, 6, 1))
        let r = InvestmentPlanEngine.run(FinancePlansFile(plans: [p]), holdings: [h], accounts: [buddy, broker], rates: nil,
                                         histories: [:], today: IncomeDay(2026, 6, 15), now: at(2026, 6, 15), calendar: cal)
        XCTAssertEqual(r.recorded.count, 1)
        XCTAssertEqual(r.pending, 1)
        XCTAssertTrue(r.plans.plans[0].executions[0].pending)
        XCTAssertEqual(r.holdings[0].units, 0)
        XCTAssertEqual(r.holdings[0].costBasis, 100)
        XCTAssertEqual(r.transactions.count, 3)

        let later = InvestmentPlanEngine.run(r.plans, holdings: r.holdings, accounts: [buddy, broker], rates: nil,
                                             histories: [h.id: history(["2026-06-15": "125"])], today: IncomeDay(2026, 6, 17),
                                             now: at(2026, 6, 17), calendar: cal)
        XCTAssertEqual(later.pending, 0)
        XCTAssertEqual(later.priced.count, 1)
        XCTAssertEqual(later.holdings[0].units, d("0.8"))
        XCTAssertTrue(later.transactions.isEmpty)
        XCTAssertEqual(later.holdings[0].costBasis, 100)                      // not counted twice
    }

    func testLatestPriceIsAnEstimateRefinedByTheClose() {
        let h = holding(units: 10, price: d("200"), cost: 2000)
        let p = plan(h, start: IncomeDay(2026, 6, 1), fee: 1)
        // On the day itself only the latest price is known.
        let r = InvestmentPlanEngine.run(FinanceplansOf(p), holdings: [h], accounts: [buddy, broker], rates: nil,
                                         histories: [:], today: IncomeDay(2026, 6, 15), now: at(2026, 6, 15, 9), calendar: cal)
        var e = r.plans.plans[0].executions[0]
        XCTAssertEqual(e.priceSource, .latest)
        XCTAssertEqual(e.invested, 99)
        XCTAssertEqual(e.units, d("0.495"))
        XCTAssertEqual(r.holdings[0].units, d("10.495"))
        XCTAssertEqual(r.holdings[0].costBasis, 2100)                         // the fee is part of the cost
        // Two days later the day's close is known: the units follow it.
        let later = InvestmentPlanEngine.run(r.plans, holdings: r.holdings, accounts: [buddy, broker], rates: nil,
                                             histories: [h.id: history(["2026-06-15": "198", "2026-06-16": "201"])],
                                             today: IncomeDay(2026, 6, 17), now: at(2026, 6, 17), calendar: cal)
        e = later.plans.plans[0].executions[0]
        XCTAssertEqual(e.priceSource, .close)
        XCTAssertEqual(e.price, 198)
        XCTAssertEqual(e.units, d("0.5"))
        XCTAssertEqual(later.holdings[0].units, d("10.5"))
    }

    func testMarketHolidayTakesTheNextTradingDaysClose() {
        let h = holding(units: 0, price: d("999"), cost: 0)
        let p = plan(h, start: IncomeDay(2026, 12, 20), fee: 0)
        // Dec 25 (Friday) is closed: the next close is Monday Dec 28.
        var q = p
        q.day = 25
        let r = InvestmentPlanEngine.run(FinanceplansOf(q), holdings: [h], accounts: [buddy, broker], rates: nil,
                                         histories: [h.id: history(["2026-12-24": "90", "2026-12-28": "100"])],
                                         today: IncomeDay(2026, 12, 29), now: at(2026, 12, 29), calendar: cal)
        XCTAssertEqual(r.plans.plans[0].executions[0].day.key, "2026-12-25")
        XCTAssertEqual(r.plans.plans[0].executions[0].price, 100)
        XCTAssertEqual(r.plans.plans[0].executions[0].priceSource, .close)
    }

    func testOtherCurrenciesConvertWithTheDaysRates() {
        let h = holding(units: 0, price: d("50"), cost: 0, currency: "USD")
        let p = plan(h, start: IncomeDay(2026, 6, 1))
        let rates = FinanceRates(day: "2026-06-15", perEUR: ["USD": d("1.25")], fetchedAt: at(2026, 6, 15))
        let none = InvestmentPlanEngine.run(FinanceplansOf(p), holdings: [h], accounts: [buddy, broker], rates: nil, histories: [:],
                                            today: IncomeDay(2026, 6, 15), now: at(2026, 6, 15), calendar: cal)
        XCTAssertTrue(none.recorded.isEmpty)                                   // waits for rates, records nothing
        let r = InvestmentPlanEngine.run(FinanceplansOf(p), holdings: [h], accounts: [buddy, broker], rates: rates, histories: [:],
                                         today: IncomeDay(2026, 6, 15), now: at(2026, 6, 15), calendar: cal)
        XCTAssertEqual(r.plans.plans[0].executions[0].invested, 125)
        XCTAssertEqual(r.holdings[0].units, d("2.5"))
        XCTAssertEqual(r.holdings[0].costBasis, 125)
        XCTAssertEqual(r.transactions.first { $0.accountId == buddy.id }?.amount, -100)
    }

    func testCostBasisUnknownStaysUnknown() {
        let h = holding(units: 3, price: d("100"), cost: nil)
        let r = InvestmentPlanEngine.run(FinanceplansOf(plan(h, start: IncomeDay(2026, 6, 1))), holdings: [h],
                                         accounts: [buddy, broker], rates: nil, histories: [:], today: IncomeDay(2026, 6, 15),
                                         now: at(2026, 6, 15), calendar: cal)
        XCTAssertNil(r.holdings[0].costBasis)
        XCTAssertEqual(r.holdings[0].units, 4)
    }

    func testPayingFromTheBrokerAccountItselfIsOneLeg() {
        let h = holding(units: 0, price: d("100"), cost: 0)
        var p = plan(h, start: IncomeDay(2026, 6, 1))
        p.fromAccountId = broker.id
        let r = InvestmentPlanEngine.run(FinanceplansOf(p), holdings: [h], accounts: [buddy, broker], rates: nil, histories: [:],
                                         today: IncomeDay(2026, 6, 15), now: at(2026, 6, 15), calendar: cal)
        XCTAssertEqual(r.transactions.map(\.amount), [-100])
        XCTAssertEqual(r.transactions.first?.accountId, broker.id)
    }

    func testTodayLineHidesAmountsUnlessAllowed() {
        let h = holding()
        let e = PlanExecution(period: "2026-12", day: IncomeDay(2026, 12, 1), amount: 100, fee: 0, invested: 100, cost: 100,
                              units: d("0.8312"), price: d("120.31"), priceSource: .close, recordedAt: at(2026, 12, 1))
        XCTAssertEqual(InvestmentPlanEngine.todayLine(e, holding: h, from: buddy, showAmounts: false), "Investment plan executed: VWCE")
        XCTAssertEqual(InvestmentPlanEngine.todayLine(e, holding: h, from: buddy, showAmounts: true),
                       "Investment plan: +0.8312 VWCE, €100 from Buddy")
        var pending = e
        pending.units = nil
        XCTAssertEqual(InvestmentPlanEngine.todayLine(pending, holding: h, from: buddy, showAmounts: true),
                       "Investment plan: VWCE (price pending), €100 from Buddy")
    }

    func testMonthlyTotalPerAccount() {
        let h = holding()
        let other = FinanceHolding(accountId: broker.id, name: "S&P 500", ticker: "SXR8.DE", isin: "", units: 0, price: nil,
                                   currency: "EUR", priceAt: nil)
        var paused = InvestmentPlan(holdingId: other.id, amount: 50, day: 1, fromAccountId: buddy.id, startDay: IncomeDay(2026, 1, 1))
        let file = FinancePlansFile(plans: [plan(h), paused])
        XCTAssertEqual(InvestmentPlanEngine.monthlyTotal(file, holdings: [h, other], accounts: [buddy, broker], account: buddy.id),
                       ["EUR": 150])
        paused.active = false
        let file2 = FinancePlansFile(plans: [plan(h), paused])
        XCTAssertEqual(InvestmentPlanEngine.monthlyTotal(file2, holdings: [h, other], accounts: [buddy, broker], account: broker.id),
                       ["EUR": 100])
    }

    func testDecodingOldAndMinimalFiles() throws {
        let decoder = JSONFileStore.makeDecoder()
        XCTAssertEqual(try decoder.decode(FinancePlansFile.self, from: Data("{}".utf8)), FinancePlansFile())
        let settings = try decoder.decode(FinanceSettings.self, from: Data(#"{"assistantAmounts":true}"#.utf8))
        XCTAssertFalse(settings.amountsInToday)
        let minimal = """
        {"plans":[{"id":"\(UUID().uuidString)","holdingId":"\(UUID().uuidString)","fromAccountId":"\(UUID().uuidString)",
        "amount":100,"executions":[{"day":"2026-12-01","amount":100}]}]}
        """
        let file = try decoder.decode(FinancePlansFile.self, from: Data(minimal.utf8))
        XCTAssertEqual(file.plans[0].schedule, InvestmentPlan.schedule(day: 1))
        XCTAssertTrue(file.plans[0].active)
        XCTAssertEqual(file.plans[0].executions[0].period, "2026-12")
        XCTAssertTrue(file.plans[0].executions[0].pending)
        XCTAssertTrue(file.plans[0].executions[0].estimated)
        let p = plan(holding())
        let data = try JSONFileStore.makeEncoder().encode(FinancePlansFile(plans: [p]))
        XCTAssertEqual(try decoder.decode(FinancePlansFile.self, from: data).plans, [p])
    }

    func testYahooHistoryReadsClosesByExchangeDay() throws {
        let json = """
        {"chart":{"result":[{"meta":{"currency":"EUR","symbol":"VWCE.DE","gmtoffset":3600},
        "timestamp":[1765785600,1765872000,1765958400],
        "indicators":{"quote":[{"close":[140.5,null,141.25]}]}}],"error":null}}
        """
        let h = try XCTUnwrap(FinanceParse.yahooHistory(Data(json.utf8)))
        XCTAssertEqual(h.currency, "EUR")
        XCTAssertEqual(h.closes.count, 2)
        XCTAssertEqual(h.closes[IncomeDay(2025, 12, 15)], d("140.5"))
        XCTAssertEqual(h.closes[IncomeDay(2025, 12, 17)], d("141.25"))
        let url = FinanceParse.yahooHistoryURL("VWCE.DE", from: Date(timeIntervalSince1970: 1_000_000), to: Date(timeIntervalSince1970: 2_000_000))
        XCTAssertEqual(url?.absoluteString,
                       "https://query1.finance.yahoo.com/v8/finance/chart/VWCE.DE?period1=654400&period2=2086400&interval=1d")
    }

    private func FinanceplansOf(_ p: InvestmentPlan) -> FinancePlansFile { FinancePlansFile(plans: [p]) }
}

/// The plans through the store: files, transactions, corrections and bank statements.
final class FinancePlanStoreTests: XCTestCase {
    var dir: URL!
    let cal = calendar()
    var clock: TestClock!
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("plans-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(at(2026, 4, 20, 12, 0, cal))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func makeStore() -> FinanceStore { FinanceStore(directory: dir, now: clock.closure, calendar: cal) }

    struct Setup {
        let buddy: FinanceAccount
        let broker: FinanceAccount
        let holding: FinanceHolding
        let plan: InvestmentPlan
    }

    func setUp(_ store: FinanceStore, start: IncomeDay = IncomeDay(2026, 1, 1)) async throws -> Setup {
        let buddy = try await store.addAccount(FinanceAccount(name: "Buddy", kind: .bank, openingBalance: 1000,
                                                              openingDate: at(2025, 12, 1, 0, 0, cal)))
        let broker = try await store.addAccount(FinanceAccount(name: "Scalable", kind: .investment, openingDate: at(2025, 12, 1, 0, 0, cal)))
        let h = try await store.addHolding(FinanceHolding(accountId: broker.id, name: "All-World", ticker: "VWCE.DE", isin: "",
                                                          units: 0, price: 100, currency: "EUR", priceAt: at(2026, 4, 20), costBasis: 0))
        let p = try await store.savePlan(InvestmentPlan(holdingId: h.id, amount: 100, day: 15, fromAccountId: buddy.id, startDay: start))
        return Setup(buddy: buddy, broker: broker, holding: h, plan: p)
    }

    func testCatchUpRecordsTransfersThatAreNotSpending() async throws {
        let store = makeStore()
        let s = try await setUp(store)
        let r = try await store.runInvestmentPlans()
        XCTAssertEqual(r.recorded.map(\.day.key), ["2026-01-15", "2026-02-16", "2026-03-16", "2026-04-15"])
        let snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, 4)
        XCTAssertEqual(snap.file.holdings[0].costBasis, 400)
        let buddy = try XCTUnwrap(snap.account(s.buddy.id))
        let broker = try XCTUnwrap(snap.account(s.broker.id))
        XCTAssertEqual(FinanceMath.balance(buddy, snap.transactions, asOf: nil), 600)
        XCTAssertEqual(FinanceMath.balance(broker, snap.transactions, asOf: nil), 0)       // the cash became units
        XCTAssertTrue(snap.transactions.allSatisfy { $0.source == .transfer && $0.category == "Investment" })
        let year = DateInterval(start: at(2026, 1, 1, 0, 0, cal), end: at(2027, 1, 1, 0, 0, cal))
        let summary = FinanceMath.summary(snap.transactions, accounts: snap.file.accounts, in: year, rates: nil)
        XCTAssertEqual(summary.spent, 0)
        XCTAssertEqual(summary.income, 0)
        let nw = FinanceMath.netWorth(accounts: snap.file.accounts, transactions: snap.transactions, holdings: snap.file.holdings,
                                      rates: nil, inventory: nil, asOf: nil)
        XCTAssertEqual(nw.total, 1000)                                                    // 600 cash + 4 × 100
        XCTAssertTrue((try ActivityLog(directory: dir).read().events).isEmpty)           // not logged as spending

        // Saved in plans.json, read back by a new store; running again adds nothing.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("plans.json").path))
        let again = makeStore()
        let r2 = try await again.runInvestmentPlans()
        XCTAssertFalse(r2.changed)
        let snap2 = await again.snapshot()
        XCTAssertEqual(snap2.transactions.count, 12)
        XCTAssertEqual(snap2.plans.plans[0].executions.count, 4)

        // Next month, one more.
        clock.now = at(2026, 5, 15, 9, 0, cal)
        let r3 = try await again.runInvestmentPlans()
        XCTAssertEqual(r3.recorded.map(\.period), ["2026-05"])
    }

    func testPendingWithoutPriceThenPricedByHistory() async throws {
        let store = makeStore()
        let buddy = try await store.addAccount(FinanceAccount(name: "Buddy", kind: .bank, openingDate: at(2025, 12, 1, 0, 0, cal)))
        let broker = try await store.addAccount(FinanceAccount(name: "Scalable", kind: .investment, openingDate: at(2025, 12, 1, 0, 0, cal)))
        let h = try await store.addHolding(FinanceHolding(accountId: broker.id, name: "All-World", ticker: "VWCE.DE", isin: "",
                                                          units: 0, price: nil, currency: "EUR", priceAt: nil))
        _ = try await store.savePlan(InvestmentPlan(holdingId: h.id, amount: 100, day: 15, fromAccountId: buddy.id,
                                                    startDay: IncomeDay(2026, 4, 1)))
        let needs = await store.planPriceNeeds()
        XCTAssertEqual(needs.map(\.from.key), ["2026-04-15"])
        let r = try await store.runInvestmentPlans()
        XCTAssertEqual(r.pending, 1)
        var snap = await store.snapshot()
        XCTAssertEqual(snap.transactions.count, 3)
        XCTAssertEqual(snap.file.holdings[0].units, 0)
        let stillNeeded = await store.planPriceNeeds()
        XCTAssertEqual(stillNeeded.map(\.from.key), ["2026-04-15"])

        let closes = FinancePriceHistory(symbol: "VWCE.DE", currency: "EUR", closes: [IncomeDay(2026, 4, 15): 80])
        try await store.runInvestmentPlans(histories: [h.id: closes])
        snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, d("1.25"))
        XCTAssertEqual(snap.transactions.count, 3)
        let none = await store.planPriceNeeds()
        XCTAssertTrue(none.isEmpty)
    }

    func testCorrectionsFromTheBroker() async throws {
        let store = makeStore()
        let s = try await setUp(store, start: IncomeDay(2026, 3, 1))
        try await store.runInvestmentPlans()
        var snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, 2)
        let march = snap.plans.plans[0].executions[0]
        XCTAssertTrue(march.estimated)

        // The confirmation says 0.98 units at 101.02.
        try await store.confirmExecution(plan: s.plan.id, execution: march.id, units: d("0.98"), price: d("101.02"))
        snap = await store.snapshot()
        let confirmed = snap.plans.plans[0].executions[0]
        XCTAssertFalse(confirmed.estimated)
        XCTAssertEqual(confirmed.priceSource, .manual)
        XCTAssertEqual(confirmed.units, d("0.98"))
        XCTAssertEqual(snap.file.holdings[0].units, d("1.98"))
        XCTAssertEqual(snap.file.holdings[0].costBasis, 200)                              // the cost is what was debited

        // A confirmed execution is never re-priced.
        let closes = FinancePriceHistory(symbol: "VWCE.DE", currency: "EUR", closes: [IncomeDay(2026, 3, 16): 90, IncomeDay(2026, 4, 15): 125])
        try await store.runInvestmentPlans(histories: [s.holding.id: closes])
        snap = await store.snapshot()
        XCTAssertEqual(snap.plans.plans[0].executions[0].units, d("0.98"))
        XCTAssertEqual(snap.plans.plans[0].executions[1].units, d("0.8"))                 // April refined with its close
        XCTAssertEqual(snap.file.holdings[0].units, d("1.78"))

        // "Set units to match broker": total fixed, cost basis untouched, recorded as an adjustment.
        try await store.setUnits(ofHolding: s.holding.id, to: d("1.7765"), on: at(2026, 4, 20, 12, 0, cal))
        snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, d("1.7765"))
        XCTAssertEqual(snap.file.holdings[0].costBasis, 200)
        XCTAssertEqual(snap.plans.adjustments.map(\.delta), [d("-0.0035")])
        // Confirming an execution the match already covers updates its line, not the total.
        try await store.confirmExecution(plan: s.plan.id, execution: snap.plans.plans[0].executions[1].id, units: d("0.7965"), price: nil)
        snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, d("1.7765"))
        XCTAssertEqual(snap.plans.plans[0].executions[1].price, d("125.5493"))
    }

    func testBankStatementLineConfirmsTheDebitInsteadOfAddingIt() async throws {
        let store = makeStore()
        let s = try await setUp(store, start: IncomeDay(2026, 4, 1))
        try await store.runInvestmentPlans()
        let rows = [FinanceImportRow(date: at(2026, 4, 16, 0, 0, cal), amount: -100, payee: "Scalable Capital", category: nil, notes: "",
                                     currency: nil, externalId: "r1"),
                    FinanceImportRow(date: at(2026, 4, 16, 0, 0, cal), amount: -100, payee: "Landlord", category: nil, notes: "",
                                     currency: nil, externalId: "r2")]
        let summary = try await store.importRows(rows, into: s.buddy.id, source: .csv)
        XCTAssertEqual(summary.matched, 1)
        XCTAssertEqual(summary.added, 1)
        let snap = await store.snapshot()
        let debit = try XCTUnwrap(snap.transactions.first { $0.accountId == s.buddy.id && $0.source == .transfer })
        XCTAssertEqual(debit.bankMatch?.payee, "Scalable Capital")
        let buddy = try XCTUnwrap(snap.account(s.buddy.id))
        XCTAssertEqual(FinanceMath.balance(buddy, snap.transactions, asOf: nil), 800)
    }

    func testValidationOnePlanPerHoldingAndCleanup() async throws {
        let store = makeStore()
        let s = try await setUp(store)
        do {
            _ = try await store.savePlan(InvestmentPlan(holdingId: s.holding.id, amount: 50, day: 1, fromAccountId: s.buddy.id,
                                                        startDay: IncomeDay(2026, 1, 1)))
            XCTFail("second plan")
        } catch {}
        for bad in [InvestmentPlan(holdingId: s.holding.id, amount: 0, day: 1, fromAccountId: s.buddy.id, startDay: IncomeDay(2026, 1, 1)),
                    InvestmentPlan(holdingId: s.holding.id, amount: 10, day: 29, fromAccountId: s.buddy.id, startDay: IncomeDay(2026, 1, 1)),
                    InvestmentPlan(holdingId: s.holding.id, amount: 10, day: 1, fromAccountId: s.buddy.id, fee: 10, startDay: IncomeDay(2026, 1, 1)),
                    InvestmentPlan(holdingId: s.holding.id, amount: 10, day: 1, fromAccountId: UUID(), startDay: IncomeDay(2026, 1, 1))] {
            var p = bad
            p.id = s.plan.id
            do {
                _ = try await store.savePlan(p)
                XCTFail("accepted \(p)")
            } catch {}
        }
        // Editing keeps the executions.
        try await store.runInvestmentPlans()
        var edited = s.plan
        edited.amount = 150
        edited.executions = []
        let saved = try await store.savePlan(edited)
        XCTAssertEqual(saved.executions.count, 4)
        XCTAssertEqual(saved.amount, 150)

        try await store.deleteHolding(s.holding.id)
        let snap = await store.snapshot()
        XCTAssertTrue(snap.plans.plans.isEmpty)
        XCTAssertEqual(snap.transactions.count, 12)                                       // the money moved stays
    }

    func testEditingAnExecutionMovesUnitsCostAndTheDebit() async throws {
        let store = makeStore()
        let s = try await setUp(store, start: IncomeDay(2026, 4, 1))
        try await store.runInvestmentPlans()
        var snap = await store.snapshot()
        let e = snap.plans.plans[0].executions[0]
        // The broker took 101.50 and bought 1.012345 units.
        try await store.editExecution(plan: s.plan.id, execution: e.id, units: d("1.0123456"), price: d("100.27"), amount: d("101.50"))
        snap = await store.snapshot()
        let x = snap.plans.plans[0].executions[0]
        XCTAssertEqual(x.units, d("1.012346"))                                            // six decimals
        XCTAssertEqual(x.amount, d("101.5"))
        XCTAssertEqual(x.cost, d("101.5"))
        XCTAssertFalse(x.estimated)
        XCTAssertEqual(snap.file.holdings[0].units, d("1.012346"))
        XCTAssertEqual(snap.file.holdings[0].costBasis, d("101.5"))
        let legs = snap.transactions.filter { $0.transferId == e.transferId }
        XCTAssertEqual(legs.count, 3)
        XCTAssertEqual(legs.first { $0.accountId == s.buddy.id }?.amount, d("-101.5"))
        let broker = try XCTUnwrap(snap.account(s.broker.id))
        XCTAssertEqual(FinanceMath.balance(broker, snap.transactions, asOf: nil), 0)
        let buddy = try XCTUnwrap(snap.account(s.buddy.id))
        XCTAssertEqual(FinanceMath.balance(buddy, snap.transactions, asOf: nil), d("898.5"))
    }

    func testDeletingAnExecutionRevertsItAndItsMonthStaysDone() async throws {
        let store = makeStore()
        let s = try await setUp(store, start: IncomeDay(2026, 3, 1))
        try await store.runInvestmentPlans()
        var snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings[0].units, 2)
        let march = snap.plans.plans[0].executions[0]
        try await store.deleteExecution(plan: s.plan.id, execution: march.id)
        snap = await store.snapshot()
        XCTAssertEqual(snap.plans.plans[0].executions.map(\.period), ["2026-04"])
        XCTAssertEqual(snap.plans.plans[0].skipped, ["2026-03"])
        XCTAssertEqual(snap.file.holdings[0].units, 1)
        XCTAssertEqual(snap.file.holdings[0].costBasis, 100)
        XCTAssertEqual(snap.transactions.count, 3)
        let buddy = try XCTUnwrap(snap.account(s.buddy.id))
        XCTAssertEqual(FinanceMath.balance(buddy, snap.transactions, asOf: nil), 900)
        let r = try await store.runInvestmentPlans()
        XCTAssertTrue(r.recorded.isEmpty)                                                 // not bought again
    }

    func testPauseAndResumeSkipThePausedMonths() async throws {
        let store = makeStore()
        let s = try await setUp(store, start: IncomeDay(2026, 4, 1))
        try await store.runInvestmentPlans()
        try await store.setPlanActive(s.plan.id, false)
        var snap = await store.snapshot()
        XCTAssertNil(InvestmentPlanEngine.next(snap.plans.plans[0], today: IncomeDay(2026, 4, 20), calendar: cal))
        clock.now = at(2026, 7, 1, 12, 0, cal)
        let whilePaused = try await store.runInvestmentPlans()
        XCTAssertTrue(whilePaused.recorded.isEmpty)
        try await store.setPlanActive(s.plan.id, true)
        snap = await store.snapshot()
        XCTAssertEqual(snap.plans.plans[0].startDay, IncomeDay(2026, 7, 1))
        XCTAssertEqual(InvestmentPlanEngine.next(snap.plans.plans[0], today: IncomeDay(2026, 7, 1), calendar: cal)?.key, "2026-07-15")
        let resumed = try await store.runInvestmentPlans()
        XCTAssertTrue(resumed.recorded.isEmpty)                                           // May and June are not bought
        clock.now = at(2026, 7, 15, 12, 0, cal)
        let july = try await store.runInvestmentPlans()
        XCTAssertEqual(july.recorded.map(\.period), ["2026-07"])
    }

    func testSeveralPlansFromOneAccountOnDifferentDays() async throws {
        let store = makeStore()
        clock.now = at(2026, 5, 20, 12, 0, cal)
        let buddy = try await store.addAccount(FinanceAccount(name: "Checking", kind: .bank, openingBalance: 500,
                                                              openingDate: at(2026, 1, 1, 0, 0, cal)))
        let broker = try await store.addAccount(FinanceAccount(name: "Broker", kind: .investment, openingDate: at(2026, 1, 1, 0, 0, cal)))
        let world = try await store.addHolding(FinanceHolding(accountId: broker.id, name: "World", ticker: "WRLD.DE", isin: "",
                                                              units: d("3.5"), price: d("37.123"), currency: "EUR", priceAt: nil, costBasis: 120))
        let em = try await store.addHolding(FinanceHolding(accountId: broker.id, name: "Emerging", ticker: "EMRG.DE", isin: "",
                                                           units: 0, price: d("6.789"), currency: "EUR", priceAt: nil))
        _ = try await store.savePlan(InvestmentPlan(holdingId: world.id, amount: 100, day: 7, fromAccountId: buddy.id,
                                                    startDay: IncomeDay(2026, 5, 1)))
        _ = try await store.savePlan(InvestmentPlan(holdingId: em.id, amount: 25, day: 16, fromAccountId: buddy.id,
                                                    startDay: IncomeDay(2026, 5, 1)))
        let r = try await store.runInvestmentPlans()
        XCTAssertEqual(r.recorded.map(\.day.key), ["2026-05-07", "2026-05-18"])           // May 16 is a Saturday
        let snap = await store.snapshot()
        XCTAssertEqual(snap.file.holdings.first { $0.id == world.id }?.units, d("6.193748"))  // 3.5 + 100 / 37.123
        XCTAssertEqual(snap.file.holdings.first { $0.id == em.id }?.units, d("3.682427"))     // 25 / 6.789
        XCTAssertEqual(InvestmentPlanEngine.monthlyTotal(snap.plans, accounts: snap.file.accounts), ["EUR": 125])
        let checking = try XCTUnwrap(snap.account(buddy.id))
        XCTAssertEqual(FinanceMath.balance(checking, snap.transactions, asOf: nil), 375)
    }

    func testOldFinanceFilesWithoutPlansStillLoad() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = #"{"accounts":[{"id":"\#(UUID().uuidString)","name":"Buddy","kind":"bank"}],"holdings":[],"settings":{"assistantAmounts":false}}"#
        try Data(old.utf8).write(to: dir.appendingPathComponent("finance.json"))
        let store = makeStore()
        let snap = await store.snapshot()
        XCTAssertEqual(snap.file.accounts.map(\.name), ["Buddy"])
        XCTAssertTrue(snap.plans.plans.isEmpty)
        XCTAssertFalse(snap.file.settings.amountsInToday)
        let r = try await store.runInvestmentPlans()
        XCTAssertFalse(r.changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("plans.json").path))
    }
}
