import Foundation

// Finance investment plans (monthly ETF purchases) from Claude.

private struct PlanArgs: Decodable {
    let planId: UUID
    let holdingId: UUID?
    let fromAccountId: UUID?
    let amount: CommandAmount?
    let day: Int?
    let fee: CommandAmount?
    let startDay: EventDay?
    let active: Bool?
}

private struct ExecutionArgs: Decodable {
    let executionId: UUID
    let planId: UUID?
    let units: CommandAmount?
    let price: CommandAmount?
    let amount: CommandAmount?
}

extension ClaudeCommandHandlers {
    static func financePlans(_ store: FinanceStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func plan(_ id: UUID) async -> InvestmentPlan? { await store.snapshot().plans.plan(id) }
        @Sendable func requireAccount(_ id: UUID) async throws {
            guard await store.snapshot().file.accounts.contains(where: { $0.id == id }) else { throw ClaudeCommandError.missing("account") }
        }
        @Sendable func incomeDay(_ d: EventDay) -> IncomeDay { IncomeDay(d.year, d.month, d.day) }

        h["finance.plan_create"] = { args, ctx in
            let a = try ctx.decode(PlanArgs.self, args)
            guard let holdingId = a.holdingId else { throw ClaudeCommandError.badArgument("missing \"holdingId\"") }
            guard let from = a.fromAccountId else { throw ClaudeCommandError.badArgument("missing \"fromAccountId\"") }
            guard let amount = a.amount else { throw ClaudeCommandError.badArgument("missing \"amount\"") }
            guard let day = a.day else { throw ClaudeCommandError.badArgument("missing \"day\"") }
            guard await store.snapshot().file.holdings.contains(where: { $0.id == holdingId }) else {
                throw ClaudeCommandError.missing("holding")
            }
            try await requireAccount(from)
            guard await plan(a.planId) == nil else { throw ClaudeCommandError.failed("That plan already exists.") }
            let draft = InvestmentPlan(id: a.planId, holdingId: holdingId, amount: amount.value, day: day, fromAccountId: from,
                                       fee: a.fee?.value ?? 0, startDay: incomeDay(a.startDay ?? ctx.today), active: a.active ?? true)
            _ = try await store.savePlan(draft)
            _ = try await store.runInvestmentPlans()
            return nil
        }
        h["finance.plan_update"] = { args, ctx in
            let a = try ctx.decode(PlanArgs.self, args)
            guard var p = await plan(a.planId) else { throw ClaudeCommandError.missing("plan") }
            if let v = a.fromAccountId {
                try await requireAccount(v)
                p.fromAccountId = v
            }
            if let v = a.amount { p.amount = v.value }
            if let v = a.day { p.day = v }
            if let v = a.fee { p.fee = v.value }
            if let v = a.startDay { p.startDay = incomeDay(v) }
            if let v = a.active { p.active = v }
            _ = try await store.savePlan(p)
            _ = try await store.runInvestmentPlans()
            return nil
        }
        h["finance.plan_delete"] = { args, ctx in
            let a = try ctx.decode(PlanArgs.self, args)
            guard await plan(a.planId) != nil else { throw ClaudeCommandError.missing("plan") }
            try await store.deletePlan(a.planId)
            return nil
        }
        /// The plan holding an execution (the given plan first).
        @Sendable func owner(_ a: ExecutionArgs) async throws -> (InvestmentPlan, PlanExecution) {
            let all = await store.snapshot().plans.plans
            for p in all where a.planId == nil || p.id == a.planId {
                if let e = p.execution(a.executionId) { return (p, e) }
            }
            throw ClaudeCommandError.missing("execution")
        }
        h["finance.plan_execution_update"] = { args, ctx in
            let a = try ctx.decode(ExecutionArgs.self, args)
            let (p, e) = try await owner(a)
            guard a.units != nil || a.price != nil || a.amount != nil else { return "nothing to change" }
            // Without units, a new price gives them from what was invested.
            guard let units = a.units?.value ?? a.price.map({ e.invested / $0.value }) ?? e.units else {
                throw ClaudeCommandError.badArgument("give \"units\" (the price is still pending)")
            }
            try await store.editExecution(plan: p.id, execution: e.id, units: units, price: a.price?.value, amount: a.amount?.value)
            return nil
        }
        h["finance.plan_execution_delete"] = { args, ctx in
            let a = try ctx.decode(ExecutionArgs.self, args)
            let (p, e) = try await owner(a)
            try await store.deleteExecution(plan: p.id, execution: e.id)
            return nil
        }
        return h
    }
}
