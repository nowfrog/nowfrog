import Foundation
import XCTest
@testable import NowfrogCore

final class ClaudeCommandFinanceTests: XCTestCase {
    func testAccountsAreCreatedWithTheirIdUpdatedAndDeleted() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("finance.account_create", #"{"accountId":"\#(id)","name":"Bank","kind":"bank","currency":"eur","openingBalance":"1250.50","openingDay":"2026-01-01","notes":"main"}"#))
        var a = try unwrapped(await env.finance.snapshot().file.accounts.first { $0.id == id })
        XCTAssertEqual(a.name, "Bank")
        XCTAssertEqual(a.kind, .bank)
        XCTAssertEqual(a.currency, "EUR")
        XCTAssertEqual(a.openingBalance, Decimal(string: "1250.50"))
        XCTAssertEqual(wall(a.openingDate), "2026-01-01 00:00")
        XCTAssertEqual(a.notes, "main")

        let plain = UUID()
        await env.applied(command("finance.account_create", #"{"accountId":"\#(plain)","name":"Wallet","kind":"cash","currency":"EUR"}"#))
        let w = try unwrapped(await env.finance.snapshot().file.accounts.first { $0.id == plain })
        XCTAssertEqual(w.openingBalance, 0)
        XCTAssertEqual(wall(w.openingDate), "2026-12-10 00:00")

        await env.applied(command("finance.account_update", #"{"accountId":"\#(id)","name":"Main bank","kind":"savings","archived":true}"#))
        a = try unwrapped(await env.finance.snapshot().file.accounts.first { $0.id == id })
        XCTAssertEqual(a.name, "Main bank")
        XCTAssertEqual(a.kind, .savings)
        XCTAssertTrue(a.archived)
        XCTAssertEqual(a.notes, "main")

        let clash = await env.apply(command("finance.account_update", #"{"accountId":"\#(id)","name":"wallet"}"#))
        XCTAssertEqual(clash.status, .failed)

        await env.applied(command("finance.account_delete", #"{"accountId":"\#(id)"}"#))
        let ids = await env.finance.snapshot().file.accounts.map(\.id)
        XCTAssertEqual(ids, [plain])
    }

    func testTransactionsTransfersAndBudgets() async throws {
        let env = try makeCommandEnv(self)
        let bank = UUID(), cash = UUID(), tx = UUID()
        await env.applied(command("finance.account_create", #"{"accountId":"\#(bank)","name":"Bank","kind":"bank","currency":"EUR","openingBalance":"100"}"#))
        await env.applied(command("finance.account_create", #"{"accountId":"\#(cash)","name":"Cash","kind":"cash","currency":"EUR"}"#))

        await env.applied(command("finance.transaction_create", #"{"transactionId":"\#(tx)","accountId":"\#(bank)","day":"2026-12-09","amount":"-12.50","payee":"Bakery","category":"Food","notes":"bread"}"#))
        var t = try unwrapped(await env.finance.snapshot().transactions.first { $0.id == tx })
        XCTAssertEqual(t.amount, Decimal(string: "-12.50"))
        XCTAssertEqual(wall(t.date), "2026-12-09 12:00", "a day is noon on that day")
        XCTAssertEqual(t.payee, "Bakery")
        XCTAssertEqual(t.category, "Food")
        XCTAssertEqual(t.source, .manual)
        let log = try await env.finance.activity.read().events
        XCTAssertEqual(log.map(\.kind), [.spent])

        await env.applied(command("finance.transaction_update", #"{"transactionId":"\#(tx)","amount":"-15","accountId":"\#(cash)","day":"2026-12-08"}"#))
        t = try unwrapped(await env.finance.snapshot().transactions.first { $0.id == tx })
        XCTAssertEqual(t.amount, -15)
        XCTAssertEqual(t.accountId, cash)
        XCTAssertEqual(wall(t.date), "2026-12-08 12:00")
        XCTAssertEqual(t.payee, "Bakery")

        let noAccount = await env.apply(command("finance.transaction_create", #"{"transactionId":"\#(UUID())","accountId":"\#(UUID())","day":"2026-12-09","amount":"1"}"#))
        XCTAssertEqual(noAccount.status, .failed)
        let badAmount = await env.apply(command("finance.transaction_create", #"{"transactionId":"\#(UUID())","accountId":"\#(bank)","day":"2026-12-09","amount":"ten"}"#))
        XCTAssertEqual(badAmount.status, .failed)

        await env.applied(command("finance.transfer", #"{"fromAccountId":"\#(bank)","toAccountId":"\#(cash)","amount":"50","day":"2026-12-10","notes":"ATM"}"#))
        let transfers = await env.finance.snapshot().transactions.filter { $0.source == .transfer }
        XCTAssertEqual(Set(transfers.map(\.amount)), [-50, 50])
        XCTAssertEqual(Set(transfers.map(\.accountId)), [bank, cash])
        XCTAssertEqual(transfers.first?.notes, "ATM")

        await env.applied(command("finance.budget_set", #"{"category":"Food","monthly":"200"}"#))
        var budgets = await env.finance.snapshot().file.budgets
        XCTAssertEqual(budgets, [FinanceBudget(category: "Food", monthly: 200)])
        await env.applied(command("finance.budget_set", #"{"category":"Food"}"#))
        budgets = await env.finance.snapshot().file.budgets
        XCTAssertTrue(budgets.isEmpty)

        await env.applied(command("finance.transaction_delete", #"{"transactionId":"\#(tx)"}"#))
        let left = await env.finance.snapshot().transactions.map(\.id)
        XCTAssertFalse(left.contains(tx))
        let again = await env.apply(command("finance.transaction_delete", #"{"transactionId":"\#(tx)"}"#))
        XCTAssertEqual(again.status, .failed)
    }
}
