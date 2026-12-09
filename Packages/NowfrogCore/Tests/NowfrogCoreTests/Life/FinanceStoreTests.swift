import XCTest
@testable import NowfrogCore

private struct FakeShop: InventoryValuation {
    let value: InventoryValue?
    func inventoryValue() async throws -> InventoryValue {
        guard let value else { throw FrogShopError.notSynced }
        return value
    }
}

final class FinanceStoreTests: XCTestCase {
    var dir: URL!
    let cal = calendar()
    var clock: TestClock!
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("finance-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(at(2026, 3, 10, 12, 0, cal))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func makeStore() -> FinanceStore { FinanceStore(directory: dir, now: clock.closure, calendar: cal) }

    func testAccountsAndTransactionsLiveInOpenFilesSplitByYear() async throws {
        let store = makeStore()
        let bank = try await store.addAccount(FinanceAccount(name: "  Bank ", kind: .bank, currency: "eur", openingBalance: 100,
                                                             openingDate: at(2025, 1, 1, 0, 0, cal)))
        XCTAssertEqual(bank.name, "Bank")
        XCTAssertEqual(bank.currency, "EUR")
        _ = try await store.addTransaction(FinanceTransaction(accountId: bank.id, date: at(2025, 12, 31, 23, 0, cal), amount: -10,
                                                              payee: "Old", category: "Groceries"))
        _ = try await store.addTransaction(FinanceTransaction(accountId: bank.id, date: at(2026, 1, 2, 9, 0, cal), amount: d("-2.50"),
                                                              payee: "New", category: "Eating out"))
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("finance.json").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("Transactions/2025.json").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("Transactions/2026.json").path))

        let again = makeStore()
        let snap = await again.snapshot()
        XCTAssertEqual(snap.file.accounts.map(\.name), ["Bank"])
        XCTAssertEqual(snap.transactions.map(\.payee), ["New", "Old"])          // newest first
        XCTAssertEqual(FinanceMath.balance(snap.file.accounts[0], snap.transactions, asOf: nil), d("87.50"))
        XCTAssertFalse(snap.file.categories.isEmpty)                             // defaults on first use

        // Spending is logged for statistics.
        let log = try ActivityLog(directory: dir).read().events
        XCTAssertEqual(log.map(\.kind), [.spent, .spent])
        XCTAssertEqual(log.map(\.value), [10, d("2.50")])
        XCTAssertEqual(log.first?.section, .finance)
    }

    func testValidation() async throws {
        let store = makeStore()
        do {
            _ = try await store.addAccount(FinanceAccount(name: " ", kind: .bank, currency: "EUR", openingBalance: 0, openingDate: Date()))
            XCTFail("empty name")
        } catch LifeStoreError.invalid {}
        do {
            _ = try await store.addAccount(FinanceAccount(name: "X", kind: .bank, currency: "EURO", openingBalance: 0, openingDate: Date()))
            XCTFail("bad currency")
        } catch LifeStoreError.invalid {}
        do {
            _ = try await store.addTransaction(FinanceTransaction(accountId: UUID(), date: Date(), amount: 1, payee: "x"))
            XCTFail("unknown account")
        } catch LifeStoreError.notFound {}
    }

    func testEditingMovesATransactionBetweenYearFilesAndDeletingAnAccountRemovesItsTransactions() async throws {
        let store = makeStore()
        let a = try await store.addAccount(FinanceAccount(name: "A", kind: .cash, currency: "EUR", openingBalance: 0, openingDate: at(2020, 1, 1)))
        var t = try await store.addTransaction(FinanceTransaction(accountId: a.id, date: at(2026, 2, 1), amount: -1, payee: "p"))
        t.date = at(2024, 6, 1)
        try await store.updateTransaction(t)
        let years = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Transactions").path).sorted()
        XCTAssertEqual(years.filter { $0.hasSuffix(".json") }, ["2024.json"])
        try await store.deleteAccount(a.id)
        let snap = await makeStore().snapshot()
        XCTAssertTrue(snap.file.accounts.isEmpty)
        XCTAssertTrue(snap.transactions.isEmpty)
    }

    func testTransferAndBalanceAdjustment() async throws {
        let store = makeStore()
        let a = try await store.addAccount(FinanceAccount(name: "A", kind: .bank, currency: "EUR", openingBalance: 100, openingDate: at(2026, 1, 1)))
        let b = try await store.addAccount(FinanceAccount(name: "B", kind: .wallet, currency: "USD", openingBalance: 0, openingDate: at(2026, 1, 1)))
        try await store.addTransfer(from: a.id, to: b.id, amount: 40, receivedAmount: 44, date: at(2026, 3, 1), notes: "")
        try await store.setBalance(of: a.id, to: d("55.55"), on: at(2026, 3, 2))
        let snap = await store.snapshot()
        let accounts = Dictionary(uniqueKeysWithValues: snap.file.accounts.map { ($0.id, $0) })
        XCTAssertEqual(FinanceMath.balance(accounts[a.id]!, snap.transactions, asOf: nil), d("55.55"))
        XCTAssertEqual(FinanceMath.balance(accounts[b.id]!, snap.transactions, asOf: nil), 44)
        let transfer = snap.transactions.filter { $0.source == .transfer }
        XCTAssertEqual(transfer.count, 2)
        XCTAssertEqual(Set(transfer.compactMap(\.transferId)).count, 1)
        XCTAssertEqual(snap.transactions.first { $0.source == .adjustment }?.amount, d("-4.45"))
        // Neither is spending.
        XCTAssertTrue(try ActivityLog(directory: dir).read().events.isEmpty)
    }

    func testApplePayInboxMapsCardsToAccountsAndRemembersCategories() async throws {
        let store = makeStore()
        var rev = FinanceAccount(name: "Revolut", kind: .card, currency: "EUR", openingBalance: 0, openingDate: at(2026, 1, 1))
        rev.cards = ["Revolut Visa"]
        rev = try await store.addAccount(rev)
        let bank = try await store.addAccount(FinanceAccount(name: "Bank", kind: .bank, currency: "EUR", openingBalance: 0, openingDate: at(2026, 1, 1)))
        _ = try await store.addTransaction(FinanceTransaction(accountId: bank.id, date: at(2026, 3, 1), amount: -2, payee: "Bar Roma", category: "Eating out"))

        let inbox = dir.appendingPathComponent("Inbox", isDirectory: true)
        try FinanceInbox.write(FinanceInboxEntry(at: at(2026, 3, 9, 8, 30, cal), amount: "€1,20", merchant: "BAR ROMA", card: "revolut visa"), to: inbox)
        try FinanceInbox.write(FinanceInboxEntry(at: at(2026, 3, 9, 9, 0, cal), amount: "$10.00", merchant: "Kiosk", card: "Unknown Amex"), to: inbox)
        try FinanceInbox.write(FinanceInboxEntry(at: at(2026, 3, 9, 9, 5, cal), amount: "nope", merchant: "?", card: ""), to: inbox)

        // No rate for USD yet: that payment waits in the inbox; the unreadable one is kept aside, never lost.
        var result = try await store.ingestInbox()
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.waiting, 1)
        XCTAssertEqual(result.unreadable, 1)
        var snap = await store.snapshot()
        let coffee = try XCTUnwrap(snap.transactions.first { $0.source == .applePay })
        XCTAssertEqual(coffee.accountId, rev.id)
        XCTAssertEqual(coffee.amount, d("-1.20"))
        XCTAssertEqual(coffee.payee, "BAR ROMA")
        XCTAssertEqual(coffee.category, "Eating out")

        try await store.setRates(FinanceRates(day: "2026-03-09", perEUR: ["USD": 2], fetchedAt: clock.now))
        try await store.updateSettings { $0.applePayAccount = bank.id }
        result = try await store.ingestInbox()
        XCTAssertEqual(result.added, 1)
        snap = await store.snapshot()
        let kiosk = try XCTUnwrap(snap.transactions.first { $0.payee == "Kiosk" })
        XCTAssertEqual(kiosk.accountId, bank.id)          // unknown card → the chosen Apple Pay account
        XCTAssertEqual(kiosk.amount, -5)
        XCTAssertTrue(kiosk.notes.contains("10.00 USD"))
        let left = try FileManager.default.contentsOfDirectory(atPath: inbox.path).filter { $0.hasSuffix(".json") }
        XCTAssertTrue(left.isEmpty)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: inbox.appendingPathComponent("Unreadable").path).isEmpty)
    }

    func testImportSkipsRowsAlreadyThere() async throws {
        let store = makeStore()
        let a = try await store.addAccount(FinanceAccount(name: "A", kind: .bank, currency: "EUR", openingBalance: 0, openingDate: at(2026, 1, 1)))
        let rows = FinanceCSV.parse("Date;Description;Amount\n2026-02-01;Coop;-3,00\n2026-02-02;Shell;-40,00\n", calendar: cal).rows
        var r = try await store.importRows(rows, into: a.id, source: .csv)
        XCTAssertEqual(r.added, 2)
        r = try await store.importRows(rows, into: a.id, source: .csv)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.duplicates, 2)
        let snap = await store.snapshot()
        XCTAssertEqual(snap.transactions.count, 2)
        XCTAssertEqual(snap.transactions.first?.source, .csv)
    }

    func testSubscriptionRenewalsBecomeTransactionsOnTheirAccountOnce() async throws {
        let store = makeStore()
        let card = try await store.addAccount(FinanceAccount(name: "Revolut", kind: .card, currency: "EUR", openingBalance: 0,
                                                             openingDate: at(2026, 2, 1, 0, 0, cal)))
        let start = at(2026, 1, 5)
        let netflix = SubscriptionItem(name: "Netflix", amount: d("12.99"), startDate: start, nextRenewal: start, category: "Streaming",
                                       paymentAccount: "revolut")
        let other = SubscriptionItem(name: "Gym", amount: 30, startDate: start, nextRenewal: start, paymentAccount: nil)
        let events = [
            ActivityEvent(section: .subscriptions, kind: .spent, itemId: netflix.id.uuidString, title: "Netflix", at: at(2026, 1, 5), value: d("12.99")),
            ActivityEvent(section: .subscriptions, kind: .spent, itemId: netflix.id.uuidString, title: "Netflix", at: at(2026, 2, 5), value: d("12.99")),
            ActivityEvent(section: .subscriptions, kind: .spent, itemId: other.id.uuidString, title: "Gym", at: at(2026, 2, 5), value: 30),
        ]
        var added = try await store.recordSubscriptionPayments(events, subscriptions: [netflix, other])
        XCTAssertEqual(added, 1)                         // January is before the account's opening balance
        added = try await store.recordSubscriptionPayments(events, subscriptions: [netflix, other])
        XCTAssertEqual(added, 0)
        let first = await store.snapshot().transactions.first
        let t = try XCTUnwrap(first)
        XCTAssertEqual(t.accountId, card.id)
        XCTAssertEqual(t.amount, d("-12.99"))
        XCTAssertEqual(t.payee, "Netflix")
        XCTAssertEqual(t.category, "Streaming")
        XCTAssertEqual(t.source, .subscription)
        // Subscriptions already logs the money spent: Finance doesn't log it twice.
        XCTAssertTrue(try ActivityLog(directory: dir).read().events.isEmpty)
    }

    func testNetWorthHistoryKeepsOnePointPerDayWithTheInventory() async throws {
        let store = makeStore()
        _ = try await store.addAccount(FinanceAccount(name: "A", kind: .bank, currency: "EUR", openingBalance: 100, openingDate: at(2026, 1, 1)))
        let inv = InventoryValue(total: d("42.20"), byCategory: [], asOf: clock.now, unpriced: 0)
        var nw = try await store.recordNetWorth(inventory: inv)
        XCTAssertEqual(nw.total, d("142.20"))
        clock.now = at(2026, 3, 10, 20, 0, cal)
        nw = try await store.recordNetWorth(inventory: nil)          // later the same day, Shop not available
        clock.now = at(2026, 3, 11, 9, 0, cal)
        _ = try await store.recordNetWorth(inventory: inv)
        let history = await makeStore().snapshot().history
        XCTAssertEqual(history.map(\.day), ["2026-03-10", "2026-03-11"])
        XCTAssertEqual(history[0].total, 100)
        XCTAssertNil(history[0].inventory)
        XCTAssertEqual(history[1].inventory, d("42.20"))
        XCTAssertEqual(history[1].assets, d("142.20"))
    }

    func testInventoryFromTheShopProvider() async {
        let inv = InventoryValue(total: d("42.20"), byCategory: [InventoryCategoryValue(category: "LEGO", value: d("42.20"), items: 1)],
                                 asOf: Date(), unpriced: 1)
        let ok = await FinanceInventory.read(FakeShop(value: inv))
        XCTAssertEqual(ok, .valued(inv))
        let notYet = await FinanceInventory.read(FakeShop(value: nil))
        XCTAssertEqual(notYet, .notSynced)
    }

    func testRatesFeedSubscriptionsAsEurosPerUnit() async throws {
        let store = makeStore()
        try await store.setRates(FinanceRates(day: "2026-03-09", perEUR: ["USD": d("1.25")], fetchedAt: clock.now))
        let again = makeStore()
        let rates = await again.snapshot().rates
        XCTAssertEqual(rates?.eurPerUnit["USD"], d("0.8"))
        var stale = await again.ratesAreStale()
        XCTAssertFalse(stale)
        clock.now = clock.now.addingTimeInterval(13 * 3600)
        stale = await again.ratesAreStale()
        XCTAssertTrue(stale)
    }

    func testAnUnreadableFileIsSetAsideNotOverwritten() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("finance.json"))
        let store = makeStore()
        let report = await store.load()
        XCTAssertEqual(report.skipped.count, 1)
        _ = try await store.addAccount(FinanceAccount(name: "A", kind: .bank, currency: "EUR", openingBalance: 0, openingDate: Date()))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("finance") && $0 != "finance.json" })
    }
}
