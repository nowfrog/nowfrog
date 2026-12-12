import Foundation
import XCTest
@testable import NowfrogCore

/// Investment plans from Claude: create, update, delete (the env's clock is Thursday 2026-12-10 10:00).
final class ClaudeCommandPlanTests: XCTestCase {
    func testPlanCreateUpdateDelete() async throws {
        let env = try makeCommandEnv(self)
        let buddy = UUID(), broker = UUID(), h = UUID(), plan = UUID()
        await env.applied(command("finance.account_create", #"{"accountId":"\#(buddy)","name":"Buddy","kind":"bank","currency":"EUR","openingBalance":"1000"}"#))
        await env.applied(command("finance.account_create", #"{"accountId":"\#(broker)","name":"Scalable","kind":"investment","currency":"EUR"}"#))
        await env.applied(command("finance.holding_create", #"{"holdingId":"\#(h)","accountId":"\#(broker)","name":"All-World","ticker":"VWCE.DE","units":"0","price":"100","currency":"EUR","costBasis":"0"}"#))

        await env.applied(command("finance.plan_create", #"{"planId":"\#(plan)","holdingId":"\#(h)","fromAccountId":"\#(buddy)","amount":"100","day":1}"#))
        var snap = await env.finance.snapshot()
        var p = try unwrapped(snap.plans.plan(plan))
        XCTAssertEqual(p.amount, 100)
        XCTAssertEqual(p.day, 1)
        XCTAssertEqual(p.startDay, IncomeDay(2026, 12, 10))                     // from today: December's is not bought
        XCTAssertTrue(p.executions.isEmpty)
        let dup = await env.apply(command("finance.plan_create", #"{"planId":"\#(plan)","holdingId":"\#(h)","fromAccountId":"\#(buddy)","amount":"100","day":1}"#))
        XCTAssertEqual(dup.status, .failed)
        let bad = await env.apply(command("finance.plan_create", #"{"planId":"\#(UUID())","holdingId":"\#(UUID())","fromAccountId":"\#(buddy)","amount":"100","day":1}"#))
        XCTAssertEqual(bad.status, .failed)

        // Starting earlier records the missed month at once.
        await env.applied(command("finance.plan_update", #"{"planId":"\#(plan)","amount":"150","fee":"1","day":10,"startDay":"2026-12-01"}"#))
        snap = await env.finance.snapshot()
        p = try unwrapped(snap.plans.plan(plan))
        XCTAssertEqual(p.amount, 150)
        XCTAssertEqual(p.fee, 1)
        XCTAssertEqual(p.executions.map(\.day.key), ["2026-12-10"])
        XCTAssertEqual(snap.file.holdings.first?.units, Decimal(string: "1.49"))
        let tooLate = await env.apply(command("finance.plan_update", #"{"planId":"\#(plan)","day":31}"#))
        XCTAssertEqual(tooLate.status, .failed)

        let ex = try unwrapped(p.executions.first)
        await env.applied(command("finance.plan_execution_update", #"{"executionId":"\#(ex.id)","units":"1.512345","amount":"151"}"#))
        snap = await env.finance.snapshot()
        XCTAssertEqual(snap.file.holdings.first?.units, Decimal(string: "1.512345"))
        XCTAssertEqual(snap.file.holdings.first?.costBasis, 151)
        XCTAssertEqual(snap.plans.plan(plan)?.executions.first?.estimated, false)
        XCTAssertEqual(snap.transactions.first { $0.accountId == buddy }?.amount, -151)
        let none = await env.apply(command("finance.plan_execution_update", #"{"executionId":"\#(UUID())","units":"1"}"#))
        XCTAssertEqual(none.status, .failed)
        await env.applied(command("finance.plan_execution_delete", #"{"executionId":"\#(ex.id)","planId":"\#(plan)"}"#))
        snap = await env.finance.snapshot()
        XCTAssertEqual(snap.file.holdings.first?.units, 0)
        XCTAssertTrue(snap.transactions.isEmpty)
        XCTAssertEqual(snap.plans.plan(plan)?.skipped, ["2026-12"])

        await env.applied(command("finance.plan_update", #"{"planId":"\#(plan)","active":false}"#))
        snap = await env.finance.snapshot()
        XCTAssertEqual(snap.plans.plan(plan)?.active, false)

        await env.applied(command("finance.plan_delete", #"{"planId":"\#(plan)"}"#))
        snap = await env.finance.snapshot()
        XCTAssertTrue(snap.plans.plans.isEmpty)
        let gone = await env.apply(command("finance.plan_delete", #"{"planId":"\#(plan)"}"#))
        XCTAssertEqual(gone.status, .failed)
    }
}
