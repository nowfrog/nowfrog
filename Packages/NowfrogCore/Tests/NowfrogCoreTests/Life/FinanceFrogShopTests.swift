import XCTest
@testable import NowfrogCore

// FrogShop sales → Finance income: each sale in the Shop's mirror becomes one income transaction on the chosen account,
// from the day the link is switched on; it follows price changes, disappears when the sale is undone, and is never
// doubled by syncs, relaunches or a bank statement line for the same money.
final class FrogShopSalesFeedTests: XCTestCase {
    func testFeedReadsSoldItemsWithTheirAmountAndDate() {
        let snapshot = ShopSnapshot(
            items: [
                ShopItem(id: 1, title: "Lego 6929", state: "venduto", trashedAt: "2026-03-10T09:00:00.000Z", finalPrice: 25),
                ShopItem(id: 2, title: "Tex 100", state: "venduto", trashedAt: "2026-03-11T09:00:00Z"),
                ShopItem(id: 3, title: "Old shoes", state: "non_listato", trashedAt: "2026-03-11T09:00:00Z"),
                ShopItem(id: 4, title: "For sale", state: "in_vendita"),
                ShopItem(id: -5, title: "Made offline", state: "venduto", trashedAt: "2026-03-11T09:00:00Z", finalPrice: 3),
                ShopItem(id: 6, title: "Merged", state: "venduto", mergedAt: "2026-03-01T00:00:00Z",
                         trashedAt: "2026-03-11T09:00:00Z", finalPrice: 9),
                ShopItem(id: 7, title: "No price", state: "venduto", trashedAt: "2026-03-12T09:00:00Z"),
            ],
            listings: [ShopListing(id: 20, platform: "ebay", price: 15, finalPrice: Decimal(string: "12.5")!, state: "venduto")],
            links: [ShopLink(itemId: 2, listingId: 20)],
            complete: true)
        let feed = FrogShopSalesFeed.from(snapshot)
        XCTAssertTrue(feed.complete)
        XCTAssertEqual(feed.sales.map(\.itemId), [1, 2, 7])
        XCTAssertEqual(feed.sales.map(\.amount), [25, Decimal(string: "12.5")!, nil])
        XCTAssertEqual(feed.sales.first?.title, "Lego 6929")
        XCTAssertEqual(feed.sales.first?.soldAt, ShopDate.parse("2026-03-10T09:00:00.000Z"))
        XCTAssertEqual(feed.itemIds, [1, 2, 3, 4, 7])                // local and merged items are left out
    }
}

final class FinanceFrogShopTests: XCTestCase {
    var dir: URL!
    let cal = calendar()
    var clock: TestClock!
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("finance-shop-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(at(2026, 3, 10, 15, 0, cal))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func makeStore() -> FinanceStore { FinanceStore(directory: dir, now: clock.closure, calendar: cal) }

    func sale(_ id: Int, _ title: String, _ amount: Decimal?, _ date: Date) -> FrogShopSale {
        FrogShopSale(itemId: id, title: title, soldAt: date, amount: amount)
    }

    func feed(_ sales: [FrogShopSale], others: Set<Int> = [], complete: Bool = true) -> FrogShopSalesFeed {
        FrogShopSalesFeed(sales: sales, itemIds: Set(sales.map(\.itemId)).union(others), complete: complete)
    }

    /// "Buddy" (the account he already has) with the link switched on today.
    func enabled(_ store: FinanceStore, currency: String = "EUR") async throws -> FinanceAccount {
        let buddy = try await store.addAccount(FinanceAccount(name: "Buddy", kind: .bank, currency: currency,
                                                              openingDate: at(2025, 1, 1, 0, 0, cal)))
        try await store.setFrogShopAccount(buddy.id)
        return buddy
    }

    func shopTransactions(_ store: FinanceStore) async -> [FinanceTransaction] {
        await store.snapshot().transactions.filter { $0.source == .frogshop }
    }

    func row(_ amount: Decimal, _ date: Date, _ payee: String = "PAYPAL EUROPE", id: String) -> FinanceImportRow {
        FinanceImportRow(date: date, amount: amount, payee: payee, category: nil, notes: "", currency: nil, externalId: id)
    }

    // MARK: Switching on

    func testOffByDefaultNothingIsRecorded() async throws {
        let store = makeStore()
        _ = try await store.addAccount(FinanceAccount(name: "Buddy", kind: .bank, openingDate: at(2025, 1, 1, 0, 0, cal)))
        let r = try await store.syncFrogShop(feed([sale(1, "Lego", 25, at(2026, 3, 10, 16, 0, cal))]))
        XCTAssertEqual(r, FrogShopSyncResult())
        let none = await shopTransactions(store)
        XCTAssertTrue(none.isEmpty)
    }

    func testSwitchingOnStoresTodayAsTheCutoffAndAddsTheCategory() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        let s = await store.snapshot().file
        XCTAssertEqual(s.settings.frogShopAccount, buddy.id)
        XCTAssertEqual(s.settings.frogShopSince, at(2026, 3, 10, 0, 0, cal))
        let category = s.categories.first { $0.name == FrogShopFinance.category }
        XCTAssertEqual(category?.income, true)
        // Picking the same or another account later keeps the cutoff.
        clock.now = at(2026, 3, 20, 9, 0, cal)
        try await store.setFrogShopAccount(buddy.id)
        let again = await store.snapshot().file.settings.frogShopSince
        XCTAssertEqual(again, at(2026, 3, 10, 0, 0, cal))
    }

    func testOnlySalesFromTheDayItWasSwitchedOnCount() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let r = try await store.syncFrogShop(feed([
            sale(1, "Yesterday", 10, at(2026, 3, 9, 23, 59, cal)),
            sale(2, "This morning", 12, at(2026, 3, 10, 8, 0, cal)),
        ]))
        XCTAssertEqual(r.added, 1)
        let list = await shopTransactions(store)
        XCTAssertEqual(list.map(\.payee), ["This morning"])
    }

    // MARK: Mapping and idempotency

    func testASaleBecomesOneIncomeTransactionAcrossSyncsAndRelaunches() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        let when = at(2026, 3, 11, 10, 30, cal)
        let f = feed([sale(42, "Lego Technic 8880", d("49.90"), when)], others: [7, 8])
        let first = try await store.syncFrogShop(f)
        XCTAssertEqual(first.added, 1)
        let list = await shopTransactions(store)
        XCTAssertEqual(list.count, 1)
        let t = try XCTUnwrap(list.first)
        XCTAssertEqual(t.accountId, buddy.id)
        XCTAssertEqual(t.amount, d("49.90"))
        XCTAssertEqual(t.payee, "Lego Technic 8880")
        XCTAssertEqual(t.category, "FrogShop")
        XCTAssertEqual(t.date, when)
        XCTAssertEqual(t.externalId, "frogshop-sale:42")
        XCTAssertEqual(FrogShopFinance.itemId(t), 42)

        let second = try await store.syncFrogShop(f)
        XCTAssertEqual(second, FrogShopSyncResult())
        let relaunched = makeStore()
        let third = try await relaunched.syncFrogShop(f)
        XCTAssertEqual(third, FrogShopSyncResult())
        let after = await shopTransactions(relaunched)
        XCTAssertEqual(after.map(\.id), [t.id])
        // The account rises by the real sale price.
        let relaunchedAll = await relaunched.snapshot().transactions
        let balance = FinanceMath.balance(buddy, relaunchedAll, asOf: nil)
        XCTAssertEqual(balance, d("49.90"))
    }

    func testPriceAndNameChangesUpdateTheSameTransaction() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        try await store.syncFrogShop(feed([sale(1, "Lego", 25, when)]))
        let id = await shopTransactions(store).first?.id
        let r = try await store.syncFrogShop(feed([sale(1, "Lego 6929", 30, when)]))
        XCTAssertEqual(r.updated, 1)
        let list = await shopTransactions(store)
        XCTAssertEqual(list.map(\.id), [id].compactMap { $0 })
        XCTAssertEqual(list.first?.amount, 30)
        XCTAssertEqual(list.first?.payee, "Lego 6929")
    }

    func testAnUnpricedSaleWaitsAndALostPriceKeepsTheLastAmount() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        let waiting = try await store.syncFrogShop(feed([sale(1, "Lego", nil, when)]))
        XCTAssertEqual(waiting.waiting, 1)
        let none = await shopTransactions(store)
        XCTAssertTrue(none.isEmpty)
        try await store.syncFrogShop(feed([sale(1, "Lego", 20, when)]))
        try await store.syncFrogShop(feed([sale(1, "Lego", nil, when)]))
        let kept = await shopTransactions(store)
        XCTAssertEqual(kept.map(\.amount), [20])
    }

    func testUndoingTheSaleRemovesTheTransactionButEmptyingTheTrashKeepsTheMoney() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        try await store.syncFrogShop(feed([sale(1, "Back on sale", 20, when), sale(2, "Cashed in", 15, when), sale(3, "Kept", 5, when)]))
        // Item 1 is back in the inventory; item 2 was deleted from the trash, which for Andrea means the money arrived.
        let r = try await store.syncFrogShop(feed([sale(3, "Kept", 5, when)], others: [1]))
        XCTAssertEqual(r.removed, 1)
        let list = await shopTransactions(store)
        XCTAssertEqual(Set(list.map(\.payee)), ["Cashed in", "Kept"])
        let all = await store.snapshot().transactions
        XCTAssertEqual(FinanceMath.balance(buddy, all, asOf: nil), 20)
    }

    func testAnIncompleteShopCopyNeverRemovesSalesItDoesNotHold() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        try await store.syncFrogShop(feed([sale(1, "Old sale", 20, when)]))
        let r = try await store.syncFrogShop(feed([], others: [9], complete: false))
        XCTAssertEqual(r.removed, 0)
        let list = await shopTransactions(store)
        XCTAssertEqual(list.count, 1)
    }

    func testDeletingTheTransactionInFinanceIsNotUndoneByTheNextSync() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let f = feed([sale(1, "Lego", 20, at(2026, 3, 11, 10, 0, cal))])
        try await store.syncFrogShop(f)
        let recorded = await shopTransactions(store)
        let id = try XCTUnwrap(recorded.first?.id)
        try await store.deleteTransaction(id)
        let r = try await store.syncFrogShop(f)
        XCTAssertEqual(r.added, 0)
        let none = await shopTransactions(store)
        XCTAssertTrue(none.isEmpty)
        let dismissed = await store.snapshot().file.settings.frogShopDismissed
        XCTAssertEqual(dismissed, [1])
    }

    func testSwitchingOffKeepsWhatWasRecordedAndStopsFollowing() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        try await store.syncFrogShop(feed([sale(1, "Lego", 20, when)]))
        try await store.setFrogShopAccount(nil)
        let settings = await store.snapshot().file.settings
        XCTAssertNil(settings.frogShopAccount)
        XCTAssertNil(settings.frogShopSince)
        let r = try await store.syncFrogShop(feed([sale(1, "Lego", 99, when), sale(2, "New", 5, when)]))
        XCTAssertEqual(r, FrogShopSyncResult())
        let list = await shopTransactions(store)
        XCTAssertEqual(list.map(\.amount), [20])
    }

    func testDeletingTheChosenAccountSwitchesTheLinkOff() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        try await store.deleteAccount(buddy.id)
        let settings = await store.snapshot().file.settings
        XCTAssertNil(settings.frogShopAccount)
        XCTAssertNil(settings.frogShopSince)
    }

    func testChoosingAnotherAccountMovesTheLinkedSalesThere() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        let other = try await store.addAccount(FinanceAccount(name: "Revolut", kind: .bank, openingDate: at(2025, 1, 1, 0, 0, cal)))
        let f = feed([sale(1, "Lego", 20, at(2026, 3, 11, 10, 0, cal))])
        try await store.syncFrogShop(f)
        try await store.setFrogShopAccount(other.id)
        try await store.syncFrogShop(f)
        let list = await shopTransactions(store)
        XCTAssertEqual(list.map(\.accountId), [other.id])
    }

    func testAnAccountInAnotherCurrencyGetsTheConvertedAmount() async throws {
        let store = makeStore()
        try await store.setRates(FinanceRates(day: "2026-03-10", perEUR: ["USD": d("1.2")], fetchedAt: clock.now))
        _ = try await enabled(store, currency: "USD")
        try await store.syncFrogShop(feed([sale(1, "Lego", 10, at(2026, 3, 11, 10, 0, cal))]))
        let list = await shopTransactions(store)
        XCTAssertEqual(list.map(\.amount), [12])
    }

    // MARK: Bank statements

    func testABankLineForASaleIsMatchedInsteadOfAdded() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        let when = at(2026, 3, 11, 10, 0, cal)
        try await store.syncFrogShop(feed([sale(1, "Lego", 20, when)]))
        let summary = try await store.importRows([row(d("19.50"), at(2026, 3, 13, 0, 0, cal), id: "r1")], into: buddy.id, source: .csv)
        XCTAssertEqual(summary.added, 0)
        XCTAssertEqual(summary.matched, 1)
        let all = await store.snapshot().transactions
        XCTAssertEqual(all.count, 1)
        let t = try XCTUnwrap(all.first)
        XCTAssertEqual(t.source, .frogshop)
        XCTAssertEqual(t.amount, d("19.50"))                       // the bank says what really arrived
        XCTAssertEqual(t.bankMatch?.payee, "PAYPAL EUROPE")
        XCTAssertEqual(t.bankMatch?.source, .csv)
        // Importing the same statement again adds nothing.
        let again = try await store.importRows([row(d("19.50"), at(2026, 3, 13, 0, 0, cal), id: "r1")], into: buddy.id, source: .csv)
        XCTAssertEqual(again.added, 0)
        XCTAssertEqual(again.duplicates, 1)
        // A later price change in the Shop no longer moves the money the bank confirmed.
        try await store.syncFrogShop(feed([sale(1, "Lego", 25, when)]))
        let after = await store.snapshot().transactions
        XCTAssertEqual(after.map(\.amount), [d("19.50")])
    }

    func testUndoingAMatchedSaleLeavesTheBankLine() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        try await store.syncFrogShop(feed([sale(1, "Lego", 20, at(2026, 3, 11, 10, 0, cal))]))
        _ = try await store.importRows([row(20, at(2026, 3, 12, 0, 0, cal), id: "r1")], into: buddy.id, source: .ofx)
        try await store.syncFrogShop(feed([], others: [1]))
        let all = await store.snapshot().transactions
        XCTAssertEqual(all.count, 1)
        let t = try XCTUnwrap(all.first)
        XCTAssertEqual(t.source, .ofx)
        XCTAssertEqual(t.payee, "PAYPAL EUROPE")
        XCTAssertEqual(t.amount, 20)
        XCTAssertNil(t.bankMatch)
        XCTAssertEqual(t.externalId?.hasSuffix(":r1"), true)
        let again = try await store.importRows([row(20, at(2026, 3, 12, 0, 0, cal), id: "r1")], into: buddy.id, source: .ofx)
        XCTAssertEqual(again.duplicates, 1)
    }

    func testLinesTooFarInDaysOrAmountOrOnAnotherAccountAreAdded() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        let other = try await store.addAccount(FinanceAccount(name: "Revolut", kind: .bank, openingDate: at(2025, 1, 1, 0, 0, cal)))
        try await store.syncFrogShop(feed([sale(1, "Lego", 20, at(2026, 3, 11, 10, 0, cal))]))
        let a = try await store.importRows([
            row(20, at(2026, 3, 15, 0, 0, cal), id: "late"),            // 4 days later
            row(d("18.90"), at(2026, 3, 11, 0, 0, cal), id: "less"),    // more than 5 % less
            row(-20, at(2026, 3, 11, 0, 0, cal), id: "out"),            // money out
        ], into: buddy.id, source: .csv)
        XCTAssertEqual(a.added, 3)
        XCTAssertEqual(a.matched, 0)
        let b = try await store.importRows([row(20, at(2026, 3, 11, 0, 0, cal), id: "x")], into: other.id, source: .csv)
        XCTAssertEqual(b.added, 1)
        let sale = await shopTransactions(store)
        XCTAssertNil(sale.first?.bankMatch)
    }

    func testASmallSaleMatchesWithinFiftyCents() async throws {
        XCTAssertTrue(FrogShopFinance.matches(bankAmount: d("4.60"), bankDate: at(2026, 3, 8, 0, 0, cal), saleAmount: 5,
                                              saleDate: at(2026, 3, 11, 23, 0, cal), calendar: cal))
        XCTAssertFalse(FrogShopFinance.matches(bankAmount: d("4.40"), bankDate: at(2026, 3, 11, 0, 0, cal), saleAmount: 5,
                                               saleDate: at(2026, 3, 11, 0, 0, cal), calendar: cal))
        XCTAssertFalse(FrogShopFinance.matches(bankAmount: 5, bankDate: at(2026, 3, 7, 23, 0, cal), saleAmount: 5,
                                               saleDate: at(2026, 3, 11, 1, 0, cal), calendar: cal))
    }

    func testABankLineImportedBeforeTheSaleIsAdoptedNotDoubled() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        _ = try await store.importRows([row(30, at(2026, 3, 12, 0, 0, cal), id: "early")], into: buddy.id, source: .csv)
        let r = try await store.syncFrogShop(feed([sale(1, "Lego", 30, at(2026, 3, 11, 10, 0, cal))]))
        XCTAssertEqual(r.matched, 1)
        XCTAssertEqual(r.added, 0)
        let all = await store.snapshot().transactions
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.source, .frogshop)
        XCTAssertEqual(all.first?.payee, "Lego")
        XCTAssertEqual(all.first?.bankMatch?.source, .csv)
        XCTAssertEqual(FinanceMath.balance(buddy, all, asOf: nil), 30)
        let again = try await store.syncFrogShop(feed([sale(1, "Lego", 30, at(2026, 3, 11, 10, 0, cal))]))
        XCTAssertEqual(again, FrogShopSyncResult())
    }

    func testSalaryLinesAreNeverTakenForSalesAndSalesNeverForSalary() async throws {
        let store = makeStore()
        let buddy = try await enabled(store)
        // A salary of 30 on the 12th: the bank line is the salary's, the sale gets its own transaction.
        _ = try await store.saveIncome(ExpectedIncome(name: "Salary", amount: 30, accountId: buddy.id,
                                                      schedule: .monthly(day: 12), startDay: IncomeDay(2026, 3, 1)))
        _ = try await store.importRows([row(30, at(2026, 3, 12, 0, 0, cal), "ACME", id: "pay")], into: buddy.id, source: .csv)
        clock.now = at(2026, 3, 12, 15, 0, cal)
        let r = try await store.syncFrogShop(feed([sale(1, "Lego", 30, at(2026, 3, 12, 10, 0, cal))]))
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(r.matched, 0)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.transactions.count, 2)
        let linked = Set(snap.income.records.compactMap(\.transactionId))
        let sale = try XCTUnwrap(snap.transactions.first { $0.source == .frogshop })
        XCTAssertFalse(linked.contains(sale.id))
        XCTAssertEqual(linked.count, 1)
    }

    func testOldFilesWithoutTheNewFieldsStillRead() throws {
        let settings = try JSONFileStore.makeDecoder().decode(FinanceSettings.self, from: Data(#"{"incomeAmountsInNotifications":true}"#.utf8))
        XCTAssertNil(settings.frogShopAccount)
        XCTAssertNil(settings.frogShopSince)
        XCTAssertEqual(settings.frogShopDismissed, [])
        let match = FinanceBankMatch(externalId: "abc:r1", source: .ofx, payee: "PAYPAL", amount: 20, date: at(2026, 3, 12, 0, 0, cal))
        let t = FinanceTransaction(accountId: UUID(), date: at(2026, 3, 11, 0, 0, cal), amount: 20, payee: "Lego", category: "FrogShop",
                                   source: .frogshop, externalId: "frogshop-sale:1", bankMatch: match)
        let data = try JSONFileStore.makeEncoder().encode(t)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(FinanceTransaction.self, from: data), t)
    }

    // MARK: Summary

    func testSummaryCountsThisMonthAndEverythingSinceSwitchingOn() async throws {
        let store = makeStore()
        _ = try await enabled(store)
        try await store.syncFrogShop(feed([
            sale(1, "A", 10, at(2026, 3, 11, 10, 0, cal)),
            sale(2, "B", d("5.50"), at(2026, 3, 31, 22, 0, cal)),
            sale(3, "C", 20, at(2026, 4, 2, 10, 0, cal)),
        ]))
        let snap = await store.snapshot()
        let april = try XCTUnwrap(cal.dateInterval(of: .month, for: at(2026, 4, 15, 12, 0, cal)))
        let s = FrogShopFinance.summary(snap, month: april)
        XCTAssertEqual(s.monthCount, 1)
        XCTAssertEqual(s.monthTotal, 20)
        XCTAssertEqual(s.totalCount, 3)
        XCTAssertEqual(s.total, d("35.50"))
        XCTAssertEqual(s.since, at(2026, 3, 10, 0, 0, cal))
    }
}

final class FinanceTransactionFilterTests: XCTestCase {
    let cal = calendar()
    let account = UUID()

    func t(_ payee: String, _ amount: Decimal, _ source: FinanceSource, category: String = "", notes: String = "",
           externalId: String? = nil) -> FinanceTransaction {
        FinanceTransaction(accountId: account, date: at(2026, 3, 10, 12, 0, cal), amount: amount, payee: payee, category: category,
                           notes: notes, source: source, externalId: externalId)
    }

    func testChipsCategoryAndSearch() {
        let sale = t("Lego Città", 20, .frogshop, category: "FrogShop", externalId: "frogshop-sale:1")
        let bank = t("Esselunga", -30, .csv, category: "Groceries")
        let pay = t("ACME", 2000, .csv, category: "Salary")
        let yes = t("Salary", 2000, .manual, category: "Salary", externalId: "income:abc:2026-02")
        let hand = t("Bar", -2, .manual, category: "Eating out", notes: "caffè con Marco")
        let apple = t("Coop", -5, .applePay, category: "Groceries")
        let move = t("Transfer to Savings", -100, .transfer)
        let list = [sale, bank, pay, yes, hand, apple, move]
        var income = FinanceIncomeFile()
        income.records = [IncomeRecord(incomeId: UUID(), period: "2026-03", status: .received, transactionId: pay.id)]

        func ids(_ f: FinanceTransactionFilter) -> [UUID] { f.apply(list, income: income).map(\.id) }
        XCTAssertEqual(ids(FinanceTransactionFilter()), list.map(\.id))
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .frogshop)), [sale.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .imported)), [bank.id, pay.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .manual)), [hand.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .salary)), [pay.id, yes.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .applePay)), [apple.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .transfers)), [move.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(category: "Groceries")), [bank.id, apple.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(source: .imported, category: "Groceries")), [bank.id])
        XCTAssertEqual(ids(FinanceTransactionFilter(query: "citta")), [sale.id])          // accents and case don't matter
        XCTAssertEqual(ids(FinanceTransactionFilter(query: "marco caffe")), [hand.id])    // every word, payee or notes
        XCTAssertEqual(ids(FinanceTransactionFilter(query: "  ")), list.map(\.id))
        XCTAssertEqual(ids(FinanceTransactionFilter(accountId: UUID())), [])

        XCTAssertEqual(FinanceTransactionFilter.categories(in: list), ["Eating out", "FrogShop", "Groceries", "Salary"])
        let chips = FinanceTransactionFilter.chips(for: list)
        XCTAssertEqual(Array(chips.prefix(5)), [.all, .frogshop, .imported, .manual, .salary])
        XCTAssertEqual(Set(chips.dropFirst(5)), [.applePay, .transfers])
        XCTAssertEqual(FinanceTransactionFilter.chips(for: [hand]), [.all, .frogshop, .imported, .manual, .salary])
    }
}
