import XCTest
@testable import NowfrogCore

final class FinanceMathTests: XCTestCase {
    let cal = calendar()
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    func account(_ name: String, _ kind: FinanceAccountKind = .bank, currency: String = "EUR", opening: String = "0",
                 openedOn: Date? = nil) -> FinanceAccount {
        FinanceAccount(name: name, kind: kind, currency: currency, openingBalance: d(opening),
                       openingDate: openedOn ?? at(2026, 1, 1, 0, 0, cal))
    }

    func txn(_ a: FinanceAccount, _ amount: String, _ date: Date, payee: String = "x", category: String = "",
             source: FinanceSource = .manual) -> FinanceTransaction {
        FinanceTransaction(accountId: a.id, date: date, amount: d(amount), payee: payee, category: category, source: source)
    }

    // MARK: Rates

    func testECBRatesConvertUnitsPerEuro() {
        let rates = FinanceRates(day: "2026-12-08", perEUR: ["USD": d("1.0812"), "GBP": d("0.8571")], fetchedAt: Date())
        XCTAssertEqual(rates.toEUR(d("10.00"), "USD"), d("9.25"))        // 9.2489… rounds to the cent
        XCTAssertEqual(rates.toEUR(d("12.34"), "eur"), d("12.34"))
        XCTAssertNil(rates.toEUR(d("1"), "CHF"))
        XCTAssertEqual(rates.convert(d("100"), from: "USD", to: "GBP"), d("79.27"))   // 100 / 1.0812 × 0.8571
        XCTAssertEqual(rates.eurPerUnit["USD"], FinanceMath.round(1 / d("1.0812"), scale: 6))
        XCTAssertEqual(rates.eurPerUnit["EUR"], 1)
    }

    func testRoundingIsHalfAwayFromZeroToTheCent() {
        XCTAssertEqual(FinanceMath.round(d("0.005")), d("0.01"))
        XCTAssertEqual(FinanceMath.round(d("-0.005")), d("-0.01"))
        XCTAssertEqual(FinanceMath.round(d("2.344999")), d("2.34"))
        // Decimal, not Double: 0.1 + 0.2 is exactly 0.3.
        XCTAssertEqual(d("0.1") + d("0.2"), d("0.3"))
    }

    // MARK: Balances and net worth

    func testBalanceIsOpeningPlusTransactionsUpToTheDate() {
        let a = account("Bank", opening: "1000.00")
        let txns = [txn(a, "-12.30", at(2026, 2, 1, 12, 0, cal)), txn(a, "250", at(2026, 3, 1, 12, 0, cal)),
                    txn(a, "-0.10", at(2026, 4, 1, 12, 0, cal))]
        XCTAssertEqual(FinanceMath.balance(a, txns, asOf: at(2026, 3, 15, 12, 0, cal)), d("1237.70"))
        XCTAssertEqual(FinanceMath.balance(a, txns, asOf: nil), d("1237.60"))
    }

    func testNetWorthSplitsAssetsAndLiabilitiesAndAddsInventory() {
        let bank = account("Bank", opening: "1500.55")
        let usd = account("US account", currency: "USD", opening: "100.00")
        let loan = account("Car loan", .loan, opening: "-3000")
        let cash = account("Cash", .cash, opening: "20")
        var hidden = account("Old", opening: "999")
        hidden.archived = true
        hidden.openingBalance = 0          // archived accounts still count; zero ones add nothing
        let txns = [txn(bank, "-0.55", at(2026, 2, 1, 12, 0, cal)), txn(loan, "500", at(2026, 2, 2, 12, 0, cal))]
        let etf = FinanceHolding(accountId: bank.id, name: "VWCE", ticker: "VWCE.DE", isin: "IE00BK5BQT80",
                                 units: d("3.5"), price: d("120.10"), currency: "EUR", priceAt: nil)
        let rates = FinanceRates(day: "2026-12-08", perEUR: ["USD": d("1.0812")], fetchedAt: Date())
        let inventory = InventoryValue(total: d("42.20"), byCategory: [], asOf: Date(timeIntervalSince1970: 0), unpriced: 2)

        let nw = FinanceMath.netWorth(accounts: [bank, usd, loan, cash, hidden], transactions: txns, holdings: [etf],
                                      rates: rates, inventory: inventory, asOf: nil)
        // 1500 + 92.49 + 20 + 420.35 (3.5 × 120.10) + 42.20 = 2075.04; liabilities 2500.
        XCTAssertEqual(nw.assets, d("2075.04"))
        XCTAssertEqual(nw.liabilities, d("2500"))
        XCTAssertEqual(nw.total, d("-424.96"))
        XCTAssertEqual(nw.inventory, d("42.20"))
        XCTAssertEqual(nw.missingRates, [])
        let inv = nw.lines.first { $0.kind == .inventory }
        XCTAssertEqual(inv?.eur, d("42.20"))
        XCTAssertEqual(inv?.name, "FrogShop inventory")
        XCTAssertEqual(inv?.detail, FinanceMath.inventoryBasis(unpriced: 2))
        XCTAssertEqual(nw.lines.first { $0.kind == .holding }?.eur, d("420.35"))
        XCTAssertEqual(nw.lines.filter { $0.kind == .account }.count, 5)
        // Lines add up to the totals exactly (each line is rounded once, totals are sums of the rounded lines).
        XCTAssertEqual(nw.lines.compactMap(\.eur).reduce(0, +), nw.total)
    }

    func testMissingRateLeavesTheLineOutAndSaysSo() {
        let chf = account("Swiss", currency: "CHF", opening: "50")
        let nw = FinanceMath.netWorth(accounts: [chf], transactions: [], holdings: [], rates: nil, inventory: nil, asOf: nil)
        XCTAssertEqual(nw.total, 0)
        XCTAssertEqual(nw.missingRates, ["CHF"])
        XCTAssertNil(nw.lines.first?.eur)
        XCTAssertNil(nw.inventory)
    }

    func testUnpricedHoldingCountsNothing() {
        let broker = account("Broker", .investment)
        let h = FinanceHolding(accountId: broker.id, name: "X", ticker: "X", isin: "", units: 2, price: nil, currency: "EUR", priceAt: nil)
        let nw = FinanceMath.netWorth(accounts: [broker], transactions: [], holdings: [h], rates: nil, inventory: nil, asOf: nil)
        XCTAssertEqual(nw.total, 0)
        XCTAssertNil(nw.lines.first { $0.kind == .holding }?.eur)
    }

    func testInventoryInAnotherCurrencyIsConverted() {
        let rates = FinanceRates(day: "d", perEUR: ["USD": 2], fetchedAt: Date())
        let inv = InventoryValue(total: 10, currency: "USD", byCategory: [], asOf: Date(), unpriced: 0)
        let nw = FinanceMath.netWorth(accounts: [], transactions: [], holdings: [], rates: rates, inventory: inv, asOf: nil)
        XCTAssertEqual(nw.inventory, 5)
        XCTAssertEqual(nw.total, 5)
    }

    func testInventoryCategoriesSumToTheTotal() {
        let inv = InventoryValue(total: d("42.20"), byCategory: [
            InventoryCategoryValue(category: "LEGO", value: d("23.70"), items: 1),
            InventoryCategoryValue(category: "Clothing", value: d("18.50"), items: 1),
        ], asOf: Date(), unpriced: 0)
        let rows = FinanceMath.inventoryRows(inv, rates: nil)
        XCTAssertEqual(rows.map(\.category), ["LEGO", "Clothing"])
        XCTAssertEqual(rows.compactMap(\.eur).reduce(0, +), d("42.20"))
    }

    // MARK: Spending and budgets

    func testMonthlySpendingByCategoryIgnoresTransfersAndAdjustments() {
        let bank = account("Bank")
        let usd = account("USD", currency: "USD")
        let rates = FinanceRates(day: "d", perEUR: ["USD": 2], fetchedAt: Date())
        let txns = [
            txn(bank, "-10.10", at(2026, 3, 1, 0, 30, cal), category: "Groceries"),
            txn(bank, "-5", at(2026, 3, 31, 23, 30, cal), category: "Groceries"),
            txn(usd, "-20", at(2026, 3, 10, 12, 0, cal), category: "Travel"),
            txn(bank, "2", at(2026, 3, 11, 12, 0, cal), category: "Groceries"),          // refund lowers spending
            txn(bank, "1500", at(2026, 3, 12, 12, 0, cal), category: "Salary"),
            txn(bank, "-100", at(2026, 3, 13, 12, 0, cal), category: "Transfer", source: .transfer),
            txn(bank, "-7", at(2026, 3, 14, 12, 0, cal), category: "Adjustment", source: .adjustment),
            txn(bank, "-99", at(2026, 4, 1, 0, 0, cal), category: "Groceries"),
            txn(bank, "-3", at(2026, 3, 15, 12, 0, cal)),
        ]
        let month = FinanceMath.month(containing: at(2026, 3, 5, 12, 0, cal), calendar: cal)
        let s = FinanceMath.summary(txns, accounts: [bank, usd], in: month, rates: rates)
        XCTAssertEqual(s.spent, d("26.10"))          // Groceries 15.10 − 2 refund, Travel 20 USD, 3 uncategorized
        XCTAssertEqual(s.income, d("1500"))
        XCTAssertEqual(s.byCategory.map(\.category), ["Groceries", "Travel", FinanceCategory.uncategorized])
        XCTAssertEqual(s.byCategory.map(\.spent), [d("13.10"), d("10"), d("3")])
    }

    func testBudgetProgress() {
        let rows = FinanceMath.budgets([FinanceBudget(category: "Groceries", monthly: 200), FinanceBudget(category: "Fun", monthly: 50)],
                                       spending: [FinanceCategorySpend(category: "Groceries", spent: 250)])
        XCTAssertEqual(rows.map(\.remaining), [-50, 50])
        XCTAssertEqual(rows.map(\.over), [true, false])
        XCTAssertEqual(rows[0].fraction, 1.25, accuracy: 0.0001)
    }

    func testSubscriptionsRecurringCostUsesFinanceRates() {
        let start = at(2026, 1, 1, 12, 0, cal)
        let subs = [SubscriptionItem(name: "A", amount: d("12"), cycle: .monthly, startDate: start, nextRenewal: start),
                    SubscriptionItem(name: "B", amount: d("120"), currency: "USD", cycle: .yearly, startDate: start, nextRenewal: start),
                    SubscriptionItem(name: "C", amount: d("5"), startDate: start, nextRenewal: start, active: false)]
        let rates = FinanceRates(day: "d", perEUR: ["USD": 2], fetchedAt: Date())
        let r = FinanceMath.recurring(subs, rates: rates)
        XCTAssertEqual(r.monthlyEUR, d("17"))        // 12 + 120/12/2
        XCTAssertEqual(r.yearlyEUR, d("204"))
        XCTAssertEqual(r.missingRates, [])
    }
}
